import { htmlFromText } from './_emailhtml.mjs';
// Ops Desk operations: save an application and send the welcome and owner emails,
// and let the owner send a roundtable invitation. Emails go out through Resend.
const STAGES = ['applied', 'interviewee', 'tester', 'pilot', 'paying', 'not_interested'];
const json = (body, status = 200) => Response.json(body, { status });

const settings = (env) => ({
  url: env.SUPABASE_URL || 'https://sdhwpzwbwtpkrfrcqxlw.supabase.co',
  anon: env.SUPABASE_ANON_KEY || 'sb_publishable__KZfPSQoMoen5PtPF1pRxQ_hg2LbzFF',
  key: env.RESEND_API_KEY,
  from: env.MAIL_FROM || 'The Broker Ops Desk <opsdesk@hitchyard.com>',
  // Replies go to a real inbox: replies to opsdesk@hitchyard.com are forwarded by Cloudflare Email Routing.
  admin: env.ADMIN_EMAIL || 'hitchyard@gmail.com',
});

async function rpc(c, send, fn, args, token) {
  const res = await send(`${c.url}/rest/v1/rpc/${fn}`, {
    method: 'POST',
    headers: { apikey: c.anon, Authorization: `Bearer ${token || c.anon}`, 'Content-Type': 'application/json' },
    body: JSON.stringify(args),
  });
  return { ok: res.ok, status: res.status, data: await res.json().catch(() => null) };
}

// Sends up to 100 messages per request. Returns how many Resend accepted, or an error message.
async function mail(c, send, messages) {
  if (!c.key) return { sent: 0, error: 'Email is not set up yet.' };
  let sent = 0;
  for (let i = 0; i < messages.length; i += 100) {
    const batch = messages.slice(i, i + 100).map((m) => ({ from: c.from, reply_to: c.admin, ...m, html: m.html || (m.text && htmlFromText(m.text)) || undefined }));
    const res = await send('https://api.resend.com/emails/batch', {
      method: 'POST',
      headers: { Authorization: `Bearer ${c.key}`, 'Content-Type': 'application/json' },
      body: JSON.stringify(batch),
    });
    if (!res.ok) return { sent, error: `Resend refused the email (${res.status}). Check that hitchyard.com is verified for sending.` };
    sent += batch.length;
  }
  return { sent };
}

const first = (name) => String(name).trim().split(/\s+/)[0].slice(0, 40);

export async function apply(request, env, send = fetch) {
  const c = settings(env);
  const b = await request.json().catch(() => null);
  if (!b || typeof b !== 'object') return json({ message: 'Send the form details.' }, 400);
  const s = (v) => (typeof v === 'string' ? v : '');
  const r = await rpc(c, send, 'hy_apply_network', {
    p_name: s(b.name), p_email: s(b.email), p_company: s(b.company), p_role: s(b.role),
    p_challenge: s(b.challenge), p_website: s(b.website), p_details: s(b.details),
  });
  if (!r.ok) return json({ message: r.data?.message || 'Something went wrong. Please try again.' }, 400);
  // Only a new application sends email, so applying twice does not send twice.
  if (r.data === true) {
    const name = s(b.name).trim(), email = s(b.email).trim().toLowerCase();
    const out = await mail(c, send, [
      { to: [email], subject: 'You applied to The Broker Ops Desk',
        text: `Hi ${first(name)},\n\nThanks for applying to The Broker Ops Desk, a free peer group for independent freight brokers.\n\nWe review each application personally. We will email you the details of the next Freight Ops Roundtable, a monthly 45-minute conversation about one real operational problem at a time.\n\nYou said your biggest problem is: ${s(b.challenge)}. If you want to add anything, just reply to this email.\n\nThe Broker Ops Desk\nhttps://hitchyard.com/\n` },
      { to: [c.admin], subject: `New Ops Desk application: ${s(b.company).slice(0, 80)}`,
        text: `${name}, ${s(b.role)} at ${s(b.company)}\n${email}\nBiggest problem: ${s(b.challenge)}\n${s(b.details) ? `Details: ${s(b.details)}\n` : ''}\nSet their stage in the Sign-ups panel at https://hitchyard.com/pilot\n` },
    ]).catch((e) => ({ error: e.message }));
    if (out.error) console.error(out.error);
  }
  return json({ ok: true });
}

export async function invite(request, env, send = fetch) {
  const c = settings(env);
  const token = (request.headers.get('authorization') || '').replace(/^Bearer /i, '');
  const b = await request.json().catch(() => null);
  const subject = typeof b?.subject === 'string' ? b.subject.trim() : '';
  const message = typeof b?.message === 'string' ? b.message.trim() : '';
  const stages = Array.isArray(b?.stages) ? b.stages.filter((x) => STAGES.includes(x)) : [];
  if (!token) return json({ message: 'Sign in first.' }, 401);
  if (!stages.length) return json({ message: 'Choose who to send it to.' }, 400);
  // Only the owner can list applicants, so this doubles as the permission check.
  const list = await rpc(c, send, 'hy_list_network', {}, token);
  if (!list.ok) return json({ message: 'Not allowed.' }, 403);
  const people = (list.data || []).filter((a) => stages.includes(a.stage));
  if (b?.preview) return json({ count: people.length });
  if (!subject || subject.length > 150) return json({ message: 'Add a subject of up to 150 characters.' }, 400);
  if (!message || message.length > 4000) return json({ message: 'Write a message of up to 4000 characters.' }, 400);
  if (!people.length) return json({ message: 'Nobody matches that choice.' }, 400);
  const out = await mail(c, send, people.map((a) => ({
    to: [a.email], subject,
    text: `Hi ${first(a.name)},\n\n${message}\n\nThe Broker Ops Desk\nReply to this email if you would like to stop getting roundtable invitations.\n`,
  })));
  return json({ sent: out.sent, error: out.error }, out.error && !out.sent ? 502 : 200);
}
