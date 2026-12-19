// Circleback (free call recorder) calls this when a recorded call is ready. The signature is checked,
// the transcript is saved privately, and it appears under Call transcripts on /growth.
const enc = new TextEncoder();

const hex = (bytes) => [...new Uint8Array(bytes)].map((b) => b.toString(16).padStart(2, '0')).join('');
export async function verifySignature(secret, header, body) {
  if (!secret || !header) return false;
  const key = await crypto.subtle.importKey('raw', enc.encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const want = hex(await crypto.subtle.sign('HMAC', key, enc.encode(body)));
  const got = String(header).trim().toLowerCase().replace(/^sha256=/, '');
  if (got.length !== want.length) return false;
  let diff = 0;
  for (let i = 0; i < want.length; i++) diff |= want.charCodeAt(i) ^ got.charCodeAt(i);
  return diff === 0;
}

const clock = (s) => {
  if (typeof s !== 'number' || !isFinite(s) || s < 0) return '';
  const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), x = Math.floor(s % 60);
  return `[${h ? `${h}:${String(m).padStart(2, '0')}` : m}:${String(x).padStart(2, '0')}] `;
};
export function readCall(p) {
  const when = String(p.createdAt || '');
  const t = p.transcript;
  const body = Array.isArray(t)
    ? t.map((x) => `${clock(x.timestamp)}${x.speaker || 'Speaker'}: ${x.text || ''}`).join('\n')
    : typeof t === 'string' ? t : '';
  return { title: String(p.name || 'Recorded call').slice(0, 140), held: /^\d{4}-\d{2}-\d{2}/.test(when) ? when.slice(0, 10) : null, body, id: p.id ? `cb-${p.id}` : '' };
}

export async function handleCircleback(request, env, send = fetch) {
  const raw = await request.text();
  if (!(await verifySignature(env.CIRCLEBACK_SIGNING_SECRET, request.headers.get('x-signature'), raw))) return new Response('Bad signature', { status: 401 });
  let p;
  try { p = JSON.parse(raw); } catch { return new Response('Bad body', { status: 400 }); }
  const call = readCall(p);
  const res = await send(`${env.SUPABASE_URL}/rest/v1/rpc/hy_transcript_ingest`, { method: 'POST',
    headers: { apikey: env.SUPABASE_SERVICE_ROLE_KEY, Authorization: `Bearer ${env.SUPABASE_SERVICE_ROLE_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_external: call.id || null, p_title: call.title, p_held_on: call.held, p_body: call.body }) });
  if (!res.ok) { console.error(`Saving the transcript failed (${res.status})`); return new Response('Error', { status: 500 }); }
  return Response.json({ ok: true, result: await res.json().catch(() => null) });
}
