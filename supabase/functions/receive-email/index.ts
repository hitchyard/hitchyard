// Public webhook: verify_jwt is off because the request is checked against Resend's signature.
import { handle } from './handler.mjs';

Deno.serve((req: Request) => handle(req, Deno.env.toObject()).catch((e) => {
  console.error(e.message);
  return new Response('Error', { status: 500 });
}));
