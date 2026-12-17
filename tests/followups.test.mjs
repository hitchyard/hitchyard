import test from 'node:test';
import assert from 'node:assert/strict';
import { digest } from '../api/followups.mjs';

const c = { url: 'https://db.test', serviceKey: 'svc', mailKey: 'mk', mailFrom: 'a@b.test', admin: 'owner@b.test', site: 'https://hitchyard.com' };
const fake = (items) => { const calls = []; const send = async (u, o) => { calls.push([u, o]);
  if (u.includes('hy_followups_due')) return Response.json(items);
  return Response.json({ id: 'e1' }); }; return { send, calls }; };

test('emails the owner one list when follow-ups are due', async () => {
  const { send, calls } = fake([{ who: 'Dana', company: 'Lee', kind: 'prospect', due: '2026-12-10', note: 'Send details' }]);
  const r = await digest(c, send);
  assert.deepEqual(r, { status: 'ok', due: 1, emailed: true });
  const mail = JSON.parse(calls.at(-1)[1].body);
  assert.deepEqual(mail.to, ['owner@b.test']); assert.match(mail.subject, /1 follow-up due/); assert.match(mail.text, /Dana, Lee/);
});
test('sends nothing when nothing is due', async () => {
  const { send, calls } = fake([]);
  assert.deepEqual(await digest(c, send), { status: 'ok', due: 0, emailed: false });
  assert.equal(calls.length, 1);
});
test('does nothing when the service key is missing', async () => {
  assert.deepEqual(await digest({ ...c, serviceKey: '' }, async () => { throw new Error('no'); }), { status: 'not set up' });
});
