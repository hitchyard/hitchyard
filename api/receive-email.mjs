// Resend calls this when mail arrives at a team address (hitchyard.com/api/receive-email).
// The logic is shared with the Supabase copy in supabase/functions/receive-email.
import { handle } from '../supabase/functions/receive-email/handler.mjs';

const env = () => ({ SUPABASE_URL: 'https://sdhwpzwbwtpkrfrcqxlw.supabase.co', ...process.env });

async function run(request) {
  try { return await handle(request, env()); }
  catch (e) { console.error(e.message); return new Response('Error', { status: 500 }); }
}

export const POST = run;
export const GET = run;
