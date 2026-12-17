// Stripe calls this (hitchyard.com/api/stripe-webhook). See api/_billing.mjs.
import { webhook } from './_billing.mjs';

export const POST = async (request) => {
  try { return await webhook(request, { ...process.env }); }
  catch (e) { console.error(e.message); return new Response('Error', { status: 500 }); }
};
export const GET = POST;
