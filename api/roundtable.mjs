import { register } from './_roundtable.mjs';
export const POST = async (request) => {
  try { return await register(request, { ...process.env }); }
  catch (e) { console.error(e.message); return Response.json({ message: 'Something went wrong. Please try again.' }, { status: 500 }); }
};
