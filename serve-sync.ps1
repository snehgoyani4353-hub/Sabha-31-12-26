param(
    [string]$Root = "",
    [int]$Port = 4173,
    [string]$DataDir = ""
)

$ErrorActionPreference = "Continue"

if ([string]::IsNullOrWhiteSpace($Root)) {
    $Root = Join-Path $PSScriptRoot "dist"
}
if ([string]::IsNullOrWhiteSpace($DataDir)) {
    $DataDir = Join-Path $PSScriptRoot "shared-data"
}

$fullRoot = [System.IO.Path]::GetFullPath($Root).TrimEnd('\') + '\'
$mediaDir = Join-Path $DataDir "media"
$stateFile = Join-Path $DataDir "state-sync.json"

if (-not (Test-Path -LiteralPath $fullRoot -PathType Container)) {
    Write-Error "dist directory not found: $fullRoot"
    exit 1
}
New-Item -ItemType Directory -Force -Path $DataDir | Out-Null
New-Item -ItemType Directory -Force -Path $mediaDir | Out-Null

# Detect local Wi-Fi / LAN IPv4 address for easy sharing with phones & second PCs
function Get-LanIp {
    try {
        $ips = [System.Net.Dns]::GetHostAddresses([System.Net.Dns]::GetHostName()) |
            Where-Object {
                $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork -and
                -not [System.Net.IPAddress]::IsLoopback($_) -and
                -not $_.IPAddressToString.StartsWith("169.254.")
            } | Select-Object -ExpandProperty IPAddressToString
        $preferred = $ips | Where-Object { $_ -like "192.168.*" -or $_ -like "10.*" -or $_ -like "172.*" } | Select-Object -First 1
        if ($preferred) { return $preferred }
        if ($ips) { return ($ips | Select-Object -First 1) }
    } catch {}
    return "localhost"
}

$lanIp = Get-LanIp

# Shared thread-safe state hub passed into every runspace worker
$shared = [hashtable]::Synchronized(@{
    Root      = $fullRoot
    DataDir   = $DataDir
    MediaDir  = $mediaDir
    StateFile = $stateFile
    Port      = $Port
    LanIp     = $lanIp
    Lock      = New-Object object
    Rev       = 0L
    StateObj  = $null
    StateJson = "null"
    MediaSeq  = 0L
    LastMedia = ""
    Clients   = New-Object 'System.Collections.ArrayList'
    Stop      = $false
})

# Load persisted state from disk if available
if (Test-Path -LiteralPath $stateFile -PathType Leaf) {
    try {
        $raw = [System.IO.File]::ReadAllText($stateFile, [System.Text.Encoding]::UTF8)
        $parsed = $raw | ConvertFrom-Json
        if ($null -ne $parsed -and $null -ne $parsed.state) {
            $shared.Rev = [int64]($parsed.rev)
            $shared.StateObj = $parsed.state
            $shared.StateJson = ($parsed.state | ConvertTo-Json -Depth 50 -Compress)
        }
    } catch {
        Write-Host "[WARN] Could not load previous state-sync.json; starting fresh."
    }
}

$workerScript = {
    param($tcpClient, $shared)

    $mimeTypes = @{
        ".html"  = "text/html; charset=utf-8"
        ".htm"   = "text/html; charset=utf-8"
        ".js"    = "application/javascript; charset=utf-8"
        ".mjs"   = "application/javascript; charset=utf-8"
        ".css"   = "text/css; charset=utf-8"
        ".json"  = "application/json; charset=utf-8"
        ".svg"   = "image/svg+xml"
        ".png"   = "image/png"
        ".jpg"   = "image/jpeg"
        ".jpeg"  = "image/jpeg"
        ".webp"  = "image/webp"
        ".gif"   = "image/gif"
        ".ico"   = "image/x-icon"
        ".woff"  = "font/woff"
        ".woff2" = "font/woff2"
        ".ttf"   = "font/ttf"
        ".mp3"   = "audio/mpeg"
        ".wav"   = "audio/wav"
        ".mp4"   = "video/mp4"
        ".txt"   = "text/plain; charset=utf-8"
        ".map"   = "application/json; charset=utf-8"
    }

    function Send-Response($stream, [int]$code, [string]$statusText, [string]$contentType, [byte[]]$bodyBytes, [bool]$headOnly = $false) {
        $header = "HTTP/1.1 $code $statusText`r`n" +
                  "Content-Type: $contentType`r`n" +
                  "Content-Length: $($bodyBytes.Length)`r`n" +
                  "Cache-Control: no-cache, no-store, must-revalidate`r`n" +
                  "Access-Control-Allow-Origin: *`r`n" +
                  "Access-Control-Allow-Methods: GET, POST, PUT, DELETE, OPTIONS`r`n" +
                  "Access-Control-Allow-Headers: Content-Type`r`n" +
                  "Connection: close`r`n`r`n"
        $hb = [System.Text.Encoding]::ASCII.GetBytes($header)
        $stream.Write($hb, 0, $hb.Length)
        if (-not $headOnly -and $bodyBytes.Length -gt 0) {
            $stream.Write($bodyBytes, 0, $bodyBytes.Length)
        }
        $stream.Flush()
    }

    function Send-Json($stream, [int]$code, [string]$statusText, [string]$jsonText, [bool]$headOnly = $false) {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($jsonText)
        Send-Response $stream $code $statusText "application/json; charset=utf-8" $bytes $headOnly
    }

    function Save-State-Locked($shared, $newStateObj, [string]$newStateJson) {
        $shared.Rev = [int64]$shared.Rev + 1L
        $shared.StateObj = $newStateObj
        $shared.StateJson = $newStateJson
        $wrapper = "{`"rev`":$($shared.Rev),`"state`":$newStateJson}"
        $tmpFile = $shared.StateFile + ".tmp"
        [System.IO.File]::WriteAllText($tmpFile, $wrapper, (New-Object System.Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $tmpFile -Destination $shared.StateFile -Force
        return $shared.Rev
    }

    $stream = $null
    $isSse = $false
    try {
        $tcpClient.ReceiveTimeout = 15000
        $tcpClient.SendTimeout = 15000
        $tcpClient.NoDelay = $true
        $stream = $tcpClient.GetStream()

        # Read HTTP request headers byte-by-byte until \r\n\r\n
        $headerBuf = New-Object System.IO.MemoryStream
        $matchState = 0
        while ($true) {
            $b = $stream.ReadByte()
            if ($b -lt 0) { return }
            $headerBuf.WriteByte([byte]$b)
            if ($matchState -eq 0 -and $b -eq 13) { $matchState = 1 }
            elseif ($matchState -eq 1 -and $b -eq 10) { $matchState = 2 }
            elseif ($matchState -eq 2 -and $b -eq 13) { $matchState = 3 }
            elseif ($matchState -eq 3 -and $b -eq 10) { break }
            elseif ($b -eq 13) { $matchState = 1 }
            else { $matchState = 0 }
            if ($headerBuf.Length -gt 65536) { return }
        }

        $headerStr = [System.Text.Encoding]::ASCII.GetString($headerBuf.ToArray())
        $lines = $headerStr -split "`r`n"
        if ($lines.Length -eq 0 -or [string]::IsNullOrWhiteSpace($lines[0])) { return }
        $reqParts = $lines[0] -split " "
        if ($reqParts.Length -lt 2) { return }
        $method = $reqParts[0].ToUpperInvariant()
        $rawTarget = $reqParts[1]

        $headers = @{}
        for ($i = 1; $i -lt $lines.Length; $i++) {
            $ln = $lines[$i]
            if ([string]::IsNullOrWhiteSpace($ln)) { continue }
            $colon = $ln.IndexOf(':')
            if ($colon -gt 0) {
                $k = $ln.Substring(0, $colon).Trim().ToLowerInvariant()
                $v = $ln.Substring($colon + 1).Trim()
                $headers[$k] = $v
            }
        }

        $contentLen = 0
        if ($headers.ContainsKey("content-length")) {
            [int]::TryParse($headers["content-length"], [ref]$contentLen) | Out-Null
        }

        $bodyText = ""
        if ($contentLen -gt 0 -and $contentLen -le 26214400) {
            $bodyBytes = New-Object byte[] $contentLen
            $readTotal = 0
            while ($readTotal -lt $contentLen) {
                $n = $stream.Read($bodyBytes, $readTotal, $contentLen - $readTotal)
                if ($n -le 0) { break }
                $readTotal += $n
            }
            $bodyText = [System.Text.Encoding]::UTF8.GetString($bodyBytes, 0, $readTotal)
        }

        $qIdx = $rawTarget.IndexOf('?')
        $pathOnly = if ($qIdx -ge 0) { $rawTarget.Substring(0, $qIdx) } else { $rawTarget }
        $urlPath = [System.Uri]::UnescapeDataString($pathOnly)

        # CORS preflight
        if ($method -eq "OPTIONS") {
            Send-Response $stream 204 "No Content" "text/plain" ([byte[]]@())
            return
        }

        $headOnly = ($method -eq "HEAD")

        # ── API: /api/info ──
        if ($urlPath -eq "/api/info" -and ($method -eq "GET" -or $headOnly)) {
            [System.Threading.Monitor]::Enter($shared.Lock)
            try {
                $revNow = $shared.Rev
                $mediaSeq = $shared.MediaSeq
            } finally {
                [System.Threading.Monitor]::Exit($shared.Lock)
            }
            $liveIp = $shared.LanIp
            try {
                $allIps = [System.Net.Dns]::GetHostAddresses([System.Net.Dns]::GetHostName()) |
                    Where-Object {
                        $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork -and
                        -not [System.Net.IPAddress]::IsLoopback($_) -and
                        -not $_.IPAddressToString.StartsWith("169.254.")
                    } | Select-Object -ExpandProperty IPAddressToString
                $pref = $allIps | Where-Object { $_ -like "192.168.*" -or $_ -like "10.*" -or $_ -like "172.*" } | Select-Object -First 1
                if ($pref) { $liveIp = $pref }
                elseif ($allIps) { $liveIp = ($allIps | Select-Object -First 1) }
                $shared.LanIp = $liveIp
            } catch {}
            $ts = [int64]([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds())
            $infoJson = "{`"ok`":true,`"lanIp`":`"$liveIp`",`"port`":$($shared.Port),`"rev`":$revNow,`"mediaSeq`":$mediaSeq,`"serverTime`":$ts}"
            Send-Json $stream 200 "OK" $infoJson $headOnly
            return
        }

        # ── API: /api/state (GET / POST) ──
        if ($urlPath -eq "/api/state") {
            if ($method -eq "GET" -or $headOnly) {
                [System.Threading.Monitor]::Enter($shared.Lock)
                try {
                    $jsonOut = "{`"rev`":$($shared.Rev),`"mediaSeq`":$($shared.MediaSeq),`"state`":$($shared.StateJson)}"
                } finally {
                    [System.Threading.Monitor]::Exit($shared.Lock)
                }
                Send-Json $stream 200 "OK" $jsonOut $headOnly
                return
            }
            if ($method -eq "POST") {
                try {
                    $incoming = $bodyText | ConvertFrom-Json
                } catch {
                    Send-Json $stream 400 "Bad Request" "{`"ok`":false,`"error`":`"Invalid JSON`"}"
                    return
                }
                if ($null -eq $incoming) {
                    Send-Json $stream 400 "Bad Request" "{`"ok`":false,`"error`":`"Empty body`"}"
                    return
                }
                $newStateObj = if ($null -ne $incoming.PSObject.Properties["state"]) { $incoming.state } else { $incoming }
                if ($null -eq $newStateObj) {
                    Send-Json $stream 400 "Bad Request" "{`"ok`":false,`"error`":`"Missing state object`"}"
                    return
                }
                $nowMs = [int64]([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds())
                if ($null -ne $newStateObj.PSObject.Properties["updatedAt"]) {
                    $newStateObj.updatedAt = $nowMs
                } else {
                    $newStateObj | Add-Member -NotePropertyName "updatedAt" -NotePropertyValue $nowMs -Force
                }
                $newJson = ($newStateObj | ConvertTo-Json -Depth 50 -Compress)
                [System.Threading.Monitor]::Enter($shared.Lock)
                try {
                    $rev = Save-State-Locked $shared $newStateObj $newJson
                } finally {
                    [System.Threading.Monitor]::Exit($shared.Lock)
                }
                Send-Json $stream 200 "OK" "{`"ok`":true,`"rev`":$rev,`"updatedAt`":$nowMs}"
                return
            }
        }

        # ── API: /api/team-count (atomic conflict-safe merge for Team Leader phones!) ──
        if ($urlPath -eq "/api/team-count" -and $method -eq "POST") {
            try {
                $payload = $bodyText | ConvertFrom-Json
            } catch {
                Send-Json $stream 400 "Bad Request" "{`"ok`":false,`"error`":`"Invalid JSON`"}"
                return
            }
            $kid = [string]$payload.kirtanId
            $tid = [string]$payload.teamId
            $cnt = [int][Math]::Max(0, [Math]::Round([double]$payload.count))
            if ([string]::IsNullOrWhiteSpace($kid) -or [string]::IsNullOrWhiteSpace($tid)) {
                Send-Json $stream 400 "Bad Request" "{`"ok`":false,`"error`":`"kirtanId and teamId required`"}"
                return
            }
            $nowMs = [int64]([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds())
            [System.Threading.Monitor]::Enter($shared.Lock)
            try {
                if ($null -eq $shared.StateObj) {
                    Send-Json $stream 409 "Conflict" "{`"ok`":false,`"error`":`"Server state not initialized yet`"}"
                    return
                }
                if ($null -eq $shared.StateObj.PSObject.Properties["kirtanCounts"] -or $null -eq $shared.StateObj.kirtanCounts) {
                    $emptyKc = New-Object PSObject
                    $shared.StateObj | Add-Member -NotePropertyName "kirtanCounts" -NotePropertyValue $emptyKc -Force
                }
                $kc = $shared.StateObj.kirtanCounts
                if ($null -eq $kc.PSObject.Properties[$kid] -or $null -eq $kc.$kid) {
                    $kc | Add-Member -NotePropertyName $kid -NotePropertyValue (New-Object PSObject) -Force
                }
                $kc.$kid | Add-Member -NotePropertyName $tid -NotePropertyValue $cnt -Force
                $shared.StateObj.updatedAt = $nowMs
                $newJson = ($shared.StateObj | ConvertTo-Json -Depth 50 -Compress)
                $rev = Save-State-Locked $shared $shared.StateObj $newJson
            } finally {
                [System.Threading.Monitor]::Exit($shared.Lock)
            }
            Send-Json $stream 200 "OK" "{`"ok`":true,`"rev`":$rev,`"kirtanId`":`"$kid`",`"teamId`":`"$tid`",`"count`":$cnt}"
            return
        }

        # ── API: /api/media/{key} (shared cover photo & stage slides across PCs!) ──
        if ($urlPath.StartsWith("/api/media/")) {
            $key = $urlPath.Substring("/api/media/".Length)
            if ($key -notmatch '^[a-zA-Z0-9_\-]{1,64}$') {
                Send-Json $stream 400 "Bad Request" "{`"ok`":false,`"error`":`"Invalid media key`"}"
                return
            }
            $mPath = Join-Path $shared.MediaDir ($key + ".txt")
            if ($method -eq "GET" -or $headOnly) {
                if (Test-Path -LiteralPath $mPath -PathType Leaf) {
                    $bytes = [System.IO.File]::ReadAllBytes($mPath)
                    Send-Response $stream 200 "OK" "text/plain; charset=utf-8" $bytes $headOnly
                } else {
                    Send-Response $stream 404 "Not Found" "text/plain; charset=utf-8" ([byte[]]@()) $headOnly
                }
                return
            }
            if ($method -eq "POST" -or $method -eq "PUT") {
                [System.IO.File]::WriteAllText($mPath, $bodyText, (New-Object System.Text.UTF8Encoding($false)))
                [System.Threading.Monitor]::Enter($shared.Lock)
                try {
                    $shared.MediaSeq = [int64]$shared.MediaSeq + 1L
                    $shared.LastMedia = $key
                    $mSeq = $shared.MediaSeq
                } finally {
                    [System.Threading.Monitor]::Exit($shared.Lock)
                }
                Send-Json $stream 200 "OK" "{`"ok`":true,`"key`":`"$key`",`"mediaSeq`":$mSeq}"
                return
            }
            if ($method -eq "DELETE") {
                if (Test-Path -LiteralPath $mPath -PathType Leaf) {
                    Remove-Item -LiteralPath $mPath -Force
                }
                [System.Threading.Monitor]::Enter($shared.Lock)
                try {
                    $shared.MediaSeq = [int64]$shared.MediaSeq + 1L
                    $shared.LastMedia = $key
                    $mSeq = $shared.MediaSeq
                } finally {
                    [System.Threading.Monitor]::Exit($shared.Lock)
                }
                Send-Json $stream 200 "OK" "{`"ok`":true,`"deleted`":true,`"mediaSeq`":$mSeq}"
                return
            }
        }

        # ── API: /api/events (real-time Server-Sent Events push stream!) ──
        if ($urlPath -eq "/api/events" -and $method -eq "GET") {
            $isSse = $true
            $tcpClient.SendTimeout = 5000
            $hdr = "HTTP/1.1 200 OK`r`n" +
                   "Content-Type: text/event-stream; charset=utf-8`r`n" +
                   "Cache-Control: no-cache, no-store, must-revalidate`r`n" +
                   "Connection: keep-alive`r`n" +
                   "Access-Control-Allow-Origin: *`r`n" +
                   "X-Accel-Buffering: no`r`n`r`n"
            $hb = [System.Text.Encoding]::ASCII.GetBytes($hdr)
            $stream.Write($hb, 0, $hb.Length)
            $stream.Flush()

            $lastSentRev = -1L
            $lastMediaSeq = -1L
            $ticks = 0
            while (-not $shared.Stop -and $tcpClient.Connected) {
                $sendState = $false
                $sendMedia = $false
                $payload = ""
                $mPayload = ""
                [System.Threading.Monitor]::Enter($shared.Lock)
                try {
                    if ($shared.Rev -ne $lastSentRev) {
                        $lastSentRev = $shared.Rev
                        $sendState = $true
                        $payload = "{`"rev`":$($shared.Rev),`"state`":$($shared.StateJson)}"
                    }
                    if ($shared.MediaSeq -ne $lastMediaSeq) {
                        $lastMediaSeq = $shared.MediaSeq
                        $sendMedia = $true
                        $mPayload = "{`"mediaSeq`":$($shared.MediaSeq),`"key`":`"$($shared.LastMedia)`"}"
                    }
                } finally {
                    [System.Threading.Monitor]::Exit($shared.Lock)
                }

                if ($sendState) {
                    $msg = "event: state`ndata: $payload`n`n"
                    $mb = [System.Text.Encoding]::UTF8.GetBytes($msg)
                    $stream.Write($mb, 0, $mb.Length)
                    $stream.Flush()
                }
                if ($sendMedia -and $lastMediaSeq -gt 0) {
                    $msg = "event: media`ndata: $mPayload`n`n"
                    $mb = [System.Text.Encoding]::UTF8.GetBytes($msg)
                    $stream.Write($mb, 0, $mb.Length)
                    $stream.Flush()
                }
                if ($ticks % 75 -eq 0) {
                    $pb = [System.Text.Encoding]::ASCII.GetBytes(": ping`n`n")
                    $stream.Write($pb, 0, $pb.Length)
                    $stream.Flush()
                }
                $ticks++
                Start-Sleep -Milliseconds 180
            }
            return
        }

        # ── Static SPA file serving ──
        $rel = if ($urlPath -eq "/" -or [string]::IsNullOrEmpty($urlPath)) { "index.html" } else { $urlPath.TrimStart('/').Replace('/', '\') }
        $candidate = [System.IO.Path]::GetFullPath((Join-Path $shared.Root $rel))

        if (-not $candidate.StartsWith($shared.Root, [System.StringComparison]::OrdinalIgnoreCase)) {
            Send-Response $stream 403 "Forbidden" "text/plain" ([System.Text.Encoding]::UTF8.GetBytes("403 Forbidden")) $headOnly
            return
        }

        if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            $extCheck = [System.IO.Path]::GetExtension($candidate)
            if ([string]::IsNullOrEmpty($extCheck)) {
                $candidate = Join-Path $shared.Root "index.html"
            }
        }

        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            $ext = [System.IO.Path]::GetExtension($candidate).ToLowerInvariant()
            $ct = if ($mimeTypes.ContainsKey($ext)) { $mimeTypes[$ext] } else { "application/octet-stream" }
            $bytes = [System.IO.File]::ReadAllBytes($candidate)
            Send-Response $stream 200 "OK" $ct $bytes $headOnly
        } else {
            Send-Response $stream 404 "Not Found" "text/plain; charset=utf-8" ([System.Text.Encoding]::UTF8.GetBytes("404 Not Found")) $headOnly
        }
    } catch {
        # Client disconnected or malformed request — ignore safely
    } finally {
        try { if ($stream) { $stream.Close() } } catch {}
        try { $tcpClient.Close() } catch {}
    }
}

