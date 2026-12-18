import test from 'node:test';
import assert from 'node:assert/strict';
import { verifyStandard, readCall, handleFathom } from '../api/_fathom.mjs';

const secretBytes = new Uint8Array(24).map((_, i) => i + 7);
const secret = 'whsec_' + btoa(String.fromCharCode(...secretBytes));
async function sign(id, at, body) {
  const key = await crypto.subtle.importKey('raw', secretBytes, { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const sig = new Uint8Array(await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(`${id}.${at}.${body}`)));
  return 'v1,' + btoa(String.fromCharCode(...sig));
}
const now = Math.floor(Date.now() / 1000);
async function req(body, over = {}) {
  const id = 'msg_1', at = String(over.at ?? now);
  return new Request('https://x.test/api/receive-email?from=fathom', { method: 'POST', body,
    headers: { 'webhook-id': id, 'webhook-timestamp': at, 'webhook-signature': over.sig ?? await sign(id, at, body) } });
}
const payload = JSON.stringify({ recording_id: 99, meeting_title: 'Freight Ops Roundtable', recording_start_time: '2027-01-13T18:00:00Z',
  transcript: [{ speaker: { display_name: 'Matt' }, text: 'Welcome everyone to the roundtable today.', timestamp: '00:00:05' }, { speaker: { display_name: 'Ann' }, text: 'Detention disputes are my biggest issue.', timestamp: '00:00:20' }] });

test('accepts a good signature and rejects bad, missing and old ones', async () => {
  const r = await req(payload);
  assert.equal(await verifyStandard(secret, r.headers, payload), true);
  assert.equal(await verifyStandard(secret, (await req(payload, { sig: 'v1,AAAA' })).headers, payload), false);
  assert.equal(await verifyStandard(secret, (await req(payload, { at: now - 900 })).headers, payload), false);
  assert.equal(await verifyStandard('', r.headers, payload), false);
  assert.equal(await verifyStandard(secret, r.headers, payload + ' '), false);
});

test('reads the call into speaker lines', () => {
  const c = readCall(JSON.parse(payload));
  assert.equal(c.title, 'Freight Ops Roundtable');
  assert.equal(c.held, '2027-01-13');
  assert.equal(c.id, '99');
  assert.match(c.body, /^\[00:00:05\] Matt: Welcome everyone/);
  assert.match(c.body, /\nAnn: Detention|\n\[00:00:20\] Ann: Detention/);
  assert.equal(readCall({ transcript: 'plain text here' }).body, 'plain text here');
});

test('saves a verified call and refuses an unsigned one', async () => {
  const calls = [];
  const send = async (url, o) => { calls.push([url, JSON.parse(o.body), o.headers.Authorization]); return Response.json('saved'); };
  const env = { FATHOM_WEBHOOK_SECRET: secret, SUPABASE_URL: 'https://db.test', SUPABASE_SERVICE_ROLE_KEY: 'svc' };
  const bad = await handleFathom(await req(payload, { sig: 'v1,AAAA' }), env, send);
  assert.equal(bad.status, 401); assert.equal(calls.length, 0);
  const ok = await handleFathom(await req(payload), env, send);
  assert.equal(ok.status, 200);
  assert.equal(calls[0][0], 'https://db.test/rest/v1/rpc/hy_transcript_ingest');
  assert.equal(calls[0][1].p_external, '99'); assert.equal(calls[0][1].p_held_on, '2027-01-13');
  assert.equal(calls[0][2], 'Bearer svc');
  const none = await handleFathom(await req(payload), { ...env, FATHOM_WEBHOOK_SECRET: undefined }, send);
  assert.equal(none.status, 401);
});
