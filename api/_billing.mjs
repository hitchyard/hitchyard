// Billing on Stripe: subscriptions through Checkout, the customer portal, and one extra
// invoice line each month for the additional exception reviews the customer authorized.
// The database (supabase/migrations/20261223_hitchyard_billing.sql) decides what is billable;
// this file only talks to Stripe and copies Stripe's state back. Secrets come from the environment.
const enc = new TextEncoder();
const json = (body, status = 200) => Response.json(body, { status });
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const idOf = (x) => (typeof x === 'string' ? x : x?.id ?? null);
const iso = (secs) => (Number.isFinite(secs) ? new Date(secs * 1000).toISOString() : null);

// Stripe's own subscription statuses, mapped onto the ones the database knows.
const STATUS = {
  incomplete: 'incomplete', incomplete_expired: 'canceled', trialing: 'trialing', active: 'active',
  past_due: 'past_due', canceled: 'canceled', unpaid: 'unpaid', paused: 'unpaid',
};

export const settings = (env) => ({
  stripeKey: env.STRIPE_SECRET_KEY,
  webhookSecret: env.STRIPE_WEBHOOK_SECRET,
  serviceKey: env.SUPABASE_SERVICE_ROLE_KEY,
  url: env.SUPABASE_URL || 'https://sdhwpzwbwtpkrfrcqxlw.supabase.co',
  anon: env.SUPABASE_ANON_KEY || 'sb_publishable__KZfPSQoMoen5PtPF1pRxQ_hg2LbzFF',
  site: (env.SITE_URL || 'https://hitchyard.com').replace(/\/$/, ''),
  automaticTax: env.STRIPE_AUTOMATIC_TAX === '1',
  taxCode: env.STRIPE_TAX_CODE,
  apiVersion: env.STRIPE_API_VERSION,
});

// ---- Stripe signature (Stripe-Signature: t=...,v1=...) ----
const hexBytes = (hex) => (/^([0-9a-f]{2})+$/i.test(hex) ? Uint8Array.from(hex.match(/../g), (h) => parseInt(h, 16)) : null);

export async function verifySignature(secret, header, body, now = Date.now(), toleranceSeconds = 300) {
  if (!secret || !header) return false;
  let t = null; const sigs = [];
  for (const part of header.split(',')) {
    const [k, v] = part.split('=');
    if (k === 't') t = v; else if (k === 'v1' && v) sigs.push(v);
  }
  if (!t || !/^\d+$/.test(t) || !sigs.length || !(Math.abs(now / 1000 - Number(t)) <= toleranceSeconds)) return false;
  const key = await crypto.subtle.importKey('raw', enc.encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['verify']);
  for (const sig of sigs) {
    const bytes = hexBytes(sig);
    if (bytes && await crypto.subtle.verify('HMAC', key, bytes, enc.encode(`${t}.${body}`))) return true;
  }
  return false;
}

// ---- Stripe API ----
// Stripe takes form-encoded bodies with brackets for nesting: a[b][0][c]=d
export function encode(value, prefix = '', out = new URLSearchParams()) {
  for (const [k, v] of Object.entries(value)) {
    if (v === undefined || v === null) continue;
    const key = prefix ? `${prefix}[${k}]` : k;
    if (Array.isArray(v)) v.forEach((item, i) => (item && typeof item === 'object' ? encode(item, `${key}[${i}]`, out) : out.append(`${key}[${i}]`, String(item))));
    else if (typeof v === 'object') encode(v, key, out);
    else out.append(key, String(v));
  }
  return out;
}

async function stripe(c, send, method, path, params = {}, idempotencyKey) {
  const headers = { Authorization: `Bearer ${c.stripeKey}` };
  if (c.apiVersion) headers['Stripe-Version'] = c.apiVersion;
  if (idempotencyKey) headers['Idempotency-Key'] = idempotencyKey;
  const body = encode(params).toString();
  const get = method === 'GET';
  const res = await send(`https://api.stripe.com/v1${path}${get && body ? `?${body}` : ''}`, {
    method, headers: get ? headers : { ...headers, 'Content-Type': 'application/x-www-form-urlencoded' }, body: get ? undefined : body,
  });
  const data = await res.json().catch(() => null);
  return { ok: res.ok, status: res.status, data };
}

