import { getBlobText, setNoCache } from './_blob.js';

export default async function handler(req, res) {
  setNoCache(res);
  if (req.method === 'OPTIONS') return res.status(204).end();
  try {
    let rev = 0;
    const raw = await getBlobText('sabha/state-sync.json');
    if (raw) {
      const parsed = JSON.parse(raw);
      if (parsed && typeof parsed.rev === 'number') rev = parsed.rev;
    }
    return res.status(200).json({
      ok: true,
      mode: 'cloud',
      lanIp: null,
      port: null,
      rev,
      mediaSeq: 0,
      serverTime: Date.now(),
    });
  } catch (err) {
    return res.status(500).json({ ok: false, error: String(err?.message || err) });
  }
}
