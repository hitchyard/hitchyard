// Hitchyard. Rules, approvals and the audit log run in the database
// (supabase/migrations); this file only shows them.
import { fileText } from './read.mjs';
import { fieldsFrom, guessType } from './fields.mjs';
import * as auth from './auth.mjs';

const SUPABASE_URL = 'https://sdhwpzwbwtpkrfrcqxlw.supabase.co';
const SUPABASE_KEY = 'sb_publishable__KZfPSQoMoen5PtPF1pRxQ_hg2LbzFF';

// Emailed documents go to <team code>@ this domain (supabase/functions/receive-email).
const INTAKE_DOMAIN = 'hitchyard.com';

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
let session, board, current, team, inbox = [];
auth.setup(SUPABASE_URL, SUPABASE_KEY);
// The sign-up page is visible by default; hide it at once for someone signed in.
if (auth.signedIn()) document.getElementById('landing').hidden = true;

async function rpc(fn, args = {}) {
  const token = await auth.token();
  const res = await fetch(`${SUPABASE_URL}/rest/v1/rpc/${fn}`, {
    method: 'POST',
    headers: { apikey: SUPABASE_KEY, 'Content-Type': 'application/json', ...(token && { Authorization: `Bearer ${token}` }) },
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

// A teammate arrives through an invite link; remember it until they have joined.
const invite = new URLSearchParams(location.search).get('team') || '';

async function start() {
  team = null;
  if (auth.signedIn()) team = await rpc('hy_my_workspace');
  if (team) {
    session = team.session;
    board = await rpc('hy_get_board', { p_session: session });
    render();
    // Absent until the database has the email intake change.
    $('inbox').hidden = !team.intake;
    if (team.intake) await mail();
  }
  account();
  if (team?.owner) await signups();
}

async function signups() {
  const rows = await rpc('hy_list_requests');
  // Absent until the network migration is applied.
  const network = await rpc('hy_list_network').catch(() => []);
  $('signups').querySelector('summary').textContent = `Sign-ups (${rows.length}) · Ops Desk applications (${network.length})`;
  $('signup-list').replaceChildren(...(rows.length ? rows.map((r) => el('div', { className: 'signup' },
    el('strong', { textContent: `${r.company} · ${r.kind === 'full' ? 'wants full access' : 'new pilot'}` }),
    el('div', {}, `${r.name} · `, el('a', { href: `mailto:${encodeURIComponent(r.email)}`, textContent: r.email })),
    el('div', { className: 'muted', textContent: [new Date(r.at).toLocaleString(),
      r.loads_per_month != null && `${r.loads_per_month} loads a month`, r.note].filter(Boolean).join(' · ') })))
    : [el('p', { className: 'muted', textContent: 'No sign-ups yet.' })]),
    ...network.map((a) => el('div', { className: 'signup' },
      el('strong', { textContent: `${a.company} · Ops Desk application` }),
      el('div', {}, `${a.name}, ${a.role} · `, el('a', { href: `mailto:${encodeURIComponent(a.email)}`, textContent: a.email })),
      el('div', { className: 'muted', textContent: [new Date(a.at).toLocaleString(), a.challenge, a.details].filter(Boolean).join(' · ') }))));
}

const intakeAddress = () => `${team.intake}@${INTAKE_DOMAIN}`;

async function mail() {
  inbox = await rpc('hy_list_inbox', { p_session: session });
  renderInbox();
}

// Fields are picked out again when the load or document type changes, without re-reading the file.
function reviewForm(item, text) {
  // Preselect a load only when exactly one load number appears, as a whole word.
  const seen = `${item.subject} ${item.filename} ${text}`.toUpperCase();
  const named = board.loads.filter((l) => new RegExp(`(^|[^A-Z0-9-])${l.ref}($|[^A-Z0-9-])`).test(seen));
  const guess = named.length === 1 ? named[0] : null;
  const load = el('select', {}, el('option', { value: '', textContent: 'Choose the load' }),
    ...board.loads.map((l) => el('option', { value: l.id, textContent: `${l.ref} · ${l.lane}` })));
  load.value = guess?.id ?? '';
  const type = el('select', {}, el('option', { value: '', textContent: 'Choose the type' }),
    ...Object.entries(TYPES).map(([v, t]) => el('option', { value: v, textContent: t })));
  type.value = guessType(`${item.filename} ${item.subject}`) || guessType(text.slice(0, 300)) || '';
  const body = el('textarea', { maxLength: 4000 });
  const note = el('p', { className: 'muted' });
  const fill = () => {
    body.value = '';
    note.textContent = 'Choose the load and document type to see what was read.';
    const ref = board.loads.find((l) => l.id === Number(load.value))?.ref;
    if (!type.value || !ref) return;
    const found = fieldsFrom(text, type.value, ref);
    body.value = found.text;
    note.textContent = found.missing.length ? `Could not find: ${found.missing.join(', ')}. Type what is missing.`
      : 'Check the fields against your file.';
  };
  load.onchange = type.onchange = fill;
  fill();
  return el('div', { className: 'form' },
    el('label', {}, 'Load', load), el('label', {}, 'Document type', type), note,
    el('label', {}, 'Document text, one "Label: value" per line', body),
    el('div', { className: 'actions' }, el('button', { type: 'button', textContent: 'File on this load and check', onclick: () => run(async () => {
      if (!load.value || !type.value) throw new Error('Choose the load and the document type.');
      board = await rpc('hy_file_inbox', { p_session: session, p_id: item.id, p_load_id: Number(load.value), p_doc_type: type.value, p_body: body.value });
      current = Number(load.value);
      render();
      await mail();
    }) })));
}

async function emailedFile(item) {
  const data = await rpc('hy_inbox_file', { p_session: session, p_id: item.id });
  return new File([Uint8Array.from(atob(data.replaceAll('\n', '')), (c) => c.charCodeAt(0))],
    item.filename || 'attachment', { type: item.type });
}

function inboxCard(item) {
  const card = el('article', { className: 'card' },
    el('h3', { textContent: item.has_file ? item.filename || 'Attachment' : item.subject }),
    el('p', { className: 'muted', textContent: [`From ${item.sender}`, item.has_file && item.subject,
      new Date(item.at).toLocaleString()].filter(Boolean).join(' · ') }));
  const discard = el('button', { type: 'button', className: 'quiet', textContent: item.has_file ? 'Delete' : 'Done', onclick: () => {
    if (item.has_file && !confirm(`Delete ${item.filename || 'this attachment'}? This cannot be undone.`)) return;
    run(async () => { await rpc('hy_discard_inbox', { p_session: session, p_id: item.id }); await mail(); });
  } });
  const actions = el('div', { className: 'actions' }, discard);
  if (item.has_file) {
    const open = el('button', { type: 'button', textContent: 'Read it' });
    open.onclick = () => run(async () => {
      $('message').textContent = 'Reading the file… the first photo can take a little while.';
      const text = await fileText(await emailedFile(item)).catch((e) => e);
      $('message').textContent = text instanceof Error ? text.message : '';
      open.remove();
      card.append(reviewForm(item, text instanceof Error ? '' : text));
    });
    const view = el('button', { type: 'button', className: 'quiet', textContent: 'Download', onclick: () => run(async () => {
      const link = el('a', { href: URL.createObjectURL(await emailedFile(item)), download: item.filename || 'attachment' });
      link.click();
      setTimeout(() => URL.revokeObjectURL(link.href), 1000);
    }) });
    actions.prepend(open, view);
  }
  card.append(actions);
  return card;
}

function renderInbox() {
  $('inbox-title').textContent = `Emailed documents (${inbox.length})`;
  $('intake-address').textContent = intakeAddress();
  $('inbox-list').replaceChildren(...(inbox.length ? inbox.map(inboxCard)
    : [el('p', { className: 'muted', textContent: 'Nothing waiting.' })]));
}

// The sign-up page until there is a workspace, then the desk.
function account() {
  const signedIn = auth.signedIn();
  $('landing').hidden = Boolean(team);
  $('app').hidden = !team;
  $('mode').hidden = !team;
  $('full').hidden = !team || team.full;
  $('sign-in-open').hidden = signedIn;
  $('sign-out').hidden = !signedIn;
  // Someone with an account but no workspace only needs the company details.
  $('credentials').hidden = signedIn;
  for (const input of $('credentials').querySelectorAll('input')) input.disabled = signedIn;
  $('invite').hidden = !team;
  $('signups').hidden = !team?.owner;
  if (!team?.owner) $('signup-list').replaceChildren();
  // Invited people join an existing team, so the company questions do not apply.
  for (const label of $('apply').querySelectorAll('.new-team')) {
    label.hidden = Boolean(invite);
    for (const input of label.querySelectorAll('input, textarea')) input.disabled = Boolean(invite);
  }
  $('apply-title').textContent = invite ? "Join your team" : 'Sign up for the pilot';
  $('apply-button').textContent = invite ? 'Join' : 'Start the pilot';
  if (!team) return;
  $('mode').textContent = team.full ? `${team.team} · full access`
    : `${team.team} · ${team.days_left ? `pilot, ${team.days_left} days left` : 'pilot ended'}`;
  $('name').value = team.name;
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

function addForm(load) {
  const select = el('select', {}, ...Object.entries(TYPES).map(([v, t]) => el('option', { value: v, textContent: t })));
  const text = el('textarea', { maxLength: 4000 });
  const fill = () => { text.value = EXAMPLES[select.value](load.ref); };
  select.onchange = fill;
  select.value = 'pod';
  fill();
  const file = el('input', { type: 'file', accept: 'application/pdf,image/png,image/jpeg' });
  file.onchange = () => file.files[0] && run(async () => {
    $('message').textContent = 'Reading the file… the first photo can take a little while.';
    text.value = '';
    const { text: found, missing } = fieldsFrom(await fileText(file.files[0]), select.value, load.ref);
    text.value = found;
    file.value = '';
    $('message').textContent = missing.length
      ? `Could not find: ${missing.join(', ')}. Type what is missing, check the rest, then add the document.`
      : 'Check the fields against your file, then add the document.';
  });
  return el('div', { className: 'form' },
    el('label', {}, 'Document type', select),
    el('label', {}, 'Choose a PDF or photo (optional). It is read on your device and the file is not uploaded.', file),
    el('label', {}, 'Document text, one "Label: value" per line (edit it, then add it)', text),
    el('div', { className: 'actions' }, el('button', { type: 'button', textContent: 'Add document and check', onclick: () => run(async () => {
      board = await rpc('hy_add_document', { p_session: session, p_load_id: load.id, p_doc_type: select.value, p_body: text.value });
      render();
    }) })));
}

function render() {
  const open = (l) => l.exceptions.filter((x) => x.status === 'open');
  current = board.loads.find((l) => l.id === current)?.id ?? board.loads[0]?.id;
  const load = board.loads.find((l) => l.id === current);
  const all = board.loads.flatMap((l) => l.exceptions);

  $('stats').replaceChildren(...[
    ['To review', all.filter((x) => x.status === 'open').length],
    ['High priority', all.filter((x) => x.status === 'open' && x.severity === 'high').length],
    ['Decided', all.filter((x) => x.status === 'approved' || x.status === 'rejected').length],
    ['Loads tracked', board.loads.length],
  ].map(([label, n]) => el('div', {}, el('dt', { textContent: label }), el('dd', { textContent: n }))));

  const term = $('search').value.trim().toLowerCase();
  const listed = board.loads.filter((l) => (!$('open-only').checked || open(l).length)
    && `${l.ref} ${l.lane} ${l.carrier}`.toLowerCase().includes(term));
  $('loads').replaceChildren(...(listed.length || !board.loads.length ? [] : [el('p', { className: 'muted', textContent: 'No loads match.' })]), ...listed.map((l) => {
    const n = open(l).length;
    const b = el('button', { type: 'button', onclick: () => { current = l.id; render(); } },
      el('span', { className: 'row' }, el('strong', { textContent: l.ref }),
        el('span', { className: n ? 'badge' : 'badge clear', textContent: n || '✓' })),
      el('span', { className: 'muted', textContent: l.lane }));
    b.setAttribute('aria-current', l.id === current);
    b.setAttribute('aria-label', `${l.ref}, ${l.lane}, ${n} to review`);
    return b;
  }));

  if (!load) {
    $('load').replaceChildren(el('p', { className: 'panel', textContent: 'No loads yet. Add your first one with "Add your own load".' }));
    $('audit').replaceChildren();
    return;
  }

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

$('search').oninput = () => render();
$('open-only').onchange = () => render();
$('export').onclick = () => {
  // A leading quote stops spreadsheet programs from running document text as a formula.
  const cell = (v) => `"${String(v).replace(/^[=+\-@\t\r]/, "'$&").replaceAll('"', '""')}"`;
  const rows = [['Time', 'Load', 'Who', 'Action', 'Detail'],
    ...[...board.audit].reverse().map((a) => [a.at, a.load_ref, a.actor, a.action, a.detail])];
  const link = el('a', {
    href: URL.createObjectURL(new Blob(['\ufeff' + rows.map((r) => r.map(cell).join(',')).join('\r\n')], { type: 'text/csv' })),
    download: `hitchyard-audit-${new Date().toISOString().slice(0, 10)}.csv`,
  });
  link.click();
  setTimeout(() => URL.revokeObjectURL(link.href), 1000);
};
$('sign-in-open').onclick = () => { $('sign-in').hidden = !$('sign-in').hidden; $('sign-in').email.focus(); };
$('sign-in').onsubmit = (event) => {
  event.preventDefault();
  const form = event.target;
  run(async () => {
    await auth.signIn(form.email.value, form.password.value);
    form.reset();
    form.hidden = true;
    current = null;
    await start();
  });
};
$('sign-out').onclick = () => run(async () => {
  await auth.signOut();
  current = null;
  $('search').value = '';
  $('open-only').checked = false;
  inbox = [];
  for (const id of ['inbox-list', 'intake-address', 'loads', 'load', 'audit', 'stats']) $(id).replaceChildren(); // nothing left behind
  await start();
});
// Pick up what teammates did while this tab was in the background.
document.addEventListener('visibilitychange', () => {
  if (document.visibilityState === 'visible' && team && !document.querySelector('#load .form')?.closest('details').open) {
    run(async () => {
      board = await rpc('hy_get_board', { p_session: session });
      render();
      // Leave a half-checked emailed document alone.
      if (team.intake && !document.querySelector('#inbox-list .form')) await mail();
    });
  }
});
$('apply').onsubmit = (event) => {
  event.preventDefault();
  const form = event.target;
  run(async () => {
    if (!auth.signedIn() && !(await auth.signUp(form.email.value, form.password.value))) {
      $('message').textContent = 'Check your email to confirm your address, then sign in.';
      scrollTo(0, 0);
      return;
    }
    try {
      if (invite) await rpc('hy_join_team', { p_code: invite, p_name: form.person.value });
      else await rpc('hy_join', {
        p_company: form.company.value, p_name: form.person.value,
        p_loads: form.loads.value ? Number(form.loads.value) : null, p_note: form.note.value,
      });
    } catch (e) { account(); throw e; }
    form.reset();
    await start();
    scrollTo(0, 0);
  });
};
$('refresh-mail').onclick = () => run(mail);
$('copy-address').onclick = () => run(async () => {
  try {
    await navigator.clipboard.writeText(intakeAddress());
    $('message').textContent = 'Address copied. Forward load paperwork to it.';
  } catch { $('message').textContent = `Forward load paperwork to ${intakeAddress()}`; }
});
$('invite').onclick = () => run(async () => {
  const link = `${location.origin}/pilot?team=${team.invite}`;
  try {
    await navigator.clipboard.writeText(link);
    $('message').textContent = 'Invite link copied. Anyone who has it can join your team, so send it only to teammates.';
  } catch { $('message').textContent = `Send this to your teammates only: ${link}`; }
});
$('full').onclick = () => run(async () => {
  await rpc('hy_sign_up_full');
  await start();
  $('message').textContent = 'You are signed up for full access. We will be in touch about the plan and billing.';
});
run(start);
