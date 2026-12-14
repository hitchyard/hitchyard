// Hitchyard demo. Rules, approvals and the audit log run in the database
// (supabase/migrations); this file only shows them.
const SUPABASE_URL = 'https://shllfixeaajoreetfibm.supabase.co';
const SUPABASE_KEY = 'sb_publishable_gXNP3IlUVe6UecweyeWX3w_YhOu2vIz';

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
  const card = el('article', { className: 'card' },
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

function addForm(load) {
  const select = el('select', {}, ...Object.entries(TYPES).map(([v, t]) => el('option', { value: v, textContent: t })));
  const text = el('textarea', { maxLength: 4000 });
  const fill = () => { text.value = EXAMPLES[select.value](load.ref); };
  select.onchange = fill;
  select.value = 'pod';
  fill();
  return el('div', { className: 'card' },
    el('label', {}, 'Document type', select),
    el('label', {}, 'Document text, one "Label: value" per line (edit it, then add it)', text),
    el('div', { className: 'actions' }, el('button', { type: 'button', textContent: 'Add document and check', onclick: () => run(async () => {
      board = await rpc('hy_add_document', { p_session: session, p_load_id: load.id, p_doc_type: select.value, p_body: text.value });
      render();
    }) })));
}

function render() {
  const open = (l) => l.exceptions.filter((x) => x.status === 'open').length;
  current = board.loads.find((l) => l.id === current)?.id ?? board.loads[0].id;
  const load = board.loads.find((l) => l.id === current);

  $('loads').replaceChildren(...board.loads.map((l) => {
    const b = el('button', { type: 'button', onclick: () => { current = l.id; render(); } },
      el('strong', { textContent: l.ref }),
      el('div', { className: 'muted', textContent: open(l) ? `${open(l)} to review` : 'Nothing open' }));
    b.setAttribute('aria-current', l.id === current);
    return b;
  }));

  const shown = load.exceptions.filter((x) => x.status !== 'cleared')
    .sort((a, b) => (b.status === 'open') - (a.status === 'open'));
  $('load').replaceChildren(
    el('h2', { textContent: `${load.ref}: ${load.lane}` }),
    el('p', { className: 'muted', textContent: load.carrier }),
    ...(shown.length ? shown.map(exceptionCard) : [el('p', { className: 'card', textContent: 'No exceptions on this load.' })]),
    el('h2', { textContent: 'Documents received' }),
    ...load.documents.map((d) => el('details', { className: 'card' },
      el('summary', { textContent: `${TYPES[d.doc_type]} (${Object.keys(d.fields).length} fields read)` }),
      el('pre', { textContent: d.body }))),
    el('h2', { textContent: 'Add a document' }),
    addForm(load));

  $('audit').replaceChildren(...board.audit.map((a) => el('li', {},
    el('strong', { textContent: `${a.load_ref} · ${a.action}` }),
    el('div', { textContent: a.detail }),
    el('div', { className: 'muted', textContent: `${a.actor} · ${new Date(a.at).toLocaleString()}` }))));
  $('app').hidden = false;
}

$('reset').onclick = () => run(() => start(true));
run(() => start(false));
