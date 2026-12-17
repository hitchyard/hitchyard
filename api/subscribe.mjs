// One function for both: JSON POST = subscribe; link (GET) and form POST = unsubscribe.
import { subscribe, unsubscribe } from './_digest.mjs';
export const GET = async (request) => {
  try { return await unsubscribe(request, { ...process.env }); }
  catch (e) { console.error(e.message); return new Response('Something went wrong. Please try again.', { status: 500 }); }
};
export const POST = async (request) => {
  try {
    const form = (request.headers.get('content-type') || '').includes('application/x-www-form-urlencoded');
    return form ? await unsubscribe(request, { ...process.env }) : await subscribe(request, { ...process.env });
  } catch (e) { console.error(e.message); return Response.json({ message: 'Something went wrong. Please try again.' }, { status: 500 }); }
};
