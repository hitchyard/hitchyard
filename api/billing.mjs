// The Billing panel calls this to start Stripe Checkout or the customer portal. See api/_billing.mjs.
import { billing } from './_billing.mjs';

export const POST = async (request) => {
  try { return await billing(request, { ...process.env }); }
  catch (e) { console.error(e.message); return Response.json({ message: 'Something went wrong. Please try again.' }, { status: 500 }); }
};
