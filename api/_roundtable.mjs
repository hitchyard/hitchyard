import { htmlFromText } from './_emailhtml.mjs';
// Freight Ops Roundtable: registration (public), reminders and follow-ups (scheduler), feedback emails.
// Rules live in supabase/migrations/20261227_hitchyard_crm.sql. Emails go out through Resend and only go
// to people who registered themselves.
const json = (body, status = 200) => Response.json(body, { status });

export const settings = (env) => ({
  url: env.SUPABASE_URL || 'https://sdhwpzwbwtpkrfrcqxlw.supabase.co',
  anon: env.SUPABASE_ANON_KEY || 'sb_publishable__KZfPSQoMoen5PtPF1pRxQ_hg2LbzFF',
  serviceKey: env.SUPABASE_SERVICE_ROLE_KEY,
  mailKey: env.RESEND_API_KEY,
  mailFrom: env.MAIL_FROM || 'The Broker Ops Desk <opsdesk@hitchyard.com>',
  admin: env.ADMIN_EMAIL || 'hitchyard@gmail.com',
  site: (env.SITE_URL || 'https://hitchyard.com').replace(/\/$/, ''),
});
export async function rpc(c, send, fn, args = {}, service = false) {
  const key = service ? c.serviceKey : c.anon;
  const res = await send(`${c.url}/rest/v1/rpc/${fn}`, { method: 'POST',
    headers: { apikey: key, Authorization: `Bearer ${key}`, 'Content-Type': 'application/json' }, body: JSON.stringify(args) });
  const data = await res.json().catch(() => null);
  if (!res.ok) throw Object.assign(new Error(data?.message || `${fn} failed (${res.status})`), { status: res.status });
  return data;
}
export async function mail(c, send, messages) {
  if (!c.mailKey || !messages.length) return false;
  const res = await send('https://api.resend.com/emails/batch', { method: 'POST',
    headers: { Authorization: `Bearer ${c.mailKey}`, 'Content-Type': 'application/json' },
    body: JSON.stringify(messages.map(({ plain, ...m }) => ({ from: c.mailFrom, reply_to: c.admin, ...m, html: plain ? undefined : m.html || (m.text && htmlFromText(m.text)) || undefined }))) });
  if (!res.ok) console.error(`Resend refused the email (${res.status}): ${String(await res.text().catch(() => '')).slice(0, 300)}`);
  return res.ok;
}
export const first = (n) => String(n).trim().split(/\s+/)[0].slice(0, 40);
export const whenText = (iso) => new Date(iso).toLocaleString('en-US', { dateStyle: 'full', timeStyle: 'short', timeZone: 'America/Denver' }) + ' Mountain time';
const sign = '\nThe Broker Ops Desk\nReply to this email if you would like to stop hearing from us.\n';
// Every registration has a personal link; people who sign up through it are credited to them.
export const refCode = (token) => `r-${String(token || '').replace(/-/g, '').slice(0, 8)}`;
const shareLine = (c, token) => (token ? `\nKnow a broker who would get value from it? Send them your link: ${c.site}/roundtable?ref=${refCode(token)}\n` : '');

