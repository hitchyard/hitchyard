import test from 'node:test';
import assert from 'node:assert/strict';
import { sendPitches, pingSearch, INDEXNOW_KEY } from '../api/_outreach.mjs';
import { register, sendDue, refCode } from '../api/_roundtable.mjs';
import { feed, calendar } from '../api/_blog.mjs';
import { readFileSync } from 'node:fs';

const c = { url: 'https://db.test', serviceKey: 'svc', mailKey: 'rk', mailFrom: 'The Broker Ops Desk <o@b.test>', admin: 'owner@b.test', site: 'https://hitchyard.com' };
function fake(map) { const calls = [];
  const send = async (u, o) => { calls.push([u, o && o.body ? JSON.parse(o.body) : null]);
    for (const [k, v] of Object.entries(map)) if (u.includes(k)) return typeof v === 'function' ? v() : Response.json(v);
    return Response.json({}); }; return { send, calls }; }
const item = (id, kind = 'first') => ({ id, kind, email: `p${id}@show.test`, name: `Show ${id}`, text: { subject: `Guest idea for Show ${id}`, body: 'Hello,\n\nWe run The Broker Ops Desk.\n\nThank you,' } });

test('pitches go out one at a time as plain text with the address and an opt-out, and are marked sent', async () => {
  const { send, calls } = fake({ hy_pitch_due: { status: 'ok', address: 'Hitchyard LLC\n511 W 400 N, Apt 105, Salt Lake City, UT 84116', items: [item(1), item(2, 'followup')] } });
  assert.deepEqual(await sendPitches(c, send), { status: 'ok', sent: 1, followups: 1 });
  const mails = calls.filter((x) => x[0].includes('emails/batch')).map((x) => x[1]);
  assert.equal(mails.length, 2); assert.equal(mails[0].length, 1);
  assert.deepEqual(mails[0][0].to, ['p1@show.test']); assert.equal(mails[0][0].html, undefined); assert.equal(mails[0][0].plain, undefined);
  assert.match(mails[0][0].text, /\nThe Broker Ops Desk\nHitchyard LLC\n511 W 400 N, Apt 105, Salt Lake City, UT 84116\n\nIf this is not for you, reply "no"/);
  assert.equal(mails[0][0].reply_to, 'owner@b.test');
  assert.deepEqual(calls.filter((x) => x[0].includes('hy_pitch_mark')).map((x) => x[1]), [{ p_id: 1, p_kind: 'first' }, { p_id: 2, p_kind: 'followup' }]);
});
test('nothing is sent while the switch is off or the database says wait', async () => {
  for (const status of ['off', 'needs address', 'quiet hours', 'daily limit']) {
    const { send, calls } = fake({ hy_pitch_due: { status, items: [] } });
    assert.equal((await sendPitches(c, send)).status, status); assert.ok(!calls.find((x) => x[0].includes('emails/batch')));
  }
});
test('a refused email is not marked as sent', async () => {
  const { send, calls } = fake({ hy_pitch_due: { status: 'ok', address: 'A', items: [item(1)] }, 'emails/batch': () => new Response('no', { status: 403 }) });
  assert.equal((await sendPitches(c, send)).sent, 0); assert.ok(!calls.find((x) => x[0].includes('hy_pitch_mark')));
});
test('new articles are announced once to search engines and marked', async () => {
  const { send, calls } = fake({ hy_index_due: [{ id: 5, slug: 'missing-pods' }], 'indexnow': () => new Response('', { status: 202 }) });
  assert.deepEqual(await pingSearch(c, send), { status: 'ok', pinged: 1 });
  const ping = calls.find((x) => x[0].includes('indexnow'))[1];
  assert.equal(ping.host, 'hitchyard.com'); assert.equal(ping.key, INDEXNOW_KEY); assert.equal(ping.keyLocation, `https://hitchyard.com/${INDEXNOW_KEY}.txt`);
  assert.deepEqual(ping.urlList, ['https://hitchyard.com/blog', 'https://hitchyard.com/blog/missing-pods']);
  assert.deepEqual(calls.find((x) => x[0].includes('hy_index_mark'))[1], { p_ids: [5] });
  assert.equal(readFileSync(new URL(`../${INDEXNOW_KEY}.txt`, import.meta.url), 'utf8').trim(), INDEXNOW_KEY);
});
test('articles stay unmarked when the ping is refused, and nothing is sent when there are none', async () => {
  let r = fake({ hy_index_due: [{ id: 5, slug: 'a' }], 'indexnow': () => new Response('', { status: 429 }) });
  assert.equal((await pingSearch(c, r.send)).pinged, 0); assert.ok(!r.calls.find((x) => x[0].includes('hy_index_mark')));
  r = fake({ hy_index_due: [] });
  assert.equal((await pingSearch(c, r.send)).pinged, 0); assert.ok(!r.calls.find((x) => x[0].includes('indexnow')));
});

const reg = { ok: true, new_application: true, registered: true, already: false, token: '1a2b3c4d-0000-4000-8000-000000000000', name: 'Ann Ray',
  roundtable: { title: 'Freight Ops Roundtable', starts_at: '2027-01-14T18:00:00Z', link: 'https://meet.test/x' } };
test('the registration answer and the emails carry the personal referral link', async () => {
  assert.equal(refCode(reg.token), 'r-1a2b3c4d');
  const { send, calls } = fake({ hy_register_roundtable: reg, hy_registration_id: 7 });
  const res = await register(new Request('https://x.test', { method: 'POST', body: JSON.stringify({ name: 'Ann Ray', email: 'a@x.test', company: 'X', role: 'Owner', challenge: 'Other' }) }), { SUPABASE_SERVICE_ROLE_KEY: 's', RESEND_API_KEY: 'k' }, send);
  assert.equal((await res.json()).ref, 'r-1a2b3c4d');
  assert.match(calls.find((x) => x[0].includes('emails/batch'))[1][0].text, /hitchyard\.com\/roundtable\?ref=r-1a2b3c4d/);
  const due = { reminders: [{ id: 1, name: 'Ann', email: 'a@x.test', title: 'RT', starts_at: '2027-01-14T18:00:00Z', link: '', token: reg.token }], followups: [{ id: 2, name: 'Bo', email: 'b@x.test', title: 'RT', status: 'attended', token: '99999999-0000-4000-8000-000000000000' }] };
  const r2 = fake({ hy_roundtable_mail_due: due });
  await sendDue(c, r2.send);
  const mails = r2.calls.filter((x) => x[0].includes('emails/batch')).map((x) => x[1]);
  assert.match(mails[0][0].text, /ref=r-1a2b3c4d/); assert.match(mails[1][0].text, /ref=r-99999999/);
});
test('the RSS feed and the calendar file are well formed', () => {
  const x = feed([{ slug: 'a-b', title: 'Fix PODs & fall-offs', summary: 'Short', published_at: '2026-12-18T10:00:00Z' }]);
  assert.match(x, /<rss version="2.0"/); assert.match(x, /Fix PODs &amp; fall-offs/); assert.match(x, /<link>https:\/\/hitchyard\.com\/blog\/a-b<\/link>/);
  const ics = calendar({ title: 'Freight Ops Roundtable', starts_at: '2027-01-13T18:00:00Z' });
  assert.match(ics, /^BEGIN:VCALENDAR\r\n/); assert.match(ics, /DTSTART:20270113T180000Z\r\n/); assert.match(ics, /DTEND:20270113T184500Z\r\n/); assert.ok(!/meet\.google/.test(ics));
  assert.ok(!calendar(null).includes('VEVENT'));
});
