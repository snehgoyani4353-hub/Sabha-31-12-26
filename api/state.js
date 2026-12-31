import { getBlobText, putBlob, setNoCache } from './_blob.js';

const STATE_PATH = 'sabha/state-sync.json';

export default async function handler(req, res) {
  setNoCache(res);
  if (req.method === 'OPTIONS') return res.status(204).end();

  try {
    if (req.method === 'GET' || req.method === 'HEAD') {
      const raw = await getBlobText(STATE_PATH);
      if (!raw) {
        return res.status(200).json({ rev: 0, state: null });
      }
      const parsed = JSON.parse(raw);
      return res.status(200).json({
        rev: typeof parsed.rev === 'number' ? parsed.rev : 1,
        state: parsed.state || null,
      });
    }

    if (req.method === 'POST') {
      const body = typeof req.body === 'string' ? JSON.parse(req.body || '{}') : (req.body || {});
      const incoming = body && body.state && typeof body.state === 'object' ? body.state : null;
      if (!incoming) {
        return res.status(400).json({ ok: false, error: 'Missing state object' });
      }

      let prevRev = 0;
      const raw = await getBlobText(STATE_PATH);
      if (raw) {
        try {
          const parsed = JSON.parse(raw);
          if (parsed && typeof parsed.rev === 'number') prevRev = parsed.rev;
        } catch {}
      }

      const nextRev = prevRev + 1;
      const payload = JSON.stringify({ rev: nextRev, state: incoming, updatedAt: Date.now() });
      await putBlob(STATE_PATH, payload, 'application/json; charset=utf-8');
      return res.status(200).json({ ok: true, rev: nextRev });
    }

    return res.status(405).json({ ok: false, error: 'Method not allowed' });
  } catch (err) {
    return res.status(500).json({ ok: false, error: String(err?.message || err) });
  }
}
