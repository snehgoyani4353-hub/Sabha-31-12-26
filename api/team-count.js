import { getBlobText, putBlob, setNoCache } from './_blob.js';

const STATE_PATH = 'sabha/state-sync.json';

export default async function handler(req, res) {
  setNoCache(res);
  if (req.method === 'OPTIONS') return res.status(204).end();
  if (req.method !== 'POST') return res.status(405).json({ ok: false, error: 'Method not allowed' });

  try {
    const body = typeof req.body === 'string' ? JSON.parse(req.body || '{}') : (req.body || {});
    const { kirtanId, teamId, count } = body;
    if (!kirtanId || !teamId) {
      return res.status(400).json({ ok: false, error: 'Missing kirtanId or teamId' });
    }
    const raw = await getBlobText(STATE_PATH);
    if (!raw) {
      return res.status(404).json({ ok: false, error: 'State not initialized yet' });
    }
    const parsed = JSON.parse(raw);
    const st = parsed.state || {};
    st.kirtanCounts = st.kirtanCounts && typeof st.kirtanCounts === 'object' ? st.kirtanCounts : {};
    st.kirtanCounts[kirtanId] = st.kirtanCounts[kirtanId] && typeof st.kirtanCounts[kirtanId] === 'object' ? st.kirtanCounts[kirtanId] : {};
    st.kirtanCounts[kirtanId][teamId] = Math.max(0, Math.round(Number(count) || 0));
    st.updatedAt = Date.now();

    const nextRev = (typeof parsed.rev === 'number' ? parsed.rev : 0) + 1;
    await putBlob(STATE_PATH, JSON.stringify({ rev: nextRev, state: st, updatedAt: Date.now() }), 'application/json; charset=utf-8');
    return res.status(200).json({ ok: true, rev: nextRev });
  } catch (err) {
    return res.status(500).json({ ok: false, error: String(err?.message || err) });
  }
}
