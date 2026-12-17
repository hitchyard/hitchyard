// Broker Ops Desk application form. Sent to /api/apply, which saves it and sends the emails.
const $ = (id) => document.getElementById(id);
// Team invite links used to open the home page; send them to the pilot page.
if (new URLSearchParams(location.search).has('team')) location.replace(`/pilot${location.search}`);

$('network').onsubmit = async (event) => {
  event.preventDefault();
  const f = event.target, button = $('network-button');
  $('message').textContent = '';
  button.disabled = true;
  try {
    const res = await fetch('/api/apply', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ name: f.person.value, email: f.email.value, company: f.company.value,
        role: f.role.value, challenge: f.challenge.value, website: f.website.value, details: f.details.value }),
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
