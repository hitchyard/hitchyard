// Takes Resend's "email.received" webhook, checks its signature, and stores the
// PDF and photo attachments for the team the message was addressed to.
const TYPES = { pdf: 'application/pdf', png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg' };
const MAX_BYTES = 10 * 1024 * 1024;
const MAX_FILES = 8;
const GMAIL = 'forwarding-noreply@google.com';
const enc = new TextEncoder();

const b64 = (bytes) => {
  let s = '';
  for (let i = 0; i < bytes.length; i += 32768) s += String.fromCharCode(...bytes.subarray(i, i + 32768));
  return btoa(s);
};

export async function verify(secret, headers, body, now = Date.now()) {
  const id = headers.get('svix-id'), at = headers.get('svix-timestamp'), given = headers.get('svix-signature');
  if (!id || !at || !given || !(Math.abs(now / 1000 - Number(at)) <= 300)) return false;
  const key = await crypto.subtle.importKey('raw',
    Uint8Array.from(atob(secret.replace(/^whsec_/, '')), (c) => c.charCodeAt(0)),
    { name: 'HMAC', hash: 'SHA-256' }, false, ['verify']);
  for (const part of given.split(' ')) {
    const [version, sig] = part.split(',');
    if (version !== 'v1' || !sig) continue;
    let bytes;
    try { bytes = Uint8Array.from(atob(sig), (c) => c.charCodeAt(0)); } catch { continue; }
    if (await crypto.subtle.verify('HMAC', key, bytes, enc.encode(`${id}.${at}.${body}`))) return true;
  }
  return false;
}

// The team codes among all the addresses a message was sent or forwarded to.
export function codes(data, domain) {
  const all = [data.to, data.cc, data.bcc, data.received_for].flat().filter((a) => typeof a === 'string');
  return [...new Set(all.map((a) => (a.match(/<([^>]*)>/)?.[1] ?? a).trim().toLowerCase())
    .filter((a) => a.endsWith(`@${domain}`)).map((a) => a.slice(0, -domain.length - 1)))].slice(0, 10);
}

export async function handle(req, env, send = fetch) {
  if (req.method !== 'POST') return new Response('Method not allowed', { status: 405 });
  if (!env.RESEND_WEBHOOK_SECRET || !env.RESEND_API_KEY) return new Response('Not set up', { status: 503 });
  const body = await req.text();
  if (!await verify(env.RESEND_WEBHOOK_SECRET, req.headers, body)) return new Response('Bad signature', { status: 401 });
  const event = JSON.parse(body);
  if (event.type !== 'email.received') return new Response('Ignored');
  const data = event.data ?? {};
  const to = codes(data, env.INTAKE_DOMAIN || 'in.hitchyard.com');
  if (!to.length) return new Response('No team');

  const rpc = async (fn, args) => {
    const res = await send(`${env.SUPABASE_URL}/rest/v1/rpc/${fn}`, {
      method: 'POST',
      headers: { apikey: env.SUPABASE_SERVICE_ROLE_KEY, Authorization: `Bearer ${env.SUPABASE_SERVICE_ROLE_KEY}`, 'Content-Type': 'application/json' },
      body: JSON.stringify(args),
    });
    if (!res.ok) throw new Error(`${fn} failed: ${res.status}`);
    return res.json();
  };
  if (!await rpc('hy_intake_known', { p_codes: to })) return new Response('No team');

  const save = (file, filename, type, bytes) => rpc('hy_receive_email', {
    p_codes: to, p_email_id: data.email_id, p_attachment_id: file, p_sender: data.from ?? '',
    p_subject: data.subject ?? '', p_filename: filename, p_type: type, p_data: bytes,
  });
  // Gmail will not auto-forward until the person enters the code from this message.
  if (String(data.from).toLowerCase().includes(GMAIL)) {
    await save('notice', '', '', null);
    return new Response('Stored');
  }
  if (!data.attachments?.length) return new Response('No attachments');

  const list = await send(`https://api.resend.com/emails/receiving/${encodeURIComponent(data.email_id)}/attachments?limit=100`,
    { headers: { Authorization: `Bearer ${env.RESEND_API_KEY}` } });
  if (!list.ok) return new Response('Could not list attachments', { status: 502 }); // Resend retries

  let kept = 0;
  for (const a of (await list.json()).data ?? []) {
    const name = String(a.filename ?? '');
    const type = Object.values(TYPES).includes(a.content_type) ? a.content_type : TYPES[name.split('.').pop().toLowerCase()];
    // Small inline pictures are logos in email signatures.
    const logo = type?.startsWith('image/') && a.content_disposition === 'inline' && a.size < 30_000;
    if (!type || logo || a.size > MAX_BYTES || kept >= MAX_FILES) continue;
    const file = await send(a.download_url);
    if (!file.ok) return new Response('Could not download', { status: 502 });
    const bytes = new Uint8Array(await file.arrayBuffer());
    if (!bytes.length || bytes.length > MAX_BYTES) continue;
    await save(a.id, name, type, b64(bytes));
    kept++;
  }
  return new Response('Stored');
}
