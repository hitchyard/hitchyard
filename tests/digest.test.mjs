// node --test tests/digest.test.mjs   (no setup: Supabase and Resend are faked)
import test from 'node:test';
import assert from 'node:assert/strict';
import { subscribe, unsubscribe, sendMailings } from '../api/_digest.mjs';
import { settings } from '../api/_roundtable.mjs';

const env = { SUPABASE_SERVICE_ROLE_KEY: 'svc', RESEND_API_KEY: 're_x', ADMIN_EMAIL: 'owner@b.test' };
const c = settings(env);
const TOKEN = '11111111-2222-3333-4444-555555555555';
function world({ digest = { status: 'ok', address: '1 Main St, Provo UT', items: [] }, news = { status: 'ok', newsletter: null }, fail = null } = {}) {
  const w = { rpcs: [], mails: [] };
  w.send = async (url, init = {}) => {
    const u = String(url);
    if (u.includes('/rpc/')) {
      const fn = u.split('/rpc/')[1], args = JSON.parse(init.body || '{}'); w.rpcs.push([fn, args]);
      if (fail && fn === fail.fn) return new Response(JSON.stringify({ message: fail.message }), { status: fail.status });
      const body = fn === 'hy_digest_due' ? digest : fn === 'hy_newsletter_due' ? news : null;
      return new Response(JSON.stringify(body), { status: 200 });
    }
    if (u.includes('resend.com')) { w.mails.push(...JSON.parse(init.body)); return new Response('{}', { status: 200 }); }
    return new Response('{}', { status: 404 });
  };
  return w;
}
const req = (body) => new Request('https://x.test/api/subscribe', { method: 'POST', body: JSON.stringify(body) });

test('subscribe passes the details to the database and ignores nothing else', async () => {
  const w = world();
  const r = await subscribe(req({ name: 'Ann', email: 'a@b.co', source: 'roundtable', website: '' }), env, w.send);
  assert.equal(r.status, 200);
  assert.deepEqual(w.rpcs[0], ['hy_subscribe', { p_name: 'Ann', p_email: 'a@b.co', p_source: 'roundtable', p_website: '' }]);
});
test('a bad email shows the database message; other errors stay generic', async () => {
  let w = world({ fail: { fn: 'hy_subscribe', status: 400, message: 'Enter a valid email address' } });
  let r = await subscribe(req({ email: 'x' }), env, w.send);
  assert.equal(r.status, 400); assert.equal((await r.json()).message, 'Enter a valid email address');
  w = world({ fail: { fn: 'hy_subscribe', status: 500, message: 'secret detail' } });
  r = await subscribe(req({ email: 'a@b.co' }), env, w.send);
  assert.equal(r.status, 500); assert.ok(!(await r.text()).includes('secret'));
});
test('the unsubscribe link only shows a button; the change needs a POST', async () => {
  const w = world();
  const page = await unsubscribe(new Request(`https://x.test/api/subscribe?t=${TOKEN}`), env, w.send);
  assert.match(await page.text(), /<button>Unsubscribe<\/button>/); assert.equal(w.rpcs.length, 0);
  const done = await unsubscribe(new Request('https://x.test/api/subscribe', { method: 'POST', body: new URLSearchParams({ t: TOKEN }) }), env, w.send);
  assert.match(await done.text(), /You are unsubscribed/); assert.deepEqual(w.rpcs[0], ['hy_unsubscribe', { p_token: TOKEN }]);
  const bad = await unsubscribe(new Request('https://x.test/api/subscribe?t=nope'), env, w.send);
  assert.match(await bad.text(), /not valid/);
});
test('a new article goes to each subscriber with an unsubscribe link, the address, and is marked sent', async () => {
  const w = world({ digest: { status: 'ok', address: '1 Main St, Provo UT', items: [{ id: 7, slug: 'tonu', title: 'TONU proof', summary: 'Short summary.', subscribers: [{ id: 1, email: 'a@b.co', name: 'Ann Lee', token: TOKEN }] }] } });
  const out = await sendMailings(c, w.send);
  assert.equal(out.articles, 1); assert.equal(w.mails.length, 1);
  const m = w.mails[0];
  assert.deepEqual(m.to, ['a@b.co']); assert.equal(m.subject, 'TONU proof');
  assert.match(m.text, /Hi Ann,/); assert.match(m.text, /hitchyard\.com\/blog\/tonu/); assert.match(m.text, /1 Main St, Provo UT/); assert.match(m.text, new RegExp(`api/subscribe\\?t=${TOKEN}`));
  assert.ok(m.headers['List-Unsubscribe'].includes(TOKEN));
  assert.deepEqual(w.rpcs.find((x) => x[0] === 'hy_digest_mark')[1], { p_article: 7, p_ids: [1] });
});
test('nothing is sent when the switch is off or there is no mailing address', async () => {
  for (const status of ['off', 'needs address']) {
    const w = world({ digest: { status, items: [] } });
    const out = await sendMailings(c, w.send);
    assert.equal(out.status, status); assert.equal(w.mails.length, 0);
  }
});
test('a test newsletter goes only to the owner; a real one goes to subscribers and is marked', async () => {
  let w = world({ news: { status: 'ok', test: true, address: 'Addr', newsletter: { id: 3, subject: 'Recap', body: 'Body text here.' }, subscribers: [] } });
  let out = await sendMailings(c, w.send);
  assert.equal(out.test, true); assert.deepEqual(w.mails.map((m) => m.to), [['owner@b.test']]); assert.match(w.mails[0].subject, /^\[Test\]/);
  assert.ok(!w.rpcs.some((x) => x[0] === 'hy_newsletter_mark'));
  w = world({ news: { status: 'ok', address: 'Addr', newsletter: { id: 3, subject: 'Recap', body: 'Body text here.' }, subscribers: [{ id: 1, email: 'a@b.co', name: '', token: TOKEN }, { id: 2, email: 'c@d.co', name: 'Cy', token: TOKEN.replace('1', '2') }] } });
  out = await sendMailings(c, w.send);
  assert.equal(out.newsletter, 2); assert.equal(w.mails.length, 2); assert.match(w.mails[0].text, /Hi there,/);
  assert.deepEqual(w.rpcs.find((x) => x[0] === 'hy_newsletter_mark')[1], { p_id: 3, p_ids: [1, 2] });
});

test('the single function routes JSON to subscribe and a form post to unsubscribe', async () => {
  const { POST } = await import('../api/subscribe.mjs');
  const seen = [], realFetch = globalThis.fetch;
  globalThis.fetch = async (u, i) => { seen.push(String(u).split('/rpc/')[1]); return new Response('true', { status: 200 }); };
  process.env.SUPABASE_SERVICE_ROLE_KEY = 'svc';
  try {
    await POST(new Request('https://x.test/api/subscribe', { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ email: 'a@b.co' }) }));
    const page = await POST(new Request('https://x.test/api/subscribe', { method: 'POST', headers: { 'content-type': 'application/x-www-form-urlencoded' }, body: `t=${TOKEN}` }));
    assert.match(await page.text(), /You are unsubscribed/);
  } finally { globalThis.fetch = realFetch; }
  assert.deepEqual(seen, ['hy_subscribe', 'hy_unsubscribe']);
});
