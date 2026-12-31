const BLOB_API = 'https://blob.vercel-storage.com';

function getToken() {
  const tok = process.env.BLOB_READ_WRITE_TOKEN || '';
  if (!tok) throw new Error('Missing BLOB_READ_WRITE_TOKEN');
  return tok;
}

function getStoreId(token) {
  const m = /^vercel_blob_rw_([^_]+)_/.exec(token);
  if (!m) throw new Error('Invalid BLOB_READ_WRITE_TOKEN format');
  return m[1].toLowerCase();
}

export async function getBlobText(pathname) {
  const token = getToken();
  const storeId = getStoreId(token);
  const url = `https://${storeId}.private.blob.vercel-storage.com/${pathname}?t=${Date.now()}`;
  const res = await fetch(url, {
    method: 'GET',
    headers: {
      Authorization: `Bearer ${token}`,
      'Cache-Control': 'no-cache, no-store',
    },
    cache: 'no-store',
  });
  if (res.status === 404) return null;
  if (!res.ok) {
    throw new Error(`Blob GET failed: ${res.status}`);
  }
  return await res.text();
}

export async function putBlob(pathname, body, contentType = 'application/json; charset=utf-8') {
  const token = getToken();
  const res = await fetch(`${BLOB_API}/${pathname}`, {
    method: 'PUT',
    headers: {
      Authorization: `Bearer ${token}`,
      'x-api-version': '7',
      'x-content-type': contentType,
      'x-add-random-suffix': '0',
      'x-allow-overwrite': '1',
      'x-cache-control-max-age': '0',
      'x-vercel-blob-access': 'private',
    },
    body,
  });
  if (!res.ok) {
    const errText = await res.text().catch(() => '');
    throw new Error(`Blob PUT failed: ${res.status} ${errText}`);
  }
  return await res.json();
}

export async function deleteBlob(pathname) {
  const token = getToken();
  const storeId = getStoreId(token);
  const targetUrl = `https://${storeId}.private.blob.vercel-storage.com/${pathname}`;
  const res = await fetch(`${BLOB_API}/delete`, {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${token}`,
      'x-api-version': '7',
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({ urls: [targetUrl] }),
  });
  if (!res.ok && res.status !== 404) {
    throw new Error(`Blob DELETE failed: ${res.status}`);
  }
  return true;
}

export function setNoCache(res) {
  res.setHeader('Cache-Control', 'no-cache, no-store, must-revalidate, max-age=0');
  res.setHeader('Pragma', 'no-cache');
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Access-Control-Allow-Methods', 'GET, POST, PUT, DELETE, OPTIONS');
  res.setHeader('Access-Control-Allow-Headers', 'Content-Type');
}
