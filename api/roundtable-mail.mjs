// Scheduler: sends roundtable reminders and follow-ups, new-article emails and newsletters, pitch emails, and search pings that are due.
// Safe to call as often as you like. One part failing never stops the others.
import { settings, sendDue } from './_roundtable.mjs';
import { sendMailings } from './_digest.mjs';
import { sendPitches, pingSearch } from './_outreach.mjs';
const attempt = async (name, run) => { try { return await run(); } catch (e) { console.error(`${name}: ${e.message}`); return { status: 'error' }; } };
export const GET = async () => {
  try {
    const c = settings({ ...process.env });
    const due = await attempt('reminders', () => sendDue(c));
    return Response.json({ ...due, mailings: await attempt('mailings', () => sendMailings(c)), pitches: await attempt('pitches', () => sendPitches(c)), search: await attempt('search', () => pingSearch(c)) });
  } catch (e) { console.error(e.message); return Response.json({ message: 'Something went wrong.' }, { status: 500 }); }
};
