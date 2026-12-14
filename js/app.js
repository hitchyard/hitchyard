// Hitchyard demo. Rules, approvals and the audit log run in the database
// (supabase/migrations); this file only shows them.
const SUPABASE_URL = 'https://sdhwpzwbwtpkrfrcqxlw.supabase.co';
const SUPABASE_KEY = 'sb_publishable__KZfPSQoMoen5PtPF1pRxQ_hg2LbzFF';

// Public anon key (safe in the browser); the file reader requires this form.
const SUPABASE_ANON_JWT = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InNkaHdwendid3Rwa3JmcmNxeGx3Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTcyMDQzNjAsImV4cCI6MjExMjc4MDM2MH0.PtcCFHfvc9ummGpnph5fDAAQOGZcUOih6x1rhGhNf18';

const $ = (id) => document.getElementById(id);
const TYPES = {
  rate_confirmation: 'Rate confirmation', bol: 'Bill of lading', check_in: 'Carrier check-in',
  pod: 'Proof of delivery', invoice: 'Carrier invoice',
};
const EXAMPLES = {
  rate_confirmation: (r) => `Load: ${r}\nRate: $1,850.00\nWeight: 38,000 lbs\nDelivery appointment: 2026-12-11 14:00`,
  bol: (r) => `Load: ${r}\nShipper: Sample Shipper\nWeight: 38,000 lbs`,
  check_in: (r) => `Load: ${r}\nStatus: delivered\nArrived: 2026-12-11 13:40`,
  pod: (r) => `Load: ${r}\nSigned by: J. Sample`,
  invoice: (r) => `Load: ${r}\nAmount: $1,850.00`,
};
let session, board, current;

const store = {
  get() { try { return localStorage.getItem('hy_session'); } catch { return null; } },
  set(v) { try { localStorage.setItem('hy_session', v); } catch { /* private mode */ } },
};

async function rpc(fn, args = {}) {
  const res = await fetch(`${SUPABASE_URL}/rest/v1/rpc/${fn}`, {
    method: 'POST',
    headers: { apikey: SUPABASE_KEY, 'Content-Type': 'application/json' },
    body: JSON.stringify(args),
  });
  const data = await res.json().catch(() => null);
  if (!res.ok) throw new Error(data?.message || `Request failed (${res.status})`);
  return data;
}

// Text is always set as text, never as HTML: documents are user input.
function el(tag, props = {}, ...children) {
  const node = Object.assign(document.createElement(tag), props);
  node.append(...children.filter(Boolean));
  return node;
}

async function run(work) {
  $('message').textContent = '';
  const buttons = document.querySelectorAll('button');
  buttons.forEach((b) => { b.disabled = true; });
  try { await work(); }
  catch (e) { $('message').textContent = e.message; }
  finally { document.querySelectorAll('button').forEach((b) => { b.disabled = false; }); }
}

async function start(fresh) {
  session = fresh ? null : store.get();
  if (session) {
    try { board = await rpc('hy_get_board', { p_session: session }); }
    catch (e) { if (!/Unknown demo session/.test(e.message)) throw e; session = null; }
  }
  if (!session) {
    session = await rpc('hy_start_demo');
    store.set(session);
    board = await rpc('hy_get_board', { p_session: session });
    current = null;
  }
  render();
}

function decide(x, decision, note) {
  run(async () => {
    board = await rpc('hy_decide', {
      p_session: session, p_exception_id: x.id, p_decision: decision,
      p_name: $('name').value, p_note: note,
    });
    render();
  });
}

function exceptionCard(x) {
  const card = el('article', { className: `card ${x.severity}-edge` },
    el('h3', {}, el('span', { className: `tag ${x.severity}`, textContent: x.severity }), x.title),
    el('p', { textContent: x.detail }),
    el('p', {}, el('strong', { textContent: 'Suggested fix: ' }), x.recommendation));
  if (x.status === 'open') {
    const note = el('input', { placeholder: 'Note (required to reject)', maxLength: 500 });
    note.setAttribute('aria-label', `Note for ${x.title}`);
    card.append(el('div', { className: 'actions' }, note,
      el('button', { type: 'button', textContent: 'Approve', onclick: () => decide(x, 'approved', note.value) }),
      el('button', { type: 'button', textContent: 'Reject', className: 'quiet', onclick: () => decide(x, 'rejected', note.value) })));
  } else {
    card.append(el('p', { className: 'muted', textContent:
      `${x.status === 'approved' ? 'Approved' : 'Rejected'} by ${x.decided_by}${x.decision_note ? `: ${x.decision_note}` : ''}. Nothing was sent automatically.` }));
  }
  return card;
}

