// Roundtable landing page: shows the next date and registers people through /api/roundtable.
const $ = (id) => document.getElementById(id);
const SUPABASE_URL = 'https://sdhwpzwbwtpkrfrcqxlw.supabase.co';
const SUPABASE_KEY = 'sb_publishable__KZfPSQoMoen5PtPF1pRxQ_hg2LbzFF';
const fmt = (iso) => new Date(iso).toLocaleString([], { dateStyle: 'full', timeStyle: 'short' });

fetch(`${SUPABASE_URL}/rest/v1/rpc/hy_next_roundtable`, { method: 'POST',
  headers: { apikey: SUPABASE_KEY, Authorization: `Bearer ${SUPABASE_KEY}`, 'Content-Type': 'application/json' }, body: '{}' })
  .then((r) => r.json()).then((n) => { $('next').textContent = n?.starts_at ? `Next: ${fmt(n.starts_at)}` : 'Next date coming soon.'; })
  .catch(() => {});

$('register').onsubmit = async (event) => {
  event.preventDefault();
  const f = event.target, button = $('register-button');
  $('message').textContent = ''; button.disabled = true;
  try {
    const res = await fetch('/api/roundtable', { method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ name: f.person.value, email: f.email.value, company: f.company.value, role: f.role.value, challenge: f.challenge.value, website: f.website.value, details: refNote() }) });
    const out = await res.json().catch(() => null);
    if (!res.ok) throw new Error(out?.message || 'Something went wrong. Please try again.');
    if (f.subscribe.checked) fetch('/api/subscribe', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ name: f.person.value, email: f.email.value, source: 'roundtable' }) }).catch(() => {});
    f.hidden = true; $('thanks').hidden = false;
    $('thanks-title').textContent = out.registered ? 'You are registered' : 'Application received';
    $('thanks-text').textContent = out.registered ? `${out.roundtable.title}, ${fmt(out.roundtable.starts_at)}. We emailed the details.` : 'The next date is not set yet. We will email you when it is.';
    scrollTo(0, 0);
  } catch (e) { $('message').textContent = e.message; } finally { button.disabled = false; }
};
// Where did this person come from? ?ref=linkedin-post and similar, stored with the application.
function refNote() {
  const ref = new URLSearchParams(location.search).get('ref') || '';
  return /^[a-z0-9_-]{1,40}$/i.test(ref) ? `Came from: ${ref}` : '';
}
