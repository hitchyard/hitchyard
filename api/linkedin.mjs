// The Growth page calls this (POST) and the scheduler calls it (GET). See api/_linkedin.mjs.
import { handle } from './_linkedin.mjs';

const go = async (request) => {
  try { return await handle(request, { ...process.env }); }
  catch (e) { console.error(e.message); return Response.json({ message: 'Something went wrong. Please try again.' }, { status: 500 }); }
};
export const GET = go;
export const POST = go;
