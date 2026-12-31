import { getBlobText, putBlob, deleteBlob, setNoCache } from '../_blob.js';

function safeKey(raw) {
  return String(raw || '').replace(/[^a-zA-Z0-9_-]/g, '');
}

export default async function handler(req, res) {
  setNoCache(res);
  if (req.method === 'OPTIONS') return res.status(204).end();

  const key = safeKey(req.query?.key);
  if (!key) return res.status(400).json({ ok: false, error: 'Invalid media key' });
  const pathname = `sabha/media/${key}.txt`;

  try {
    if (req.method === 'GET' || req.method === 'HEAD') {
      const txt = await getBlobText(pathname);
      if (!txt) return res.status(404).end();
      res.setHeader('Content-Type', 'text/plain; charset=utf-8');
      return res.status(200).send(txt);
    }

    if (req.method === 'POST' || req.method === 'PUT') {
      const bodyStr = typeof req.body === 'string' ? req.body : (Buffer.isBuffer(req.body) ? req.body.toString('utf8') : '');
      if (!bodyStr) return res.status(400).json({ ok: false, error: 'Empty body' });
      await putBlob(pathname, bodyStr, 'text/plain; charset=utf-8');
      return res.status(200).json({ ok: true });
    }

    if (req.method === 'DELETE') {
      await deleteBlob(pathname);
      return res.status(200).json({ ok: true });
    }

    return res.status(405).json({ ok: false, error: 'Method not allowed' });
  } catch (err) {
    return res.status(500).json({ ok: false, error: String(err?.message || err) });
  }
}
