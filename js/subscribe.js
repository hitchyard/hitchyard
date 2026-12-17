// Blog subscribe form: posts the email to /api/subscribe.
const f = document.getElementById('subscribe');
if (f) f.addEventListener('submit', async (e) => {
  e.preventDefault();
  const note = document.getElementById('subscribe-note'), btn = f.querySelector('button');
  btn.disabled = true; note.textContent = '';
  try {
    const res = await fetch('/api/subscribe', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ email: f.email.value, website: f.website.value, source: 'blog' }) });
    const out = await res.json().catch(() => null);
    if (!res.ok) throw new Error(out?.message || 'Something went wrong. Please try again.');
    f.replaceChildren(Object.assign(document.createElement('p'), { textContent: 'You are subscribed. Thank you.' }));
  } catch (err) { note.textContent = err.message; btn.disabled = false; }
});
