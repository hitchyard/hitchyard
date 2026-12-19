// Resend calls this when mail arrives at a team address (hitchyard.com/api/receive-email).
// The logic is a copy of supabase/functions/receive-email/handler.mjs (keep the two the same).
import { handle } from './_email-handler.mjs';
import { handleFathom } from './_fathom.mjs';
import { handleCircleback } from './_circleback.mjs';

const env = () => ({ SUPABASE_URL: 'https://sdhwpzwbwtpkrfrcqxlw.supabase.co', ...process.env });

async function run(request) {
  try {
    const from = new URL(request.url).searchParams.get('from');
    if (from === 'circleback') return await handleCircleback(request, env());
    return from === 'fathom' ? await handleFathom(request, env()) : await handle(request, env());
  }
  catch (e) { console.error(e.message); return new Response('Error', { status: 500 }); }
}

export const POST = run;
export const GET = run;
