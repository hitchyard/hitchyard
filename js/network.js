// Broker Ops Desk application form. Saved by hy_apply_network.
const SUPABASE_URL = 'https://sdhwpzwbwtpkrfrcqxlw.supabase.co';
const SUPABASE_KEY = 'sb_publishable__KZfPSQoMoen5PtPF1pRxQ_hg2LbzFF';
const $ = (id) => document.getElementById(id);
// Team invite links used to open the home page; send them to the pilot page.
if (new URLSearchParams(location.search).has('team')) location.replace(`/pilot${location.search}`);

$('network').onsubmit = async (event) => {
  event.preventDefault();
  const f = event.target, button = $('network-button');
  $('message').textContent = '';
  button.disabled = true;
  try {
    const res = await fetch(`${SUPABASE_URL}/rest/v1/rpc/hy_apply_network`, {
      method: 'POST',
      headers: { apikey: SUPABASE_KEY, 'Content-Type': 'application/json' },
      body: JSON.stringify({ p_name: f.person.value, p_email: f.email.value, p_company: f.company.value,
        p_role: f.role.value, p_challenge: f.challenge.value, p_website: f.website.value, p_details: f.details.value }),
    });
    if (!res.ok) throw new Error((await res.json().catch(() => null))?.message || 'Something went wrong. Please try again.');
    f.hidden = true;
    $('thanks').hidden = false;
    $('thanks').focus?.();
    scrollTo(0, 0);
  } catch (e) {
    $('message').textContent = e.message;
  } finally { button.disabled = false; }
};