async function readFile(file, docType) {
  if (file.size > 4 * 1024 * 1024) throw new Error('Files must be under 4 MB.');
  const data = await new Promise((ok, fail) => {
    const r = new FileReader();
    r.onload = () => ok(String(r.result).split(',')[1]);
    r.onerror = () => fail(new Error('Could not open that file.'));
    r.readAsDataURL(file);
  });
  const res = await fetch(`${SUPABASE_URL}/functions/v1/read-document`, {
    method: 'POST',
    headers: { Authorization: `Bearer ${SUPABASE_ANON_JWT}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ session, doc_type: docType, media_type: file.type, data }),
  });
  const out = await res.json().catch(() => null);
  if (!res.ok) throw new Error(out?.message || `Could not read the file (${res.status})`);
  return out.text;
}

function addForm(load) {
  const select = el('select', {}, ...Object.entries(TYPES).map(([v, t]) => el('option', { value: v, textContent: t })));
  const text = el('textarea', { maxLength: 4000 });
  const fill = () => { text.value = EXAMPLES[select.value](load.ref); };
  select.onchange = fill;
  select.value = 'pod';
  fill();
  const file = el('input', { type: 'file', accept: 'application/pdf,image/png,image/jpeg' });
  file.onchange = () => file.files[0] && run(async () => {
    $('message').textContent = 'Reading the file…';
    text.value = '';
    text.value = await readFile(file.files[0], select.value);
    $('message').textContent = 'Check the fields against your file, then add the document.';
  });
  return el('div', { className: 'form' },
    el('label', {}, 'Document type', select),
    el('label', {}, 'Upload a PDF or photo (optional). It is sent to Claude to be read.', file),
    el('label', {}, 'Document text, one "Label: value" per line (edit it, then add it)', text),
    el('div', { className: 'actions' }, el('button', { type: 'button', textContent: 'Add document and check', onclick: () => run(async () => {
      board = await rpc('hy_add_document', { p_session: session, p_load_id: load.id, p_doc_type: select.value, p_body: text.value });
      render();
    }) })));
}

function render() {
  const open = (l) => l.exceptions.filter((x) => x.status === 'open');
  current = board.loads.find((l) => l.id === current)?.id ?? board.loads[0].id;
  const load = board.loads.find((l) => l.id === current);
  const all = board.loads.flatMap((l) => l.exceptions);

  $('stats').replaceChildren(...[
    ['To review', all.filter((x) => x.status === 'open').length],
    ['High priority', all.filter((x) => x.status === 'open' && x.severity === 'high').length],
    ['Decided', all.filter((x) => x.status === 'approved' || x.status === 'rejected').length],
    ['Loads tracked', board.loads.length],
  ].map(([label, n]) => el('div', {}, el('dt', { textContent: label }), el('dd', { textContent: n }))));

  $('loads').replaceChildren(...board.loads.map((l) => {
    const n = open(l).length;
    const b = el('button', { type: 'button', onclick: () => { current = l.id; render(); } },
      el('span', { className: 'row' }, el('strong', { textContent: l.ref }),
        el('span', { className: n ? 'badge' : 'badge clear', textContent: n || '✓' })),
      el('span', { className: 'muted', textContent: l.lane }));
    b.setAttribute('aria-current', l.id === current);
    b.setAttribute('aria-label', `${l.ref}, ${l.lane}, ${n} to review`);
    return b;
  }));

  const shown = load.exceptions.filter((x) => x.status !== 'cleared')
    .sort((a, b) => (b.status === 'open') - (a.status === 'open'));
  $('load').replaceChildren(
    el('div', { className: 'panel' },
      el('h2', { textContent: load.ref }),
      el('p', { className: 'lane', textContent: load.lane }),
      el('p', { className: 'muted', textContent: load.carrier })),
    ...(shown.length ? shown.map(exceptionCard) : [el('p', { className: 'panel ok', textContent: load.documents.length ? 'No exceptions on this load.' : 'No documents yet. Start with the rate confirmation.' })]),
    el('section', { className: 'panel' },
      el('h2', { textContent: 'Documents' }),
      ...load.documents.map((d) => el('details', {},
        el('summary', {}, TYPES[d.doc_type], el('span', { className: 'muted', textContent: ` ${Object.keys(d.fields).length} fields read` })),
        el('table', {}, ...Object.entries(d.fields).map(([k, v]) =>
          el('tr', {}, el('th', { textContent: k.replaceAll('_', ' ') }), el('td', { textContent: v })))))),
    ),
    el('details', { className: 'panel' }, el('summary', { textContent: 'Add a document' }), addForm(load)));

  $('audit').replaceChildren(...board.audit.filter((a) => a.load_ref === load.ref).map((a) => el('li', {},
    el('strong', { textContent: a.action }),
    el('div', { textContent: a.detail }),
    el('div', { className: 'muted', textContent: `${a.actor} · ${new Date(a.at).toLocaleString()}` }))));
  $('app').hidden = false;
}

$('new-load').onsubmit = (event) => {
  event.preventDefault();
  const form = event.target;
  run(async () => {
    board = await rpc('hy_add_load', {
      p_session: session, p_ref: form.ref.value, p_lane: form.lane.value, p_carrier: form.carrier.value,
    });
    current = board.loads.find((l) => l.ref === form.ref.value.trim().toUpperCase())?.id;
    form.reset();
    render();
  });
};

$('reset').onclick = () => run(() => start(true));
run(() => start(false));
