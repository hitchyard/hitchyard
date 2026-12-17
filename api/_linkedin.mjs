// LinkedIn company-page publishing for the Growth page.
//
// The owner approves and schedules posts (supabase/migrations/20261224_hitchyard_growth.sql). This file
// connects the Hitchyard LinkedIn page (OAuth, w_organization_social), publishes due posts through the
// official Posts API, retries temporary failures, and emails the owner when a post fails for good or the
// connection is about to expire. It only works once LinkedIn has approved the app for the Community
// Management API; until then connecting or publishing returns LinkedIn's own error and the owner can
// copy and paste posts instead.
import { createCipheriv, createDecipheriv, createHash, createHmac, randomBytes, timingSafeEqual } from 'node:crypto';

const json = (body, status = 200) => Response.json(body, { status });
const WARN_DAYS = 7;

export const settings = (env) => ({
  url: env.SUPABASE_URL || 'https://sdhwpzwbwtpkrfrcqxlw.supabase.co',
  anon: env.SUPABASE_ANON_KEY || 'sb_publishable__KZfPSQoMoen5PtPF1pRxQ_hg2LbzFF',
  serviceKey: env.SUPABASE_SERVICE_ROLE_KEY,
  clientId: env.LINKEDIN_CLIENT_ID,
  clientSecret: env.LINKEDIN_CLIENT_SECRET,
  version: env.LINKEDIN_VERSION || '202611',
  site: (env.SITE_URL || 'https://hitchyard.com').replace(/\/$/, ''),
  mailKey: env.RESEND_API_KEY,
  mailFrom: env.MAIL_FROM || 'The Broker Ops Desk <opsdesk@hitchyard.com>',
  admin: env.ADMIN_EMAIL || 'hitchyard@gmail.com',
});
const ready = (c) => Boolean(c.serviceKey && c.clientId && c.clientSecret);
const redirectUri = (c) => `${c.site}/api/linkedin-callback`;

// ---- Secrets at rest: AES-256-GCM, key derived from the LinkedIn client secret ----
const keyOf = (c) => createHash('sha256').update(`hy-linkedin|${c.clientSecret}`).digest();
export function seal(c, text) {
  const iv = randomBytes(12), cipher = createCipheriv('aes-256-gcm', keyOf(c), iv);
  const body = Buffer.concat([cipher.update(text, 'utf8'), cipher.final()]);
  return [iv, cipher.getAuthTag(), body].map((b) => b.toString('base64')).join('.');
}
export function open(c, sealed) {
  const [iv, tag, body] = String(sealed).split('.').map((s) => Buffer.from(s, 'base64'));
  const d = createDecipheriv('aes-256-gcm', keyOf(c), iv);
  d.setAuthTag(tag);
  return Buffer.concat([d.update(body), d.final()]).toString('utf8');
}

// ---- Signed state for the OAuth round trip (proves the callback belongs to a request we started) ----
const sign = (c, text) => createHmac('sha256', keyOf(c)).update(text).digest('base64url');
export function makeState(c, data, now = Date.now()) {
  const body = Buffer.from(JSON.stringify({ ...data, exp: now + 15 * 60 * 1000, n: randomBytes(6).toString('hex') })).toString('base64url');
  return `${body}.${sign(c, body)}`;
}
export function readState(c, state, now = Date.now()) {
  const [body, sig] = String(state || '').split('.');
  if (!body || !sig) return null;
  const want = Buffer.from(sign(c, body)), got = Buffer.from(sig);
  if (want.length !== got.length || !timingSafeEqual(want, got)) return null;
  try {
    const data = JSON.parse(Buffer.from(body, 'base64url').toString());
    return data.exp > now ? data : null;
  } catch { return null; }
}

