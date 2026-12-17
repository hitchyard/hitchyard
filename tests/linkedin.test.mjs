// node --test tests/linkedin.test.mjs   (no setup: Supabase, LinkedIn and Resend are faked)
import test from 'node:test';
import assert from 'node:assert/strict';
import { seal, open, makeState, readState, littleText, retryable, handle, callback, settings } from '../api/_linkedin.mjs';

const env = { SUPABASE_SERVICE_ROLE_KEY: 'svc', LINKEDIN_CLIENT_ID: 'cid', LINKEDIN_CLIENT_SECRET: 'sec', RESEND_API_KEY: 're_x' };
const c = settings(env);
const DAY = 86400000, NOW = Date.parse('2027-01-10T12:00:00Z');

// A fake world: database functions, LinkedIn and Resend. `calls` records everything sent out.
function world({ conn = null, due = [], li = () => new Response('{}', { status: 201, headers: { 'x-restli-id': 'urn:li:share:77' } }), owner = 'Matt' } = {}) {
  const w = { calls: [], conn, due, results: [], mails: [], warned: 0, saved: null, cleared: 0 };
  w.send = async (url, init = {}) => {
    w.calls.push({ url: String(url), init });
    const u = String(url);
    if (u.includes('/rest/v1/rpc/')) {
      const fn = u.split('/rpc/')[1], args = JSON.parse(init.body || '{}');
      const ok = (d) => new Response(JSON.stringify(d), { status: 200 });
      if (fn === 'hy_owner_check') return ok(init.headers.Authorization === 'Bearer owner-token' ? owner : null);
      if (fn === 'hy_linkedin_get') return ok(w.conn);
      if (fn === 'hy_linkedin_set') { w.saved = args; return ok(null); }
      if (fn === 'hy_linkedin_clear') { w.cleared++; return ok(null); }
      if (fn === 'hy_linkedin_warned') { w.warned++; return ok(null); }
      if (fn === 'hy_reschedule_stale') { w.rescheduled = (w.rescheduled || 0) + 1; return ok(0); }
      if (fn === 'hy_post_claim_due') { const d = w.due; w.due = []; return ok(d); }
      if (fn === 'hy_post_claim_one') return ok(args.p_id === 5 ? [{ id: 5, body: 'Hello', status: 'publishing' }] : []);
      if (fn === 'hy_post_result') { w.results.push(args); return ok(args.p_ok ? 'published' : args.p_retry ? 'retry' : 'failed'); }
    }
    if (u === 'https://api.linkedin.com/rest/posts') return li(init);
    if (u === 'https://www.linkedin.com/oauth/v2/accessToken') return new Response(JSON.stringify({ access_token: 'AT-secret', expires_in: 5184000 }), { status: 200 });
    if (u === 'https://api.resend.com/emails') { w.mails.push(JSON.parse(init.body)); return new Response('{}', { status: 200 }); }
    throw new Error('unexpected call ' + u);
  };
  return w;
}
const connected = (days = 40) => ({ org_id: '12345', token_enc: seal(c, 'AT-secret'), expires_at: new Date(NOW + days * DAY).toISOString(), warned_at: null });
const post = (id, body = 'Missing POD? Call the driver (first).') => ({ id, body, status: 'publishing' });
const req = (method, body, token) => new Request('https://hitchyard.com/api/linkedin', {
  method, headers: { 'Content-Type': 'application/json', ...(token && { Authorization: `Bearer ${token}` }) }, body: body && JSON.stringify(body),
});

test('secrets are encrypted and tamper-proof', () => {
  const s = seal(c, 'token-123');
  assert.ok(!s.includes('token-123'));
  assert.equal(open(c, s), 'token-123');
  assert.notEqual(seal(c, 'token-123'), s);
  assert.throws(() => open({ clientSecret: 'other' }, s));
  assert.throws(() => open(c, s.slice(0, -4) + 'AAAA'));
});

test('state is signed and expires', () => {
  const s = makeState(c, { org: '1' }, NOW);
  assert.equal(readState(c, s, NOW + 1000).org, '1');
  assert.equal(readState(c, s, NOW + 16 * 60 * 1000), null);
  assert.equal(readState(c, s.replace(/.$/, 'x'), NOW), null);
  assert.equal(readState({ clientSecret: 'other' }, s, NOW), null);
  assert.equal(readState(c, 'garbage', NOW), null);
});

