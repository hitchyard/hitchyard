import { subscribe } from './_digest.mjs';
export const POST = async (request) => {
  try { return await subscribe(request, { ...process.env }); }
  catch (e) { console.error(e.message); return Response.json({ message: 'Something went wrong. Please try again.' }, { status: 500 }); }
};
