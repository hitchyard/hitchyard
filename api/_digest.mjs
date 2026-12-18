// New-article emails and newsletters to people who opted in themselves, plus the subscribe and unsubscribe pages.
// Rules live in supabase/migrations/20270103_hitchyard_newsletter.sql. Nothing is sent without the switch on and a mailing address.
import { htmlEmail } from './_emailhtml.mjs';
import { settings, rpc, mail, first } from './_roundtable.mjs';
const json = (body, status = 200) => Response.json(body, { status });
const clean = (v, n) => String(v ?? '').trim().slice(0, n);

export async function subscribe(request, env, send = fetch) {
  const c = settings(env);
  const b = await request.json().catch(() => null);
  if (!b || typeof b !== 'object') return json({ message: 'Send an email address.' }, 400);
  try {
    await rpc(c, send, 'hy_subscribe', { p_name: clean(b.name, 80), p_email: clean(b.email, 120), p_source: clean(b.source, 40), p_website: clean(b.website, 200) });
  } catch (e) { return json({ message: e.status === 400 ? e.message : 'Something went wrong. Please try again.' }, e.status === 400 ? 400 : 500); }
  return json({ ok: true });
}

const page = (title, body) => new Response(`<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="robots" content="noindex"><title>${title} | Hitchyard</title><link rel="stylesheet" href="/css/styles.css"></head><body><main class="lp"><div class="panel signup-card"><h2>${title}</h2>${body}</div></main></body></html>`,
  { headers: { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' } });
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// A link in an email only shows the button; the change happens on POST, so mail scanners cannot unsubscribe anyone.
export async function unsubscribe(request, env, send = fetch) {
  const c = settings(env);
  if (request.method === 'POST') {
    const t = clean((await request.formData().catch(() => new FormData())).get('t'), 40);
    if (!UUID.test(t)) return page('Link not valid', '<p>This unsubscribe link is not valid.</p>');
    await rpc(c, send, 'hy_unsubscribe', { p_token: t });
    return page('You are unsubscribed', '<p>You will not receive more emails from The Broker Ops Desk.</p>');
  }
  const t = clean(new URL(request.url).searchParams.get('t'), 40);
  if (!UUID.test(t)) return page('Link not valid', '<p>This unsubscribe link is not valid.</p>');
  return page('Unsubscribe', `<form method="post"><input type="hidden" name="t" value="${t}"><p>Stop emails from The Broker Ops Desk?</p><button>Unsubscribe</button></form>`);
}

const footer = (c, address, token) => {
  const lines = String(address || '').split(/\r?\n/).map((x) => x.trim()).filter(Boolean);
  const body = lines.filter(Boolean).join('\n');
  return `\n\nThe Broker Ops Desk\n${body}\n` +
    (token ? `Unsubscribe: ${c.site}/api/subscribe?t=${token}\n` : '(Test copy: real emails include an unsubscribe link.)\n');
};
const headersFor = (c, token) => (token ? { 'List-Unsubscribe': `<${c.site}/api/subscribe?t=${token}>` } : undefined);

// Called by the scheduler. Sends new-article emails and queued newsletters, up to 100 people each time.
export async function sendMailings(c, send = fetch) {
  const out = { articles: 0, newsletter: 0, test: false, status: 'ok' };
  if (!c.serviceKey) return { status: 'not set up' };
  const d = await rpc(c, send, 'hy_digest_due', {}, true);
  if (d.status !== 'ok') return { ...out, status: d.status };
  for (const a of d.items || []) {
    const ok = await mail(c, send, a.subscribers.map((s) => ({ to: [s.email], subject: a.title, headers: headersFor(c, s.token),
      text: `Hi ${first(s.name || 'there')},\n\n${a.summary ? `${a.summary}\n\n` : ''}Read it: ${c.site}/blog/${a.slug}\n\nThe next Freight Ops Roundtable is free: ${c.site}/roundtable?ref=email${footer(c, d.address, s.token)}`,
      html: htmlEmail({ body: `Hi ${first(s.name || 'there')},\n\n${a.summary ? `${a.summary}\n\n` : ''}Read it: ${c.site}/blog/${a.slug}\n\nThe next Freight Ops Roundtable is free: ${c.site}/roundtable?ref=email`, address: d.address, unsubscribe: `${c.site}/api/subscribe?t=${s.token}` }) })));
    if (ok) { await rpc(c, send, 'hy_digest_mark', { p_article: a.id, p_ids: a.subscribers.map((s) => s.id) }, true); out.articles += a.subscribers.length; }
  }
  const n = await rpc(c, send, 'hy_newsletter_due', {}, true);
  if (n.status !== 'ok' || !n.newsletter) return out;
  if (n.test) {
    const sent = await mail(c, send, [{ to: [c.admin], subject: `[Test] ${n.newsletter.subject}`, text: `${n.newsletter.body}${footer(c, n.address, null)}`,
      html: htmlEmail({ body: n.newsletter.body, address: n.address, unsubscribe: null }) }]);
    return { ...out, test: true, testSent: sent };
  }
  const ok = await mail(c, send, n.subscribers.map((s) => ({ to: [s.email], subject: n.newsletter.subject, headers: headersFor(c, s.token),
    text: `Hi ${first(s.name || 'there')},\n\n${n.newsletter.body}${footer(c, n.address, s.token)}`,
    html: htmlEmail({ body: `Hi ${first(s.name || 'there')},\n\n${n.newsletter.body}`, address: n.address, unsubscribe: `${c.site}/api/subscribe?t=${s.token}` }) })));
  if (ok) { await rpc(c, send, 'hy_newsletter_mark', { p_id: n.newsletter.id, p_ids: n.subscribers.map((s) => s.id) }, true); out.newsletter = n.subscribers.length; }
  return out;
}