test('reserved characters are escaped but hashtags still work', () => {
  assert.equal(littleText('Call (the driver) #freight_ops now_'), 'Call \\(the driver\\) #freight_ops now\\_');
  assert.equal(littleText('a|b {c} @d [e] <f> *g* ~h \\i'), 'a\\|b \\{c\\} \\@d \\[e\\] \\<f\\> \\*g\\* \\~h \\\\i');
});

test('only temporary problems are retried', () => {
  for (const s of [0, 408, 429, 500, 503]) assert.ok(retryable(s), s);
  for (const s of [400, 401, 403, 404, 422]) assert.ok(!retryable(s), s);
});

test('scheduler: nothing happens until LinkedIn is set up and connected', async () => {
  assert.equal((await (await handle(req('GET'), {}, world().send, NOW)).json()).status, 'not set up');
  const w = world();
  assert.equal((await (await handle(req('GET'), env, w.send, NOW)).json()).status, 'not connected');
  assert.equal(w.calls.filter((x) => x.url.includes('hy_post_claim')).length, 0);
});

test('scheduler publishes a due post with the right request and records the link', async () => {
  const w = world({ conn: connected(), due: [post(1)] });
  const out = await (await handle(req('GET'), env, w.send, NOW)).json();
  assert.deepEqual([out.status, out.published], ['ok', 1]);
  const sent = w.calls.find((x) => x.url === 'https://api.linkedin.com/rest/posts');
  assert.equal(sent.init.headers.Authorization, 'Bearer AT-secret');
  assert.equal(sent.init.headers['LinkedIn-Version'], '202611');
  assert.equal(sent.init.headers['X-Restli-Protocol-Version'], '2.0.0');
  const b = JSON.parse(sent.init.body);
  assert.equal(b.author, 'urn:li:organization:12345');
  assert.equal(b.lifecycleState, 'PUBLISHED');
  assert.equal(b.commentary, 'Missing POD? Call the driver \\(first\\).');
  assert.deepEqual([w.results[0].p_ok, w.results[0].p_urn, w.results[0].p_url],
    [true, 'urn:li:share:77', 'https://www.linkedin.com/feed/update/urn:li:share:77/']);
  assert.equal(w.mails.length, 0);
});

test('a temporary failure is retried and does not email', async () => {
  const w = world({ conn: connected(), due: [post(2)], li: () => new Response('{}', { status: 503 }) });
  const out = await (await handle(req('GET'), env, w.send, NOW)).json();
  assert.equal(out.retry, 1);
  assert.deepEqual([w.results[0].p_ok, w.results[0].p_retry], [false, true]);
  assert.equal(w.mails.length, 0);
});

test('a network error is retried', async () => {
  const w = world({ conn: connected(), due: [post(2)], li: () => { throw new Error('socket hang up'); } });
  const out = await (await handle(req('GET'), env, w.send, NOW)).json();
  assert.equal(out.retry, 1);
  assert.match(w.results[0].p_error, /Could not reach LinkedIn/);
});

test('a permission failure is final and emails the owner', async () => {
  const w = world({ conn: connected(), due: [post(3, 'Roundtable on Thursday')],
    li: () => new Response(JSON.stringify({ message: 'Not enough permissions' }), { status: 403 }) });
  const out = await (await handle(req('GET'), env, w.send, NOW)).json();
  assert.equal(out.failed, 1);
  assert.equal(w.results[0].p_retry, false);
  assert.match(w.results[0].p_error, /Community Management API/);
  assert.equal(w.mails.length, 1);
  assert.deepEqual(w.mails[0].to, ['hitchyard@gmail.com']);
  assert.match(w.mails[0].text, /Roundtable on Thursday/);
});

test('an expired connection publishes nothing and warns once', async () => {
  const w = world({ conn: connected(-1), due: [post(4)] });
  const out = await (await handle(req('GET'), env, w.send, NOW)).json();
  assert.deepEqual([out.status, out.published], ['expired', 0]);
  assert.equal(w.mails.length, 1);
  assert.equal(w.warned, 1);
  assert.equal(w.calls.filter((x) => x.url.includes('hy_post_claim_due')).length, 0);
  const again = world({ conn: { ...connected(-1), warned_at: 'x' } });
  await handle(req('GET'), env, again.send, NOW);
  assert.equal(again.mails.length, 0);
});

