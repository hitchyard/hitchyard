// Daily email to the owner listing prospects and interviews whose follow-up date has arrived.
// Called by the Vercel cron. It only reads a list and sends one email, so calling it more often is harmless.
import { settings, rpc, notify } from './_linkedin.mjs';

export async function digest(c, send = fetch) {
  if (!c.serviceKey) return { status: 'not set up' };
  const items = await rpc(c, send, 'hy_followups_due');
  if (!items?.length) return { status: 'ok', due: 0, emailed: false };
  const lines = items.map((i) => `- ${i.who}${i.company ? `, ${i.company}` : ''} (${i.kind}, due ${i.due})${i.note ? `: ${String(i.note).slice(0, 120)}` : ''}`);
  const emailed = await notify(c, send, `${items.length} follow-up${items.length === 1 ? '' : 's'} due today`,
    `These are due:\n\n${lines.join('\n')}\n\nOpen ${c.site}/growth to update them.`);
  return { status: 'ok', due: items.length, emailed };
}

export const GET = async () => {
  try { return Response.json(await digest(settings({ ...process.env }))); }
  catch (e) { console.error(e.message); return Response.json({ message: 'Something went wrong.' }, { status: 500 }); }
};
