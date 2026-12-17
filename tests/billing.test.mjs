// Unit tests for api/_billing.mjs (no network, no database):  node --test tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { createHmac } from 'node:crypto';
import { verifySignature, encode, planOf, periodOf, settings, webhook, billing, catalog, resetCatalog } from '../api/_billing.mjs';

const SECRET = 'whsec_test_secret';
const sign = (body, t, secret = SECRET) => `t=${t},v1=${createHmac('sha256', secret).update(`${t}.${body}`).digest('hex')}`;
const NOW = 1_800_000_000_000;
const t = Math.floor(NOW / 1000);

test('signature: accepts a correct one', async () => {
  assert.equal(await verifySignature(SECRET, sign('{"a":1}', t), '{"a":1}', NOW), true);
});
test('signature: rejects wrong secret, changed body, old timestamp, missing or malformed header', async () => {
  assert.equal(await verifySignature(SECRET, sign('{"a":1}', t, 'other'), '{"a":1}', NOW), false);
  assert.equal(await verifySignature(SECRET, sign('{"a":1}', t), '{"a":2}', NOW), false);
  assert.equal(await verifySignature(SECRET, sign('{"a":1}', t - 301), '{"a":1}', NOW), false);
  assert.equal(await verifySignature(SECRET, sign('{"a":1}', t + 301), '{"a":1}', NOW), false);
  assert.equal(await verifySignature(SECRET, null, '{"a":1}', NOW), false);
  assert.equal(await verifySignature(SECRET, 't=abc,v1=zz', '{"a":1}', NOW), false);
  assert.equal(await verifySignature(SECRET, `t=${t}`, '{"a":1}', NOW), false);
  assert.equal(await verifySignature('', sign('{"a":1}', t), '{"a":1}', NOW), false);
});
test('signature: any one valid v1 is enough (key rotation)', async () => {
  const good = sign('x', t).split(',v1=')[1];
  assert.equal(await verifySignature(SECRET, `t=${t},v1=${'0'.repeat(64)},v1=${good}`, 'x', NOW), true);
});

test('encode: nested objects and arrays use Stripe brackets, and undefined is skipped', () => {
  const q = encode({ mode: 'subscription', line_items: [{ price: 'price_1', quantity: 1 }], metadata: { a: 'b' }, skip: undefined, none: null }).toString();
  assert.equal(decodeURIComponent(q), 'mode=subscription&line_items[0][price]=price_1&line_items[0][quantity]=1&metadata[a]=b');
});

// Prices are found by product name and amount. This is what Stripe's price list looks like.
const price = (id, name, cents, extra = {}) => ({ id, product: { name }, unit_amount: cents, currency: 'usd', created: 1, recurring: { interval: 'month', interval_count: 1 }, ...extra });
const PRICES = [
  price('price_core', 'Shipment Exception Desk', 34900),
  price('price_found', 'Shipment Exception Desk (Founding Rate)', 24900),
  price('price_growth', 'Multi-Workflow Exception Desk', 89900),
  price('price_scale', 'High-Volume Exception Desk', 179900),
  price('price_seat', 'Additional Team Seat', 2500),
  price('price_core_old', 'Shipment Exception Desk', 34900, { created: 0 }),            // an older duplicate: the newest wins
  price('price_core_year', 'Shipment Exception Desk', 349000, { recurring: { interval: 'year', interval_count: 1 } }),
  price('price_core_wrong', 'Shipment Exception Desk', 29900),                          // someone changed the amount: not the plan
];
const pricesSend = (log = []) => async (url) => { log.push(url); return Response.json({ data: PRICES, has_more: false }); };
const c = settings({ STRIPE_SECRET_KEY: 'sk_test' });
const sub = (id) => ({ items: { data: [{ price: { id }, current_period_start: 100, current_period_end: 200 }] } });