// ---- LinkedIn "little text": reserved characters need a backslash, except in #hashtags ----
export function littleText(text) {
  return String(text).split(/(#[A-Za-z0-9][A-Za-z0-9_]*)/).map((part, i) =>
    i % 2 === 1 ? part : part.replace(/[\\|{}@[\]()<>#*_~]/g, (ch) => `\\${ch}`)).join('');
}

// ---- Supabase ----
export async function rpc(c, send, fn, args = {}, token) {
  const res = await send(`${c.url}/rest/v1/rpc/${fn}`, {
    method: 'POST',
    headers: { apikey: token ? c.anon : c.serviceKey, Authorization: `Bearer ${token || c.serviceKey}`, 'Content-Type': 'application/json' },
    body: JSON.stringify(args),
  });
  const data = await res.json().catch(() => null);
  if (!res.ok) throw Object.assign(new Error(data?.message || `${fn} failed (${res.status})`), { status: res.status });
  return data;
}
const bearer = (request) => (request.headers.get('authorization') || '').replace(/^Bearer\s+/i, '');

// The signed-in caller must be the Hitchyard owner. Returns their name or null.
async function ownerName(c, send, request) {
  const token = bearer(request);
  if (!token) return null;
  try { return (await rpc(c, send, 'hy_owner_check', {}, token)) || null; } catch { return null; }
}

// ---- Email to the owner ----
export async function notify(c, send, subject, text) {
  if (!c.mailKey) return false;
  try {
    const res = await send('https://api.resend.com/emails', {
      method: 'POST',
      headers: { Authorization: `Bearer ${c.mailKey}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ from: c.mailFrom, to: [c.admin], subject, text }),
    });
    return res.ok;
  } catch { return false; }
}

// ---- LinkedIn ----
// Temporary problems are retried; anything that needs a person (permissions, rejected content) is not.
export const retryable = (status) => status === 0 || status === 408 || status === 429 || status >= 500;

export async function publishPost(c, send, conn, post) {
  let token;
  try { token = open(c, conn.token_enc); } catch { return { ok: false, retry: false, error: 'The saved LinkedIn connection could not be read. Connect LinkedIn again.' }; }
  let res;
  try {
    res = await send('https://api.linkedin.com/rest/posts', {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${token}`, 'Content-Type': 'application/json',
        'X-Restli-Protocol-Version': '2.0.0', 'LinkedIn-Version': c.version,
      },
      body: JSON.stringify({
        author: `urn:li:organization:${conn.org_id}`,
        commentary: littleText(post.body),
        visibility: 'PUBLIC',
        distribution: { feedDistribution: 'MAIN_FEED', targetEntities: [], thirdPartyDistributionChannels: [] },
        lifecycleState: 'PUBLISHED',
        isReshareDisabledByAuthor: false,
      }),
    });
  } catch (e) {
    return { ok: false, retry: true, error: `Could not reach LinkedIn (${e.message}).` };
  }
  if (res.status === 201) {
    const urn = res.headers.get('x-restli-id') || '';
    return { ok: true, urn, url: urn ? `https://www.linkedin.com/feed/update/${urn}/` : null };
  }
  const body = await res.json().catch(() => null);
  const why = body?.message || body?.error_description || '';
  let error = `LinkedIn refused the post (${res.status}). ${why}`.trim();
  if (res.status === 401) error = 'LinkedIn says the connection has expired or was revoked. Connect LinkedIn again. ' + why;
  if (res.status === 403) error = 'LinkedIn says this app or account may not post to the page yet. Check that the Community Management API is approved and the connecting person is a page admin. ' + why;
  return { ok: false, retry: retryable(res.status), error: error.trim() };
}

// Publishes whatever is due. Called by the scheduler; safe to call as often as you like.
export async function run(c, send, now = Date.now()) {
  if (!ready(c)) return { status: 'not set up' };
  const conn = await rpc(c, send, 'hy_linkedin_get');
  if (!conn || !conn.token_enc) return { status: 'not connected', published: 0 };
  const expires = Date.parse(conn.expires_at);
  const left = (expires - now) / 86400000;
  if (left <= WARN_DAYS && !conn.warned_at) {
    const sent = await notify(c, send, left <= 0 ? 'LinkedIn connection expired' : 'LinkedIn connection expires soon',
      `The Hitchyard LinkedIn connection ${left <= 0 ? 'has expired' : `expires in ${Math.ceil(left)} days`}. ` +
      `Open ${c.site}/growth and click Reconnect LinkedIn so scheduled posts keep publishing.`);
    if (sent) await rpc(c, send, 'hy_linkedin_warned');
  }
  if (left <= 0) return { status: 'expired', published: 0 };
  await rpc(c, send, 'hy_reschedule_stale').catch(() => null);
  const due = await rpc(c, send, 'hy_post_claim_due', { p_limit: 5 });
  const out = { status: 'ok', published: 0, retry: 0, failed: 0 };
  for (const post of due || []) {
    const r = await finish(c, send, conn, post);
    if (r === 'published') out.published++; else if (r === 'retry') out.retry++; else out.failed++;
  }
  return out;
}

// Publishes one claimed post, records the result and emails the owner if it failed for good.
async function finish(c, send, conn, post) {
  let r;
  try { r = await publishPost(c, send, conn, post); }
  catch (e) { r = { ok: false, retry: true, error: `Unexpected error: ${e.message}` }; }
  const state = await rpc(c, send, 'hy_post_result', {
    p_id: post.id, p_ok: r.ok, p_urn: r.urn || null, p_url: r.url || null, p_error: r.error || null, p_retry: Boolean(r.retry),
  });
  if (state === 'failed') {
    await notify(c, send, 'A LinkedIn post did not publish',
      `This post could not be published:\n\n${String(post.body).slice(0, 200)}\n\nReason: ${r.error}\n\n` +
      `Open ${c.site}/growth to retry it, or copy it into LinkedIn yourself.`);
  }
  return state;
}

// ---- HTTP: GET = the scheduler; POST = owner actions from the Growth page ----
export async function handle(request, env, send = fetch, now = Date.now()) {
  const c = settings(env);
  if (request.method === 'GET') return json(await run(c, send, now));
  if (request.method !== 'POST') return json({ message: 'Method not allowed' }, 405);
  if (!ready(c)) return json({ message: 'LinkedIn is not set up yet. Add LINKEDIN_CLIENT_ID and LINKEDIN_CLIENT_SECRET in Vercel.' }, 503);
  const who = await ownerName(c, send, request);
  if (!who) return json({ message: 'Only the Hitchyard owner can do this.' }, 403);
  const body = await request.json().catch(() => ({}));

  if (body.action === 'connect') {
    const org = String(body.org_id || '').trim();
    if (!/^[0-9]{1,20}$/.test(org)) return json({ message: 'Enter the numeric ID of the Hitchyard LinkedIn page (the number in its admin address).' }, 400);
    const state = makeState(c, { org, by: who }, now);
    const url = 'https://www.linkedin.com/oauth/v2/authorization?' + new URLSearchParams({
      response_type: 'code', client_id: c.clientId, redirect_uri: redirectUri(c), state, scope: 'w_organization_social',
    });
    return json({ url });
  }
  if (body.action === 'disconnect') {
    await rpc(c, send, 'hy_linkedin_clear');
    return json({ ok: true });
  }
  if (body.action === 'publish_now') {
    const conn = await rpc(c, send, 'hy_linkedin_get');
    if (!conn?.token_enc) return json({ message: 'LinkedIn is not connected yet. Copy the post into LinkedIn, then mark it published.' }, 409);
    if (Date.parse(conn.expires_at) <= now) return json({ message: 'The LinkedIn connection has expired. Reconnect LinkedIn.' }, 409);
    const claimed = await rpc(c, send, 'hy_post_claim_one', { p_id: Number(body.id) });
    if (!claimed?.length) return json({ message: 'Only an approved post can be published.' }, 409);
    const state = await finish(c, send, conn, claimed[0]);
    return json({ state });
  }
  return json({ message: 'Unknown action' }, 400);
}

// ---- HTTP: LinkedIn sends the owner back here after they approve access ----
export async function callback(request, env, send = fetch, now = Date.now()) {
  const c = settings(env);
  const back = (q) => Response.redirect(`${c.site}/growth?linkedin=${q}`, 302);
  if (!ready(c)) return back('unavailable');
  const u = new URL(request.url);
  if (u.searchParams.get('error')) return back('declined');
  const state = readState(c, u.searchParams.get('state'), now);
  if (!state) return new Response('This link has expired. Go back to the Growth page and try again.', { status: 401 });
  const code = u.searchParams.get('code');
  if (!code) return back('failed');
  const res = await send('https://www.linkedin.com/oauth/v2/accessToken', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'authorization_code', code, client_id: c.clientId, client_secret: c.clientSecret, redirect_uri: redirectUri(c),
    }).toString(),
  });
  const data = await res.json().catch(() => null);
  if (!res.ok || !data?.access_token) return back('failed');
  await rpc(c, send, 'hy_linkedin_set', {
    p_org: state.org,
    p_token: seal(c, data.access_token),
    p_refresh: data.refresh_token ? seal(c, data.refresh_token) : null,
    p_expires: new Date(now + (Number(data.expires_in) || 5184000) * 1000).toISOString(),
    p_by: state.by,
  });
  return back('connected');
}