// ---- Supabase ----
async function rpc(c, send, fn, args, token) {
  const res = await send(`${c.url}/rest/v1/rpc/${fn}`, {
    method: 'POST',
    headers: { apikey: token ? c.anon : c.serviceKey, Authorization: `Bearer ${token || c.serviceKey}`, 'Content-Type': 'application/json' },
    body: JSON.stringify(args),
  });
  const data = await res.json().catch(() => null);
  if (!res.ok) throw Object.assign(new Error(data?.message || `${fn} failed (${res.status})`), { status: res.status });
  return data;
}

// ---- Which Stripe price is which plan? Found by product name and amount, so no price ids are configured. ----
// The Founding Rate product is only recognised if someone subscribes to it directly; checkout uses
// the $349 price with a coupon, which then rolls to $349 by itself after six months.
const CATALOG = [
  { plan: 'core', name: 'Shipment Exception Desk', cents: 34900 },
  { plan: 'founding', name: 'Shipment Exception Desk (Founding Rate)', cents: 24900 },
  { plan: 'growth', name: 'Multi-Workflow Exception Desk', cents: 89900 },
  { plan: 'scale', name: 'High-Volume Exception Desk', cents: 179900 },
];
const FOUNDING_COUPON = 'hitchyard-founding-6mo';
const CACHE_MS = 10 * 60 * 1000;
let cached = null;
export const resetCatalog = () => { cached = null; };

export async function catalog(c, send, now = Date.now()) {
  if (cached && cached.key === c.stripeKey && now - cached.at < CACHE_MS) return cached.value;
  const found = {};   // plan -> newest matching price
  let after;
  for (let page = 0; page < 5; page++) {
    const res = await stripe(c, send, 'GET', '/prices', { active: true, type: 'recurring', limit: 100, expand: ['data.product'], starting_after: after });
    if (!res.ok) throw new Error(`Could not read Stripe prices (${res.status})`);
    for (const price of res.data.data ?? []) {
      const hit = CATALOG.find((e) => price.product?.name === e.name && price.unit_amount === e.cents
        && price.recurring?.interval === 'month' && (price.recurring?.interval_count ?? 1) === 1 && price.currency === 'usd');
      if (hit && (!found[hit.plan] || price.created > found[hit.plan].created)) found[hit.plan] = price;
    }
    if (!res.data.has_more) break;
    after = res.data.data.at(-1).id;
  }
  const byPlan = Object.fromEntries(Object.entries(found).map(([plan, price]) => [plan, price.id]));
  const plans = Object.fromEntries(Object.entries(byPlan).map(([plan, id]) => [id, plan === 'founding' ? 'core' : plan]));
  cached = { key: c.stripeKey, at: now, value: { byPlan, plans } };
  return cached.value;
}

export function planOf(sub, cat) {
  for (const item of sub.items?.data ?? []) if (cat.plans[item.price?.id]) return cat.plans[item.price.id];
  return null;
}

// The coupon that makes the $349 price $249 for the first six months. Created once if it is missing.
async function foundingCoupon(c, send) {
  const got = await stripe(c, send, 'GET', `/coupons/${FOUNDING_COUPON}`);
  if (got.ok && got.data.valid) return FOUNDING_COUPON;
  if (got.ok) throw new Error('The founding coupon is no longer valid');
  if (got.status !== 404) throw new Error(`Could not read the founding coupon (${got.status})`);
  const made = await stripe(c, send, 'POST', '/coupons', {
    id: FOUNDING_COUPON, name: 'Founding Partner Rate', amount_off: 10000, currency: 'usd', duration: 'repeating', duration_in_months: 6,
  });
  if (!made.ok && made.data?.error?.code !== 'resource_already_exists') throw new Error(`Could not create the founding coupon (${made.status})`);
  return FOUNDING_COUPON;
}

// Newer Stripe API versions keep the period on the subscription item, older ones on the subscription.
export function periodOf(sub) {
  const item = sub.items?.data?.[0];
  return { start: iso(sub.current_period_start ?? item?.current_period_start), end: iso(sub.current_period_end ?? item?.current_period_end) };
}

