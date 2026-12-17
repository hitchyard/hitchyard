// Scheduler: sends roundtable reminders and follow-ups, new-article emails and newsletters that are due. Safe to call as often as you like.
import { settings, sendDue } from './_roundtable.mjs';
import { sendMailings } from './_digest.mjs';
export const GET = async () => {
  try {
    const c = settings({ ...process.env });
    return Response.json({ ...(await sendDue(c)), mailings: await sendMailings(c) });
  } catch (e) { console.error(e.message); return Response.json({ message: 'Something went wrong.' }, { status: 500 }); }
};
