// LinkedIn redirects here after the owner approves access (hitchyard.com/api/linkedin-callback).
import { callback } from './_linkedin.mjs';

export const GET = async (request) => {
  try { return await callback(request, { ...process.env }); }
  catch (e) { console.error(e.message); return new Response('Something went wrong. Go back to the Growth page and try again.', { status: 500 }); }
};
