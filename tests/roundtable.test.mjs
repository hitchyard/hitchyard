import test from 'node:test';
import assert from 'node:assert/strict';
import { register, sendDue } from '../api/_roundtable.mjs';

const env = { SUPABASE_SERVICE_ROLE_KEY: 'svc', RESEND_API_KEY: 'rk', ADMIN_EMAIL: 'owner@b.test' };
const reg = { ok: true, new_application: true, registered: true, already: false, token: 'tok', name: 'Ann Ray',
  roundtable: { title: 'Freight Ops Roundtable', starts_at: '2027-01-14T18:00:00Z', link: 'https://meet.test/x' } };
function fake(map) { const calls = [];
  const send = async (u, o) => { calls.push([u, o && o.body ? JSON.parse(o.body) : null]);
    for (const [k, v] of Object.entries(map)) if (u.includes(k)) return typeof v === 'function' ? v() : Response.json(v);
    return Response.json({}); }; return { send, calls }; }
const req = (b) => new Request('https://x.test/api/roundtable', { method: 'POST', body: JSON.stringify(b) });
const form = { name: 'Ann Ray', email: 'Ann@X.test', company: 'X', role: 'Owner', challenge: 'Carrier fall-offs', website: '' };

test('registering sends a confirmation to the person and a notice to the owner, then marks it sent', async () => {
  const { send, calls } = fake({ hy_register_roundtable: reg, hy_registration_id: 7 });
  const res = await register(req(form), env, send);
  assert.equal(res.status, 200); assert.equal((await res.json()).registered, true);
  const mail = calls.find((c) => c[0].includes('emails/batch'))[1];
  assert.deepEqual(mail[0].to, ['ann@x.test']); assert.match(mail[0].subject, /registered/); assert.match(mail[0].text, /meet\.test/);
  assert.deepEqual(mail[1].to, ['owner@b.test']);
  assert.ok(calls.find((c) => c[0].includes('hy_registration_mark')));
});
test('with confirmations switched off the person gets no email but the owner is still told', async () => {
  const { send, calls } = fake({ hy_register_roundtable: { ...reg, confirm: false } });
  await register(req(form), env, send);
  const mail = calls.find((c) => c[0].includes('emails/batch'))[1];
  assert.equal(mail.length, 1); assert.deepEqual(mail[0].to, ['owner@b.test']);
});
test('registering again sends no new email', async () => {
  const { send, calls } = fake({ hy_register_roundtable: { ...reg, new_application: false, already: true } });
  await register(req(form), env, send);
  assert.ok(!calls.find((c) => c[0].includes('emails/batch')));
});
test('with no roundtable scheduled the person gets an application email, not a seat', async () => {
  const { send, calls } = fake({ hy_register_roundtable: { ok: true, new_application: true, registered: false } });
  const out = await (await register(req(form), env, send)).json();
  assert.equal(out.registered, false);
  assert.match(calls.find((c) => c[0].includes('emails/batch'))[1][0].subject, /applied/);
});
test('a database error comes back as a readable 400', async () => {
  const { send } = fake({ hy_register_roundtable: () => Response.json({ message: 'Enter a valid work email' }, { status: 400 }) });
  const res = await register(req(form), env, send);
  assert.equal(res.status, 400); assert.equal((await res.json()).message, 'Enter a valid work email');
});
test('reminders and follow-ups are sent once and marked', async () => {
  const due = { reminders: [{ id: 1, name: 'Ann', email: 'a@x.test', title: 'RT', starts_at: '2027-01-14T18:00:00Z', link: '' }],
    followups: [{ id: 2, name: 'Bo', email: 'b@x.test', title: 'RT', status: 'attended', token: 't1' }, { id: 3, name: 'Cy', email: 'c@x.test', title: 'RT', status: 'no_show', token: 't2' }] };
  const { send, calls } = fake({ hy_roundtable_mail_due: due });
  const c = { url: 'https://db.test', serviceKey: 'svc', mailKey: 'rk', mailFrom: 'a@b.test', admin: 'o@b.test', site: 'https://hitchyard.com' };
  assert.deepEqual(await sendDue(c, send), { status: 'ok', reminders: 1, followups: 2 });
  const mails = calls.filter((x) => x[0].includes('emails/batch')).map((x) => x[1]);
  assert.match(mails[1][0].text, /feedback\?t=t1/); assert.match(mails[1][1].subject, /missed you/);
  assert.equal(calls.filter((x) => x[0].includes('hy_registration_mark')).length, 2);
});
test('nothing is marked as sent when email fails', async () => {
  const { send, calls } = fake({ hy_roundtable_mail_due: { reminders: [{ id: 1, name: 'A', email: 'a@x.test', title: 'RT', starts_at: '2027-01-14T18:00:00Z', link: '' }], followups: [] }, 'emails/batch': () => new Response('no', { status: 500 }) });
  const out = await sendDue({ url: 'https://db.test', serviceKey: 's', mailKey: 'k', mailFrom: 'a@b.test', admin: 'o', site: 'https://hitchyard.com' }, send);
  assert.equal(out.reminders, 0); assert.ok(!calls.find((x) => x[0].includes('hy_registration_mark')));
});
