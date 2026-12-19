import test from 'node:test';
import assert from 'node:assert/strict';
import { verifySignature, readCall, handleCircleback } from '../api/_circleback.mjs';

const secret = 'test-signing-secret';
const hex = async (body) => {
  const key = await crypto.subtle.importKey('raw', new TextEncoder().encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return [...new Uint8Array(await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(body)))].map((b) => b.toString(16).padStart(2, '0')).join('');
};
const payload = JSON.stringify({ id: 'abc123', name: 'Freight Ops Roundtable', createdAt: '2027-01-13T18:02:11.000Z', duration: 2700,
  transcript: [{ speaker: 'Matt', text: 'Welcome everyone to the roundtable today.', timestamp: 5 }, { speaker: 'Ann', text: 'Detention disputes are my biggest issue.', timestamp: 3725 }] });
const req = async (body, sig) => new Request('https://x.test/api/receive-email?from=circleback', { method: 'POST', body, headers: { 'x-signature': sig ?? await hex(body) } });

test('checks the signature', async () => {
  assert.equal(await verifySignature(secret, await hex(payload), payload), true);
  assert.equal(await verifySignature(secret, 'sha256=' + await hex(payload), payload), true);
  assert.equal(await verifySignature(secret, await hex(payload), payload + ' '), false);
  assert.equal(await verifySignature(secret, 'abc', payload), false);
  assert.equal(await verifySignature('', await hex(payload), payload), false);
  assert.equal(await verifySignature(secret, null, payload), false);
});

test('reads the call into speaker lines', () => {
  const c = readCall(JSON.parse(payload));
  assert.equal(c.title, 'Freight Ops Roundtable'); assert.equal(c.held, '2027-01-13'); assert.equal(c.id, 'cb-abc123');
  assert.equal(c.body, '[0:05] Matt: Welcome everyone to the roundtable today.\n[1:02:05] Ann: Detention disputes are my biggest issue.');
});

test('saves a verified call and refuses an unsigned one', async () => {
  const calls = [];
  const send = async (url, o) => { calls.push([url, JSON.parse(o.body)]); return Response.json('saved'); };
  const env = { CIRCLEBACK_SIGNING_SECRET: secret, SUPABASE_URL: 'https://db.test', SUPABASE_SERVICE_ROLE_KEY: 'svc' };
  assert.equal((await handleCircleback(await req(payload, 'bad'), env, send)).status, 401); assert.equal(calls.length, 0);
  assert.equal((await handleCircleback(await req(payload), env, send)).status, 200);
  assert.equal(calls[0][1].p_external, 'cb-abc123'); assert.equal(calls[0][1].p_held_on, '2027-01-13');
  assert.equal((await handleCircleback(await req(payload), { ...env, CIRCLEBACK_SIGNING_SECRET: '' }, send)).status, 401);
});