$pool = [runspacefactory]::CreateRunspacePool(2, 40)
$pool.Open()

$listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Any, $Port)
$listener.Start()

Write-Output "=================================================================="
Write-Output "  KIRTAN YUVA SABHA - LIVE MULTI-DEVICE SYNC SERVER"
Write-Output "=================================================================="
Write-Output "  This PC (Admin / Stage):   http://localhost:$Port/"
Write-Output "  Other PCs & Phones (WiFi): http://$($lanIp):$Port/"
Write-Output "    - Admin Console:         http://$($lanIp):$Port/admin"
Write-Output "    - Stage Projector:       http://$($lanIp):$Port/stage"
Write-Output "    - Team Leader Phones:    http://$($lanIp):$Port/leader"
Write-Output "    - Stage Images Manager:  http://$($lanIp):$Port/image"
Write-Output "  Shared Data Directory:     $DataDir"
Write-Output "=================================================================="
[Console]::Out.Flush()

$jobs = New-Object System.Collections.ArrayList
try {
    while (-not $shared.Stop) {
        $client = $listener.AcceptTcpClient()
        $ps = [powershell]::Create()
        $ps.RunspacePool = $pool
        [void]$ps.AddScript($workerScript).AddArgument($client).AddArgument($shared)
        $handle = $ps.BeginInvoke()
        [void]$jobs.Add(@{ PS = $ps; Handle = $handle })

        # Reap completed jobs periodically to avoid memory growth
        if ($jobs.Count -gt 32) {
            for ($k = $jobs.Count - 1; $k -ge 0; $k--) {
                if ($jobs[$k].Handle.IsCompleted) {
                    try { $jobs[$k].PS.EndInvoke($jobs[$k].Handle) | Out-Null } catch {}
                    try { $jobs[$k].PS.Dispose() } catch {}
                    $jobs.RemoveAt($k)
                }
            }
        }
    }
} finally {
    $shared.Stop = $true
    try { $listener.Stop() } catch {}
    foreach ($j in $jobs) {
        try { $j.PS.Stop() } catch {}
        try { $j.PS.Dispose() } catch {}
    }
    try { $pool.Close(); $pool.Dispose() } catch {}
}
