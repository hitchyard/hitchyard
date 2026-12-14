-- The file reader moved to Vercel, which calls this with the public key.
-- Abuse can only use up the read caps; it cannot spend without the server's Claude key.
grant execute on function public.hy_claim_ai_read(uuid) to anon;