export async function register(request, env, send = fetch) {
  const c = settings(env);
  const b = await request.json().catch(() => null);
  if (!b || typeof b !== 'object') return json({ message: 'Send the form details.' }, 400);
  const s = (v) => (typeof v === 'string' ? v : '');
  let r;
  try {
    r = await rpc(c, send, 'hy_register_roundtable', { p_name: s(b.name), p_email: s(b.email), p_company: s(b.company), p_role: s(b.role),
      p_challenge: s(b.challenge), p_website: s(b.website), p_details: s(b.details) });
  } catch (e) { return json({ message: e.message || 'Something went wrong. Please try again.' }, 400); }
  const email = s(b.email).trim().toLowerCase(), name = s(b.name).trim();
  const out = [];
  if (r?.new_application || (r?.registered && !r?.already)) {
    if (r.confirm === false) { /* confirmation emails are switched off; the owner is still told */ }
    else if (r.registered) {
      out.push({ to: [email], subject: `You are registered: ${r.roundtable.title}`,
        text: `Hi ${first(name)},\n\nYou are registered for the ${r.roundtable.title}.\n\nWhen: ${whenText(r.roundtable.starts_at)}\n${r.roundtable.link ? `Join: ${r.roundtable.link}\n` : 'We will email the join link before the meeting.\n'}\nIt is a 45-minute conversation about one real operational problem. You said your biggest problem is: ${s(b.challenge)}. Come ready to share how you handle it today.\n\nWe will send a reminder the day before.\n${shareLine(c, r.token)}${sign}` });
    } else {
      out.push({ to: [email], subject: 'You applied to The Broker Ops Desk',
        text: `Hi ${first(name)},\n\nThanks for applying to The Broker Ops Desk, a free peer group for independent freight brokers.\n\nThe next Freight Ops Roundtable date is not set yet. We will email you as soon as it is.\n${sign}` });
    }
    out.push({ to: [c.admin], subject: `New roundtable ${r.registered ? 'registration' : 'application'}: ${s(b.company).slice(0, 80)}`,
      text: `${name}, ${s(b.role)} at ${s(b.company)}\n${email}\nBiggest problem: ${s(b.challenge)}\nManage it at ${c.site}/growth\n` });
  }
  try {
    const sent = await mail(c, send, out);
    if (sent && r?.registered && !r.already && c.serviceKey) {
      const id = await rpc(c, send, 'hy_registration_id', { p_token: r.token }, true);
      if (id) await rpc(c, send, 'hy_registration_mark', { p_ids: [id], p_kind: 'confirmation' }, true);
    }
  } catch (e) { console.error(e.message); }
  return json({ ok: true, registered: Boolean(r?.registered), roundtable: r?.roundtable || null, ref: r?.registered ? refCode(r.token) : null });
}

// Reminders (the day before) and thank-you / feedback emails (after the owner marks the meeting done).
export async function sendDue(c, send = fetch) {
  if (!c.serviceKey) return { status: 'not set up' };
  const due = await rpc(c, send, 'hy_roundtable_mail_due', {}, true);
  const out = { status: 'ok', reminders: 0, followups: 0 };
  if (due.reminders?.length) {
    const ok = await mail(c, send, due.reminders.map((g) => ({ to: [g.email], subject: `Tomorrow: ${g.title}`,
      text: `Hi ${first(g.name)},\n\nA reminder that the ${g.title} is coming up.\n\nWhen: ${whenText(g.starts_at)}\n${g.link ? `Join: ${g.link}\n` : ''}\nThink of one real operational problem from this week. We will start with yours.\n${shareLine(c, g.token)}${sign}` })));
    if (ok) { await rpc(c, send, 'hy_registration_mark', { p_ids: due.reminders.map((g) => g.id), p_kind: 'reminder' }, true); out.reminders = due.reminders.length; }
  }
  if (due.followups?.length) {
    const ok = await mail(c, send, due.followups.map((g) => ({ to: [g.email],
      subject: g.status === 'attended' ? `Thank you for joining ${g.title}` : `Sorry we missed you at ${g.title}`,
      text: g.status === 'attended'
        ? `Hi ${first(g.name)},\n\nThank you for joining the ${g.title}.\n\nTwo minutes of feedback helps us make the next one better: ${c.site}/feedback?t=${g.token}\n${shareLine(c, g.token)}${sign}`
        : `Hi ${first(g.name)},\n\nSorry we missed you at the ${g.title}. We will email the next date.\n\nIf you have thoughts on what would make it easier to join, tell us here: ${c.site}/feedback?t=${g.token}\n${sign}` })));
    if (ok) { await rpc(c, send, 'hy_registration_mark', { p_ids: due.followups.map((g) => g.id), p_kind: 'followup' }, true); out.followups = due.followups.length; }
  }
  return out;
}
