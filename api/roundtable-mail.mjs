// Scheduler: sends roundtable reminders and follow-ups that are due. Safe to call as often as you like.
import { settings, sendDue } from './_roundtable.mjs';
export const GET = async () => {
  try { return Response.json(await sendDue(settings({ ...process.env }))); }
  catch (e) { console.error(e.message); return Response.json({ message: 'Something went wrong.' }, { status: 500 }); }
};
