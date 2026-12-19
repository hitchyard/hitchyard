// Outreach that runs from the scheduler: one-to-one pitch emails to researched opportunities, and a once-only ping to
// search engines (IndexNow) for each new article. Rules live in supabase/migrations/20270107_hitchyard_outreach.sql:
// pitches are off until the owner switches them on, weekdays only, 3 a day at most, one follow-up, and never to anyone marked declined.
import { rpc, mail } from './_roundtable.mjs';

export const INDEXNOW_KEY = 'f6d7dc507b8b85dce2b4ed5d39f31c23';

const footer = (address) => {
  const lines = String(address || '').split(/\r?\n/).map((x) => x.trim()).filter(Boolean).join('\n');
  return `\nThe Broker Ops Desk\n${lines}\n\nIf this is not for you, reply "no" and we will not write again.\n`;
};

// Each item is one person at one organization, sent on its own as plain text.
export async function sendPitches(c, send = fetch) {
  const out = { status: 'ok', sent: 0, followups: 0 };
  if (!c.serviceKey) return { status: 'not set up' };
  const d = await rpc(c, send, 'hy_pitch_due', {}, true);
  if (d.status !== 'ok') return { ...out, status: d.status };
  for (const it of d.items || []) {
    if (!it.text) continue;
    const ok = await mail(c, send, [{ to: [it.email], plain: true, subject: it.text.subject,
      headers: { 'List-Unsubscribe': `<mailto:opsdesk@hitchyard.com?subject=No%20thanks>` },
      text: `${it.text.body}\n${footer(d.address)}` }]);
    if (!ok) continue;
    await rpc(c, send, 'hy_pitch_mark', { p_id: it.id, p_kind: it.kind }, true);
    if (it.kind === 'followup') out.followups += 1; else out.sent += 1;
  }
  return out;
}

// New articles are announced once. Search engines that support IndexNow (Bing, Yandex and others) pick them up quickly.
export async function pingSearch(c, send = fetch) {
  if (!c.serviceKey) return { status: 'not set up' };
  const due = await rpc(c, send, 'hy_index_due', {}, true);
  if (!due?.length) return { status: 'ok', pinged: 0 };
  const host = new URL(c.site).host;
  const urls = [`${c.site}/blog`, ...due.map((a) => `${c.site}/blog/${a.slug}`)];
  const res = await send('https://api.indexnow.org/indexnow', { method: 'POST', headers: { 'Content-Type': 'application/json; charset=utf-8' },
    body: JSON.stringify({ host, key: INDEXNOW_KEY, keyLocation: `${c.site}/${INDEXNOW_KEY}.txt`, urlList: urls }) });
  if (res.status !== 200 && res.status !== 202) { console.error(`IndexNow refused the ping (${res.status})`); return { status: 'refused', pinged: 0 }; }
  await rpc(c, send, 'hy_index_mark', { p_ids: due.map((a) => a.id) }, true);
  return { status: 'ok', pinged: due.length };
}