test('catalog: plans are found by product name and amount, newest price wins, look-alikes are ignored', async () => {
  resetCatalog();
  const cat = await catalog(c, pricesSend());
  assert.deepEqual(cat.byPlan, { core: 'price_core', founding: 'price_found', growth: 'price_growth', scale: 'price_scale' });
  assert.equal(cat.plans.price_core, 'core'); assert.equal(cat.plans.price_found, 'core');
  assert.equal(cat.plans.price_seat, undefined); assert.equal(cat.plans.price_core_wrong, undefined); assert.equal(cat.plans.price_core_year, undefined);
});
test('catalog: read once, then remembered', async () => {
  resetCatalog(); const log = [];
  await catalog(c, pricesSend(log)); await catalog(c, pricesSend(log));
  assert.equal(log.length, 1);
});
test('catalog: a Stripe failure is an error, not an empty catalog', async () => {
  resetCatalog();
  await assert.rejects(catalog(c, async () => new Response('{}', { status: 500 })), /Could not read Stripe prices/);
});
test('plan: matched by price id; the founding price is the core plan; anything else is null', async () => {
  resetCatalog(); const cat = await catalog(c, pricesSend());
  assert.equal(planOf(sub('price_core'), cat), 'core');
  assert.equal(planOf(sub('price_growth'), cat), 'growth');
  assert.equal(planOf(sub('price_scale'), cat), 'scale');
  assert.equal(planOf(sub('price_found'), cat), 'core');
  assert.equal(planOf(sub('price_other'), cat), null);
  assert.equal(planOf({ items: { data: [] } }, cat), null);
  // an add-on on the same subscription does not hide the plan
  assert.equal(planOf({ items: { data: [{ price: { id: 'price_seat' } }, { price: { id: 'price_growth' } }] } }, cat), 'growth');
});
test('period: read from the subscription item (new API) or the subscription (old API)', () => {
  assert.deepEqual(periodOf(sub('p')), { start: '1970-01-01T00:01:40.000Z', end: '1970-01-01T00:03:20.000Z' });
  assert.deepEqual(periodOf({ current_period_start: 100, current_period_end: 200, items: { data: [] } }),
    { start: '1970-01-01T00:01:40.000Z', end: '1970-01-01T00:03:20.000Z' });
  assert.deepEqual(periodOf({ items: { data: [] } }), { start: null, end: null });
});

const req = (method, body, headers = {}) => new Request('http://x/api', { method, body, headers });
test('webhook: refuses GET, an unset configuration, and a bad signature', async () => {
  assert.equal((await webhook(req('GET'), {})).status, 405);
  assert.equal((await webhook(req('POST', '{}'), {})).status, 503);
  const env = { STRIPE_WEBHOOK_SECRET: SECRET, STRIPE_SECRET_KEY: 'sk', SUPABASE_SERVICE_ROLE_KEY: 'k' };
  const never = async () => { throw new Error('must not reach the database'); };
  assert.equal((await webhook(req('POST', '{"id":"e","type":"invoice.created"}', { 'stripe-signature': 't=1,v1=aa' }), env, never, NOW)).status, 400);
  const body = '{"id":"e","type":"invoice.created"}';
  assert.equal((await webhook(req('POST', body, { 'stripe-signature': sign(body, t - 4000) }), env, never, NOW)).status, 400);
});
test('webhook: a repeated event is acknowledged without being handled again', async () => {
  const env = { STRIPE_WEBHOOK_SECRET: SECRET, STRIPE_SECRET_KEY: 'sk', SUPABASE_SERVICE_ROLE_KEY: 'k' };
  const body = '{"id":"evt_1","type":"invoice.created","data":{"object":{}}}';
  const calls = [];
  const send = async (url, opt) => { calls.push(url.split('/rpc/')[1]); return Response.json(false); };
  const res = await webhook(req('POST', body, { 'stripe-signature': sign(body, t) }), env, send, NOW);
  assert.equal(res.status, 200); assert.equal(await res.text(), 'Already handled');
  assert.deepEqual(calls, ['hy_stripe_event_begin']);
});
test('webhook: a failure answers 500 so Stripe retries, and records the error', async () => {
  const env = { STRIPE_WEBHOOK_SECRET: SECRET, STRIPE_SECRET_KEY: 'sk', SUPABASE_SERVICE_ROLE_KEY: 'k' };
  const body = JSON.stringify({ id: 'evt_2', type: 'invoice.paid', data: { object: { id: 'in_1', customer: 'cus_1' } } });
  const seen = [];
  const send = async (url, opt) => {
    const fn = url.split('/rpc/')[1]; seen.push([fn, JSON.parse(opt.body)]);
    if (fn === 'hy_stripe_event_begin') return Response.json(true);
    if (fn === 'hy_billing_invoice_status') return Response.json({ message: 'db down' }, { status: 500 });
    return Response.json(null);
  };
  const spy = console.error; console.error = () => {};
  const res = await webhook(req('POST', body, { 'stripe-signature': sign(body, t) }), env, send, NOW);
  console.error = spy;
  assert.equal(res.status, 500);
  assert.deepEqual(seen.at(-1)[1], { p_id: 'evt_2', p_status: 'error', p_note: 'db down' });
});

test('billing: needs sign-in, a known workspace and a valid action', async () => {
  const env = { STRIPE_SECRET_KEY: 'sk' };
  const post = (body, headers = {}) => billing(new Request('http://x', { method: 'POST', body: JSON.stringify(body), headers }), env, async () => { throw new Error('no network'); });
  assert.equal((await billing(req('GET'), env)).status, 405);
  assert.equal((await billing(req('POST', '{}'), {})).status, 503);
  assert.equal((await post({ action: 'portal', session: '11111111-1111-1111-1111-111111111111' })).status, 401);
  assert.equal((await post({ action: 'portal', session: 'nope' }, { authorization: 'Bearer t' })).status, 400);
});
