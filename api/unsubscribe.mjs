import { unsubscribe } from './_digest.mjs';
const run = async (request) => {
  try { return await unsubscribe(request, { ...process.env }); }
  catch (e) { console.error(e.message); return new Response('Something went wrong. Please try again.', { status: 500 }); }
};
export const GET = run;
export const POST = run;
