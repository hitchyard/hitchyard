// Fathom (free call recorder) calls this when a recorded call has been transcribed. The signature is checked,
// the transcript is saved privately, and it appears under Call transcripts on /growth.
const enc = new TextEncoder();

export async function verifyStandard(secret, headers, body, now = Date.now()) {
  const id = headers.get('webhook-id'), at = headers.get('webhook-timestamp'), given = headers.get('webhook-signature');
  if (!secret || !id || !at || !given || !(Math.abs(now / 1000 - Number(at)) <= 300)) return false;
  let raw;
  try { raw = Uint8Array.from(atob(secret.replace(/^whsec_/, '')), (c) => c.charCodeAt(0)); } catch { return false; }
  const key = await crypto.subtle.importKey('raw', raw, { name: 'HMAC', hash: 'SHA-256' }, false, ['verify']);
  for (const part of given.split(' ')) {
    const [version, sig] = part.split(',');
    if (version !== 'v1' || !sig) continue;
    let bytes;
    try { bytes = Uint8Array.from(atob(sig), (c) => c.charCodeAt(0)); } catch { continue; }
    if (await crypto.subtle.verify('HMAC', key, bytes, enc.encode(`${id}.${at}.${body}`))) return true;
  }
  return false;
}

const clock = (t) => (typeof t === 'string' && /^\d{1,2}:\d{2}(:\d{2})?$/.test(t) ? `[${t}] ` : '');
export function readCall(p) {
  const meeting = p.meeting && typeof p.meeting === 'object' ? p.meeting : {};
  const title = String(p.meeting_title || p.title || meeting.title || p.calendar_title || 'Recorded call').slice(0, 140);
  const when = p.recording_start_time || p.scheduled_start_time || p.created_at || meeting.created_at || '';
  const held = /^\d{4}-\d{2}-\d{2}/.test(String(when)) ? String(when).slice(0, 10) : null;
  const t = p.transcript;
  const body = Array.isArray(t)
    ? t.map((x) => `${clock(x.timestamp)}${(x.speaker && (x.speaker.display_name || x.speaker.name)) || x.speaker_name || (typeof x.speaker === 'string' ? x.speaker : 'Speaker')}: ${x.text || ''}`).join('\n')
    : typeof t === 'string' ? t : (t && t.text) || '';
  return { title, held, body, id: String(p.recording_id || p.id || meeting.recording_id || '') };
}

export async function handleFathom(request, env, send = fetch) {
  const raw = await request.text();
  if (!(await verifyStandard(env.FATHOM_WEBHOOK_SECRET, request.headers, raw))) return new Response('Bad signature', { status: 401 });
  let p;
  try { p = JSON.parse(raw); } catch { return new Response('Bad body', { status: 400 }); }
  const call = readCall(p);
  const external = call.id || request.headers.get('webhook-id');
  const res = await send(`${env.SUPABASE_URL}/rest/v1/rpc/hy_transcript_ingest`, { method: 'POST',
    headers: { apikey: env.SUPABASE_SERVICE_ROLE_KEY, Authorization: `Bearer ${env.SUPABASE_SERVICE_ROLE_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_external: external, p_title: call.title, p_held_on: call.held, p_body: call.body }) });
  if (!res.ok) { console.error(`Saving the transcript failed (${res.status})`); return new Response('Error', { status: 500 }); }
  return Response.json({ ok: true, result: await res.json().catch(() => null) });
}
