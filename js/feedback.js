// Feedback form opened from the follow-up email. The link carries a private token for one registration.
const $ = (id) => document.getElementById(id);
const SUPABASE_URL = 'https://sdhwpzwbwtpkrfrcqxlw.supabase.co';
const SUPABASE_KEY = 'sb_publishable__KZfPSQoMoen5PtPF1pRxQ_hg2LbzFF';
const token = new URLSearchParams(location.search).get('t') || '';
if (!/^[0-9a-f-]{36}$/i.test(token)) { $('feedback').hidden = true; $('message').textContent = 'This feedback link is not valid.'; }
$('feedback').onsubmit = async (e) => {
  e.preventDefault(); const f = e.target; $('message').textContent = '';
  const res = await fetch(`${SUPABASE_URL}/rest/v1/rpc/hy_submit_feedback`, { method: 'POST',
    headers: { apikey: SUPABASE_KEY, Authorization: `Bearer ${SUPABASE_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_token: token, p_rating: Number(f.rating.value), p_text: f.text.value }) });
  const out = await res.json().catch(() => null);
  if (!res.ok || out === false) { $('message').textContent = out?.message || 'This feedback link is not valid.'; return; }
  f.hidden = true; $('thanks').hidden = false;
};
