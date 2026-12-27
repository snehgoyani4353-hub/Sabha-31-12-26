# Kirtan Yuva Sabha — Live Multi-Device Event Controller

A complete **offline LAN multi-device** event control system for **Kirtan Yuva Sabha** (90-min live event, 4 teams, dynamic Kirtan & Activity rounds).

## Quick Start (Event Day)
1. Connect your **Admin PC**, **Projector/Stage PC**, and **all 4 Team Leaders' phones** to the **same Wi-Fi / hotspot**.
2. Double-click **`start.bat`**.
3. Keep the server window open during the entire event. Open the printed URLs:
   - **This PC:** `http://localhost:4173/`
   - **Other PCs & Phones:** `http://<YOUR-LAN-IP>:4173/`
     - **Admin Studio Matrix:** `/admin` (default password: `admin123`)
     - **Stage Projector:** `/stage`
     - **Team Leader Phones:** `/leader` (default passwords: `team1`–`team4`)
     - **Stage Images Manager:** `/image` (Welcome, Goodbye & all Kirtan/Activity slides)

## Windows Firewall Tip
If phones or a second PC cannot reach port `4173`, allow inbound TCP **4173** in Windows Defender Firewall:
```cmd
netsh advfirewall firewall add rule name="Kirtan Yuva Sabha 4173" dir=in action=allow protocol=TCP localport=4173
```

## Features
- **Real-Time Multi-Device Sync (`serve-sync.ps1`):** `0.0.0.0:4173` multi-threaded PowerShell server with instant Server-Sent Events (`/api/events`), persistent `shared-data/state-sync.json`, atomic phone submissions (`POST /api/team-count`), and shared disk media (`GET/POST/DELETE /api/media/{key}`).
- **Unified 1-Page Admin Studio Matrix (`/admin`):** Zero-scroll `100vh` control board with zero duplicate panels—Timeline, Kirtan Tick-Off, Chit Counts, 4-Team Scoring, Round/Master Timers, Preview, Graph, Scene Switcher, Team Journey buttons, Curtain/Slide controls, 6 Visibility Toggles, Ticker, Cover Photo, and Divine Milestones (`5s–30s`).
- **Divine Worlds Journey (`/stage`):** Serene golden curly S-curve `240vw` panoramic flythrough (`Swarg Lok → Golok → Vaikunth Lok → Akshardham`) with exact `requestAnimationFrame` line tracking and calm `30s` max duration.
- **Stage Images (`/image`):** Dedicated **Welcome Page**, **Goodbye Page**, and per-round slide uploads (`Ctrl+V`, drag & drop, browse, `Contain`/`Cover 16:9`).
- **Settings (`/admin` → Settings):** Edit Sabha/Event Name, Subtitle, Date, 4 Team Names & Colors, Kirtan/Activity counts & details, passwords, and JSON backup/restore.

## Key Files
- `dist/` — Complete production web app (`?v=divine40`) including all paintings, murtis, logo, and assets
- `serve-sync.ps1` — Zero-dependency PowerShell multi-device LAN sync server
- `start.bat` — One-click Windows launcher
- `vercel.json` — SPA rewrite configuration (Note: static hosts cannot execute `serve-sync.ps1`; use `start.bat` on event Wi-Fi or add a cloud backend for public internet `/api/*` sync)