async function syncSubscription(c, send, sub, sessionHint) {
  const customer = idOf(sub.customer);
  const hint = sessionHint || sub.metadata?.hy_session;
  const plan = planOf(sub, await catalog(c, send));
  const { start, end } = periodOf(sub);
  const team = await rpc(c, send, 'hy_billing_sync', {
    p_customer: customer, p_subscription: sub.id, p_session: UUID.test(hint ?? '') ? hint : null, p_plan: plan,
    p_status: STATUS[sub.status] ?? 'incomplete', p_start: start, p_end: end,
  });
  if (!team) return { status: 'ignored', note: `No Hitchyard team for customer ${customer}.` };
  if (!plan) return { status: 'done', note: 'Subscription price is not one of the four Shipment Exception Desk prices; plan left unchanged.' };
  return { status: 'done', note: `Synced ${plan} (${sub.status}).` };
}

// The renewal invoice stays a draft for about an hour. Add the authorized overage to it so the
// customer pays one invoice, once a month. Anything that cannot be added now waits for the next one.
async function addOverage(c, send, inv) {
  if (inv.status !== 'draft' || inv.billing_reason !== 'subscription_cycle') return { status: 'ignored', note: 'Not a renewal draft.' };
  const customer = idOf(inv.customer);
  const claim = await rpc(c, send, 'hy_billing_claim', { p_customer: customer, p_invoice: inv.id });
  if (!claim) return { status: 'ignored', note: `No Hitchyard team for customer ${customer}.` };
  if (!claim.lines.length) return { status: 'done', note: 'No additional reviews to bill.' };
  try {
    const listed = await stripe(c, send, 'GET', '/invoiceitems', { invoice: inv.id, limit: 100 });
    if (!listed.ok) throw new Error(`Could not read invoice items (${listed.status})`);
    const have = new Map((listed.data?.data ?? []).filter((i) => i.metadata?.hy_batch).map((i) => [i.metadata.hy_batch, i.id]));
    let total = 0;
    for (const line of claim.lines) {
      const batch = `${inv.id}:${line.unit_cents}`;
      let item = have.get(batch);
      if (!item) {
        const res = await stripe(c, send, 'POST', '/invoiceitems', {
          customer, invoice: inv.id, currency: inv.currency || 'usd', amount: line.unit_cents * line.quantity,
          description: `Additional exception reviews: ${line.quantity} × $${(line.unit_cents / 100).toFixed(2)}`,
          tax_code: c.taxCode,
          metadata: { hy_batch: batch, hy_session: claim.session, hy_quantity: line.quantity, hy_unit_cents: line.unit_cents },
        }, `hy-overage-${batch}`);
        if (!res.ok) throw new Error(`Stripe refused the invoice item (${res.status}): ${res.data?.error?.message ?? ''}`);
        item = res.data.id;
      }
      await rpc(c, send, 'hy_billing_mark_invoiced', { p_invoice: inv.id, p_unit_cents: line.unit_cents, p_item: item });
      total += line.unit_cents * line.quantity;
    }
    return { status: 'done', note: `Added $${(total / 100).toFixed(2)} of additional reviews to ${inv.id}.` };
  } catch (e) {
    await rpc(c, send, 'hy_billing_release', { p_invoice: inv.id }).catch(() => {});
    throw e;
  }
}

async function dispatch(c, send, event) {
  const o = event.data?.object ?? {};
  switch (event.type) {
    case 'checkout.session.completed': {
      if (o.mode !== 'subscription' || !o.subscription) return { status: 'ignored', note: 'Not a subscription checkout.' };
      const sub = await stripe(c, send, 'GET', `/subscriptions/${encodeURIComponent(idOf(o.subscription))}`);
      if (!sub.ok) throw new Error(`Could not read the subscription (${sub.status})`);
      return syncSubscription(c, send, sub.data, o.client_reference_id);
    }
    case 'customer.subscription.created':
    case 'customer.subscription.updated':
      return syncSubscription(c, send, o);
    case 'customer.subscription.deleted':
      return syncSubscription(c, send, { ...o, status: 'canceled' });
    case 'invoice.created':
      return addOverage(c, send, o);
    case 'invoice.paid':
    case 'invoice.payment_failed':
    case 'invoice.voided':
    case 'invoice.marked_uncollectible': {
      const outcome = { 'invoice.paid': 'paid', 'invoice.payment_failed': 'failed' }[event.type] ?? 'void';
      await rpc(c, send, 'hy_billing_invoice_status', { p_customer: idOf(o.customer), p_invoice: o.id, p_outcome: outcome });
      return { status: 'done', note: `Invoice ${o.id}: ${outcome}.` };
    }
    default:
      return { status: 'ignored', note: 'Event type not used.' };
  }
}