test('a connection that expires soon sends one warning and still publishes', async () => {
  const w = world({ conn: connected(3), due: [post(6)] });
  const out = await (await handle(req('GET'), env, w.send, NOW)).json();
  assert.equal(out.published, 1);
  assert.equal(w.mails.length, 1);
  assert.match(w.mails[0].subject, /expires soon/);
});

test('owner actions: only the owner, with a signed connect link', async () => {
  const w = world();
  assert.equal((await handle(req('POST', { action: 'connect', org_id: '1' }), env, w.send, NOW)).status, 403);
  assert.equal((await handle(req('POST', { action: 'connect', org_id: '1' }, 'member-token'), env, w.send, NOW)).status, 403);
  assert.equal((await handle(req('POST', { action: 'connect', org_id: 'abc' }, 'owner-token'), env, w.send, NOW)).status, 400);
  assert.equal((await handle(req('POST', { action: 'connect', org_id: '1' }, 'owner-token'), {}, w.send, NOW)).status, 503);
  const res = await handle(req('POST', { action: 'connect', org_id: '5515715' }, 'owner-token'), env, w.send, NOW);
  const url = new URL((await res.json()).url);
  assert.equal(url.origin + url.pathname, 'https://www.linkedin.com/oauth/v2/authorization');
  assert.equal(url.searchParams.get('scope'), 'w_organization_social');
  assert.equal(url.searchParams.get('redirect_uri'), 'https://hitchyard.com/api/linkedin-callback');
  assert.equal(url.searchParams.get('client_id'), 'cid');
  const st = readState(c, url.searchParams.get('state'), NOW);
  assert.deepEqual([st.org, st.by], ['5515715', 'Matt']);
  assert.equal((await handle(req('POST', { action: 'disconnect' }, 'owner-token'), env, w.send, NOW)).status, 200);
  assert.equal(w.cleared, 1);
  assert.equal((await handle(req('POST', { action: 'nope' }, 'owner-token'), env, w.send, NOW)).status, 400);
  assert.equal((await handle(req('PUT'), env, w.send, NOW)).status, 405);
});

test('publish now: needs a connection and an approved post', async () => {
  const w = world();
  assert.equal((await handle(req('POST', { action: 'publish_now', id: 5 }, 'owner-token'), env, w.send, NOW)).status, 409);
  const w2 = world({ conn: connected() });
  assert.equal((await handle(req('POST', { action: 'publish_now', id: 9 }, 'owner-token'), env, w2.send, NOW)).status, 409);
  const ok = await handle(req('POST', { action: 'publish_now', id: 5 }, 'owner-token'), env, w2.send, NOW);
  assert.deepEqual(await ok.json(), { state: 'published' });
  const w3 = world({ conn: connected(-2) });
  assert.equal((await handle(req('POST', { action: 'publish_now', id: 5 }, 'owner-token'), env, w3.send, NOW)).status, 409);
});

test('callback stores the tokens encrypted and rejects a forged state', async () => {
  const w = world();
  const state = makeState(c, { org: '5515715', by: 'Matt' }, NOW);
  const url = (s, extra = '') => new Request(`https://hitchyard.com/api/linkedin-callback?code=abc&state=${encodeURIComponent(s)}${extra}`);
  const res = await callback(url(state), env, w.send, NOW);
  assert.equal(res.status, 302);
  assert.equal(res.headers.get('location'), 'https://hitchyard.com/growth?linkedin=connected');
  assert.equal(w.saved.p_org, '5515715');
  assert.ok(!JSON.stringify(w.saved).includes('AT-secret'));
  assert.equal(open(c, w.saved.p_token), 'AT-secret');
  assert.equal(new Date(w.saved.p_expires).getTime(), NOW + 5184000 * 1000);
  const exchange = w.calls.find((x) => x.url.endsWith('/accessToken'));
  assert.match(exchange.init.body, /client_secret=sec/);
  assert.match(exchange.init.body, /redirect_uri=https%3A%2F%2Fhitchyard.com%2Fapi%2Flinkedin-callback/);

  const w2 = world();
  assert.equal((await callback(url(state.replace(/.$/, 'x')), env, w2.send, NOW)).status, 401);
  assert.equal(w2.saved, null);
  assert.equal((await callback(url(state), env, w2.send, NOW + DAY)).status, 401);
  const denied = await callback(new Request('https://hitchyard.com/api/linkedin-callback?error=user_cancelled_authorize'), env, w2.send, NOW);
  assert.equal(denied.headers.get('location'), 'https://hitchyard.com/growth?linkedin=declined');
});