// POST /api/stripe-webhook
export async function webhook(request, env, send = fetch, now = Date.now()) {
  if (request.method !== 'POST') return new Response('Method not allowed', { status: 405 });
  const c = settings(env);
  if (!c.webhookSecret || !c.stripeKey || !c.serviceKey) return new Response('Not set up', { status: 503 });
  const body = await request.text();
  if (!await verifySignature(c.webhookSecret, request.headers.get('stripe-signature'), body, now)) {
    return new Response('Bad signature', { status: 400 });
  }
  let event;
  try { event = JSON.parse(body); } catch { return new Response('Bad request', { status: 400 }); }
  if (!event?.id || !event?.type) return new Response('Bad request', { status: 400 });

  if (!await rpc(c, send, 'hy_stripe_event_begin', { p_id: event.id, p_type: event.type })) return new Response('Already handled');
  try {
    const { status, note } = await dispatch(c, send, event);
    await rpc(c, send, 'hy_stripe_event_end', { p_id: event.id, p_status: status, p_note: note });
    return new Response(note);
  } catch (e) {
    await rpc(c, send, 'hy_stripe_event_end', { p_id: event.id, p_status: 'error', p_note: e.message }).catch(() => {});
    console.error(event.type, event.id, e.message);
    return new Response('Error', { status: 500 });   // Stripe retries
  }
}

// POST /api/billing  { action: 'checkout' | 'portal', session, plan? }  with the member's sign-in token
export async function billing(request, env, send = fetch) {
  if (request.method !== 'POST') return json({ message: 'Method not allowed' }, 405);
  const c = settings(env);
  if (!c.stripeKey) return json({ message: 'Billing is not set up yet.' }, 503);
  const token = (request.headers.get('authorization') || '').replace(/^Bearer /i, '');
  if (!token) return json({ message: 'Sign in first.' }, 401);
  let b; try { b = await request.json(); } catch { return json({ message: 'Send the request details.' }, 400); }
  if (!UUID.test(b?.session ?? '')) return json({ message: 'Unknown workspace.' }, 400);

  let target;
  try { target = await rpc(c, send, 'hy_billing_target', { p_session: b.session }, token); }
  catch { return json({ message: 'Not allowed.' }, 403); }

  if (b.action === 'portal') {
    if (!target.customer) return json({ message: 'There is no billing account yet. Choose a plan first.' }, 409);
    const res = await stripe(c, send, 'POST', '/billing_portal/sessions', { customer: target.customer, return_url: `${c.site}/pilot` });
    if (!res.ok) return json({ message: 'Could not open billing. Please try again.' }, 502);
    return json({ url: res.data.url });
  }

  if (b.action === 'checkout') {
    const plan = b.plan;
    if (!['core', 'growth', 'scale', 'founding'].includes(plan)) return json({ message: 'Choose a plan.' }, 400);
    if (target.paid) return json({ message: 'This team already has a plan. Use Manage billing to change it.' }, 409);
    const founding = plan === 'founding';
    if (founding && !target.founding) return json({ message: 'The Founding Partner Rate is for our first three design partners.' }, 403);
    let price, coupon;
    try {
      price = (await catalog(c, send)).byPlan[founding ? 'core' : plan];
      if (price && founding) coupon = await foundingCoupon(c, send);
    } catch (e) { console.error(e.message); return json({ message: 'Could not reach billing. Please try again.' }, 502); }
    if (!price) return json({ message: 'That plan is not available yet.' }, 503);
    const res = await stripe(c, send, 'POST', '/checkout/sessions', {
      mode: 'subscription',
      line_items: [{ price, quantity: 1 }],
      client_reference_id: b.session,
      ...(target.customer ? { customer: target.customer } : { customer_email: target.email }),
      subscription_data: { metadata: { hy_session: b.session, hy_plan: plan } },
      discounts: coupon ? [{ coupon }] : undefined,
      billing_address_collection: c.automaticTax ? 'required' : 'auto',
      automatic_tax: c.automaticTax ? { enabled: true } : undefined,
      customer_update: c.automaticTax && target.customer ? { address: 'auto', name: 'auto' } : undefined,
      success_url: `${c.site}/pilot?billing=success`,
      cancel_url: `${c.site}/pilot?billing=cancelled`,
    });
    if (!res.ok) return json({ message: 'Could not start checkout. Please try again.' }, 502);
    return json({ url: res.data.url });
  }
  return json({ message: 'Unknown action.' }, 400);
}
