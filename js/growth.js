// The owner's Growth page: prospects to invite and the LinkedIn post queue.
// Rules and permissions live in the database (supabase/migrations/20261224_hitchyard_growth.sql).
import * as auth from './auth.mjs';

const SUPABASE_URL = 'https://sdhwpzwbwtpkrfrcqxlw.supabase.co';
const SUPABASE_KEY = 'sb_publishable__KZfPSQoMoen5PtPF1pRxQ_hg2LbzFF';
const $ = (id) => document.getElementById(id);
auth.setup(SUPABASE_URL, SUPABASE_KEY);

const CATEGORIES = { education: 'Freight education', operations: 'Operational challenge', discussion: 'Broker discussion',
  announcement: 'Announcement', poll: 'Question or poll', product: 'Hitchyard insight', invitation: 'Roundtable invitation' };
const STATUSES = { identified: 'Identified', invited: 'Invited', interested: 'Interested', applied: 'Applied', member: 'Member', not_interested: 'Not interested' };
const POST_STATUS = { draft: 'Waiting for approval', approved: 'Approved', rejected: 'Rejected', publishing: 'Publishing', published: 'Published', failed: 'Failed' };
let data, discovery, dash, rounds, articles, automation, topics, weekly, plan, transcripts, newsletters, channels, strategyReport, referrals, strategyPick = 'speaking', histories = {};
const PROBLEMS = { carrier_fall_offs: 'Carrier fall-offs', detention_disputes: 'Detention disputes', missing_paperwork: 'Missing paperwork', missed_pickups: 'Missed pickups', shipment_delays: 'Shipment delays', exception_communication: 'Exception communication and follow-up', other: 'Other' };
const INTEREST = { unknown: 'Not discussed', yes: 'Would test', maybe: 'Maybe', no: 'No' };

function el(tag, props = {}, ...kids) {
  const node = Object.assign(document.createElement(tag), props);
  for (const k of kids.flat()) if (k != null) node.append(k);
  return node;
}
const say = (text) => { $('message').textContent = text || ''; if (text) scrollTo(0, 0); };
async function rpc(fn, args = {}) {
  const token = await auth.token();
  const res = await fetch(`${SUPABASE_URL}/rest/v1/rpc/${fn}`, {
    method: 'POST',
    headers: { apikey: SUPABASE_KEY, 'Content-Type': 'application/json', ...(token && { Authorization: `Bearer ${token}` }) },
    body: JSON.stringify(args),
  });
  const body = await res.json().catch(() => null);
  if (!res.ok) throw new Error(body?.message || `Request failed (${res.status})`);
  return body;
}
async function server(body) {
  const res = await fetch('/api/linkedin', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${await auth.token()}` },
    body: JSON.stringify(body),
  });
  const out = await res.json().catch(() => null);
  if (!res.ok) throw new Error(out?.message || 'Something went wrong.');
  return out;
}
const act = (fn) => async (...a) => {
  say('');
  try { await fn(...a); await load(); } catch (e) { say(e.message); }
};
const when = (iso) => (iso ? new Date(iso).toLocaleString([], { dateStyle: 'medium', timeStyle: 'short' }) : '');
const localInput = (iso) => { if (!iso) return ''; const d = new Date(iso); d.setMinutes(d.getMinutes() - d.getTimezoneOffset()); return d.toISOString().slice(0, 16); };

async function load() {
  data = await rpc('hy_growth');
  $('sign-in').hidden = true;
  $('app').hidden = false;
  $('sign-out').hidden = false;
  // Discovery arrives in a separate database update; the rest of the page works without it.
  try { discovery = await rpc('hy_discovery'); } catch { discovery = null; }
  try { dash = await rpc('hy_dashboard'); rounds = await rpc('hy_roundtables'); } catch { dash = null; rounds = null; }
  try { articles = await rpc('hy_articles_list'); } catch { articles = null; }
  try { automation = await rpc('hy_automation'); } catch { automation = null; }
  try { topics = await rpc('hy_topics_list'); weekly = await rpc('hy_weekly'); plan = await rpc('hy_plan'); } catch { topics = null; weekly = null; plan = null; }
  try { transcripts = await rpc('hy_transcripts_list'); } catch { transcripts = null; }
  try { newsletters = await rpc('hy_newsletters_list'); } catch { newsletters = null; }
  try { channels = await rpc('hy_channels_list'); strategyReport = await rpc('hy_strategy_report'); referrals = await rpc('hy_referrals'); } catch { channels = null; strategyReport = null; referrals = null; }
  stats(); due(); calendar(); linkedin(); posts(); prospects(); interviews(); roundtables(); articleList(); switches(); weeklyList(); topicList(); transcriptList(); shareLinks(); newsletterList(); channelList();
}

function stats() {
  const s = data.summary, d = dash;
  const items = d
    ? [['Total prospects', d.prospects], ['New this week', d.new_week], ['Invitations sent', d.invited], ['Interested', d.interested], ['Roundtable registrations', d.registrations],
       ['Confirmed members', d.members], ['Roundtable attendance', d.attended], ['Interviews completed', d.interviews], ['Qualified testing opportunities', d.testing],
       ['Posts published', d.published], ['Social engagement', d.engagement], ['Post impressions', d.impressions], ['Roundtable rating', d.feedback ?? 'none yet'], ['Posts to approve', s.awaiting]]
    : [['Prospects', s.prospects], ['New this week', s.new_week], ['Invited', s.invited], ['Interested', s.interested],
       ['Applied', s.applied], ['Members', s.members], ['Ops Desk applications', s.applications], ['Posts published', s.published], ['Posts to approve', s.awaiting]];
  $('stats').replaceChildren(...items.map(([k, v]) => el('div', {}, el('dt', { textContent: k }), el('dd', { textContent: v }))));
}

function linkedin() {
  const l = data.linkedin, body = $('linkedin-body');
  if (l.connected) {
    const days = Math.ceil((Date.parse(l.expires_at) - Date.now()) / 86400000);
    body.replaceChildren(
      el('p', { textContent: days > 0 ? `Connected to page ${l.org_id}. The connection lasts ${days} more days; reconnect before then.` : 'The connection has expired. Reconnect to keep publishing.', className: days > 7 ? '' : 'warn' }),
      el('div', { className: 'actions' },
        el('button', { type: 'button', textContent: 'Reconnect LinkedIn', onclick: act(() => connect(l.org_id)) }),
        el('button', { type: 'button', className: 'quiet', textContent: 'Disconnect', onclick: act(async () => { await server({ action: 'disconnect' }); }) })));
  } else {
    const input = el('input', { placeholder: 'Page number, e.g. 5515715', inputMode: 'numeric', maxLength: 20 });
    body.replaceChildren(
      el('p', { className: 'muted', textContent: 'Not connected. Approved posts can be copied into LinkedIn by hand. To publish automatically, LinkedIn must first approve the app, then connect the Hitchyard page here. The page number is the number in the address of its admin page.' }),
      el('div', { className: 'actions' }, input,
        el('button', { type: 'button', textContent: 'Connect LinkedIn', onclick: act(() => connect(input.value)) })));
  }
}
async function connect(org) { const { url } = await server({ action: 'connect', org_id: org }); location.href = url; }

function postCard(p) {
  const card = el('div', { className: 'card' });
  const ta = el('textarea', { value: p.body, maxLength: 3000, hidden: true });
  const text = el('p', { textContent: p.body, style: 'white-space:pre-wrap' });
  const cat = el('select', {}, ...Object.entries(CATEGORIES).map(([k, v]) => el('option', { value: k, textContent: v, selected: k === p.category })));
  cat.hidden = true;
  const head = el('p', { className: 'muted' }, el('strong', { textContent: POST_STATUS[p.status] }),
    ` · ${CATEGORIES[p.category]}`,
    p.scheduled_at && p.status === 'approved' ? ` · publishes ${when(p.scheduled_at)}` : '',
    p.status === 'published' ? ` · ${when(p.published_at)} (${p.method === 'api' ? 'automatic' : 'by hand'})` : '');
  const buttons = el('div', { className: 'actions' });
  const add = (label, fn, quiet = true) => buttons.append(el('button', { type: 'button', textContent: label, className: quiet ? 'quiet' : '', onclick: act(fn) }));
  const edit = el('button', { type: 'button', className: 'quiet', textContent: 'Edit', onclick: () => { ta.hidden = cat.hidden = false; text.hidden = true; edit.hidden = true; saveEdit.hidden = false; } });
  const saveEdit = el('button', { type: 'button', textContent: 'Save changes', hidden: true,
    onclick: act(() => rpc('hy_save_post', { p_id: p.id, p_category: cat.value, p_body: ta.value })) });
  const time = el('input', { type: 'datetime-local', value: localInput(p.scheduled_at) });
  const copy = () => navigator.clipboard.writeText(p.body).then(() => say('Copied. Paste it into LinkedIn, then click "I posted it".'));
  const posted = async () => { const url = prompt('Paste the link to the LinkedIn post (optional):') ?? null; if (url === null) return; await rpc('hy_post_action', { p_id: p.id, p_action: 'mark_published', p_url: url }); };

  if (p.status === 'draft') {
    buttons.append(edit, saveEdit);
    add('Approve and publish when I schedule it', () => rpc('hy_post_action', { p_id: p.id, p_action: 'approve' }), false);
    add('Reject', () => rpc('hy_post_action', { p_id: p.id, p_action: 'reject' }));
    add('Copy text', copy); add('I posted it', posted);
  } else if (p.status === 'approved') {
    buttons.append(edit, saveEdit);
    buttons.append(time);
    add('Schedule', () => { if (!time.value) throw new Error('Pick a date and time first.'); return rpc('hy_post_action', { p_id: p.id, p_action: 'schedule', p_when: new Date(time.value).toISOString() }); }, false);
    add('Publish now', async () => { const r = await server({ action: 'publish_now', id: p.id }); say(r.state === 'published' ? 'Published to LinkedIn.' : r.state === 'retry' ? 'LinkedIn had a temporary problem. It will retry automatically.' : 'LinkedIn refused it. See the reason on the post.'); });
    add('Copy text', copy); add('I posted it', posted);
    add('Back to draft', () => rpc('hy_post_action', { p_id: p.id, p_action: 'unapprove' }));
  } else if (p.status === 'publishing') {
    buttons.append(el('span', { className: 'muted', textContent: 'If this stays here, check LinkedIn first: it may already be posted.' }));
    add('Retry', () => rpc('hy_post_action', { p_id: p.id, p_action: 'retry' })); add('I posted it', posted);
  } else if (p.status === 'failed') {
    add('Retry', () => rpc('hy_post_action', { p_id: p.id, p_action: 'retry' }), false);
    add('Copy text', copy); add('I posted it', posted);
    add('Back to draft', () => rpc('hy_post_action', { p_id: p.id, p_action: 'unapprove' }) || rpc('hy_save_post', { p_id: p.id, p_category: p.category, p_body: p.body }));
  }
  card.append(head, cat, text, ta, buttons);
  if (p.status === 'published') {
    const n = (k) => el('input', { type: 'number', min: 0, value: p[k] || 0, style: 'width:6em' });
    const im = n('impressions'), re = n('reactions'), co = n('comments'), sh = n('shares');
    card.append(el('div', { className: 'actions' }, el('span', { className: 'muted', textContent: 'Engagement from LinkedIn:' }),
      el('label', {}, 'Views ', im), el('label', {}, 'Reactions ', re), el('label', {}, 'Comments ', co), el('label', {}, 'Shares ', sh),
      el('button', { type: 'button', className: 'quiet', textContent: 'Save numbers', onclick: act(() => rpc('hy_post_engagement', { p_id: p.id, p_impressions: +im.value || 0, p_reactions: +re.value || 0, p_comments: +co.value || 0, p_shares: +sh.value || 0 })) })));
  }
  if (p.last_error && ['failed', 'approved'].includes(p.status)) card.append(el('p', { className: 'warn', textContent: `${p.status === 'approved' ? 'Last try failed, will retry' : 'Could not publish'}: ${p.last_error}` }));
  if (p.linkedin_url) card.append(el('p', {}, el('a', { href: p.linkedin_url, textContent: 'View on LinkedIn', target: '_blank', rel: 'noopener' })));
  return card;
}
function posts() {
  $('posts').replaceChildren(...(data.posts.length ? data.posts.map(postCard) : [el('p', { className: 'muted', textContent: 'No posts yet.' })]));
}

const SIZES = { unknown: 'Unknown', solo: 'Just them', '2-5': '2 to 5 people', '6-20': '6 to 20', '21-50': '21 to 50', '50+': 'More than 50' };
const PRIORITY = { 1: 'High', 2: 'Medium', 3: 'Low' };
const COMMUNITY = { none: 'Not registered', registered: 'Registered', confirmed: 'Confirmed', attended: 'Attended' };
const DISCOVERY = { none: 'No interview', scheduled: 'Interview scheduled', completed: 'Interviewed' };
const PINTEREST = { unknown: 'Not discussed', yes: 'Would test', maybe: 'Maybe', no: 'No' };
const opts = (map, cur) => Object.entries(map).map(([k, v]) => el('option', { value: k, textContent: v, selected: String(k) === String(cur) }));

// A suggested priority from what the brief asks for: active independent brokers and small brokerage owners who run operations.
export function fit(p) {
  let n = 0;
  if (/owner|founder|president|principal|ceo|broker|operations|ops|manager|director/i.test(p.title || '')) n++;
  if (['solo', '2-5', '6-20'].includes(p.business_size)) n++;
  if (/broker|freight|logistics|3pl/i.test(`${p.industry || ''} ${p.company || ''}`)) n++;
  return n >= 3 ? 1 : n === 2 ? 2 : 3;
}

function prospectRow(p) {
  const f = (k, props = {}) => el('input', { value: p[k] || '', ...props });
  const name = f('name', { maxLength: 80 }), company = f('company', { maxLength: 100 }), title = f('title', { maxLength: 80 }), industry = f('industry', { maxLength: 60 });
  const li = f('linkedin_url', { maxLength: 200, placeholder: 'LinkedIn link' }), email = f('email', { maxLength: 120, type: 'email', placeholder: 'Email' });
  const status = el('select', {}, ...opts(STATUSES, p.status)), size = el('select', {}, ...opts(SIZES, p.business_size));
  const priority = el('select', {}, ...opts(PRIORITY, p.priority)), pint = el('select', {}, ...opts(PINTEREST, p.product_interest));
  const qualified = el('input', { type: 'checkbox', checked: p.qualified });
  const follow = el('input', { type: 'date', value: p.follow_up || '' }), last = el('input', { type: 'date', value: p.last_contact || '' });
  const notes = el('textarea', { value: p.notes || '', maxLength: 1000, placeholder: 'Notes', style: 'min-height:56px' });
  const postSel = el('select', {}, el('option', { value: '', textContent: 'Not from a post' }),
    ...data.posts.filter((x) => x.status === 'published').map((x) => el('option', { value: x.id, textContent: x.body.slice(0, 40), selected: x.id === p.post_id })));
  const save = act(() => rpc('hy_save_prospect', { p: { id: p.id, name: name.value, company: company.value, title: title.value, linkedin_url: li.value,
    email: email.value, status: status.value, qualified: qualified.checked, post_id: postSel.value || null, notes: notes.value, industry: industry.value,
    business_size: size.value, priority: +priority.value, product_interest: pint.value, last_contact: last.value || null, follow_up: follow.value || null } }));
  const overdue = p.follow_up && p.follow_up <= new Date().toISOString().slice(0, 10) && !['member', 'not_interested'].includes(p.status);
  const suggested = fit(p), mine = (discovery?.interviews || []).filter((i) => i.prospect_id === p.id);
  const history = el('div', { className: 'muted' }, 'Loading history...');
  const logKind = el('select', {}, el('option', { value: 'note', textContent: 'Note' }), el('option', { value: 'email', textContent: 'Emailed them' }), el('option', { value: 'call', textContent: 'Talked with them' }));
  const logText = el('input', { maxLength: 500, placeholder: 'What happened?' });
  const loadHistory = async () => {
    try {
      const rows = await rpc('hy_prospect_history', { p_id: p.id });
      history.replaceChildren(...(rows.length ? rows.map((r) => el('p', {}, el('span', { className: 'muted', textContent: `${when(r.at)} · ${r.kind}: ` }), r.note)) : ['No activity yet.']));
    } catch (e) { history.textContent = e.message; }
  };
  const row = el('details', { className: 'panel' },
    el('summary', {}, el('strong', { textContent: p.name }), ` ${[p.company, p.title].filter(Boolean).join(', ')} · ${STATUSES[p.status]} · ${PRIORITY[p.priority]} priority`,
      p.qualified ? el('span', { className: 'tag', textContent: ' qualified' }) : '', overdue ? el('span', { className: 'tag high', textContent: ' follow up due' }) : ''),
    el('div', { className: 'form' },
      el('label', {}, 'Name', name), el('label', {}, 'Company', company), el('label', {}, 'Title', title), el('label', {}, 'Industry', industry), el('label', {}, 'Business size', size),
      el('label', {}, 'LinkedIn link', li), el('label', {}, 'Email', email), el('label', {}, 'Contact status', status),
      el('label', {}, 'Priority', priority), el('p', { className: 'muted', textContent: `Suggested priority from title, size and industry: ${PRIORITY[suggested]}` }),
      el('label', { className: 'check' }, qualified, ' Qualified (active independent broker with operations responsibility)'),
      el('label', {}, 'Product interest', pint), el('label', {}, 'Last interaction', last), el('label', {}, 'Follow up on', follow),
      el('label', {}, 'Came from post', postSel), el('label', {}, 'Notes', notes),
      el('p', { className: 'muted', textContent: `Community: ${COMMUNITY[p.community_status]} · Customer discovery: ${DISCOVERY[p.discovery_status]}${p.application_id ? ' · Applied to the Ops Desk' : ''}${mine.length ? ` · ${mine.length} interview${mine.length === 1 ? '' : 's'} linked` : ''}` }),
      el('div', { className: 'actions' }, el('button', { type: 'button', textContent: 'Save', onclick: save }),
        li.value ? el('a', { href: li.value, textContent: 'Open LinkedIn', target: '_blank', rel: 'noopener' }) : '',
        el('button', { type: 'button', className: 'quiet', textContent: 'Delete', onclick: act(async () => { if (confirm(`Delete ${p.name}?`)) await rpc('hy_delete_prospect', { p_id: p.id }); }) })),
      el('h3', { textContent: 'Activity' }),
      el('div', { className: 'actions' }, logKind, logText, el('button', { type: 'button', className: 'quiet', textContent: 'Add', onclick: async () => {
        try { await rpc('hy_log_activity', { p_prospect: p.id, p_kind: logKind.value, p_note: logText.value }); logText.value = ''; await loadHistory(); } catch (e) { say(e.message); } } })),
      history));
  row.addEventListener('toggle', () => { if (row.open && !row.dataset.loaded) { row.dataset.loaded = '1'; loadHistory(); } });
  return row;
}
function visibleProspects() {
  const q = $('f-search').value.trim().toLowerCase(), st = $('f-status').value, pr = $('f-priority').value, show = $('f-show').value, today = new Date().toISOString().slice(0, 10);
  const ids = new Set((discovery?.interviews || []).map((i) => i.prospect_id).filter(Boolean));
  const list = data.prospects.filter((p) =>
    (!q || [p.name, p.company, p.email, p.title, p.industry].join(' ').toLowerCase().includes(q)) && (!st || p.status === st) && (!pr || String(p.priority) === pr) &&
    (!show || (show === 'qualified' && p.qualified) || (show === 'due' && p.follow_up && p.follow_up <= today && !['member', 'not_interested'].includes(p.status)) ||
      (show === 'registered' && ['registered', 'confirmed', 'attended'].includes(p.community_status)) || (show === 'interviewed' && (ids.has(p.id) || p.discovery_status === 'completed'))));
  const sort = $('f-sort').value;
  const by = { priority: (a, b) => a.priority - b.priority || (a.follow_up || '9').localeCompare(b.follow_up || '9'), follow_up: (a, b) => (a.follow_up || '9').localeCompare(b.follow_up || '9'),
    recent: (a, b) => b.id - a.id, name: (a, b) => a.name.localeCompare(b.name) };
  return list.sort(by[sort] || by.priority);
}
function prospects() {
  if (!$('f-status').options[1]) $('f-status').append(...Object.entries(STATUSES).map(([k, v]) => el('option', { value: k, textContent: v })));
  const list = visibleProspects();
  $('count').textContent = `${list.length} of ${data.prospects.length} shown`;
  $('prospects').replaceChildren(...(list.length ? list.slice(0, 150).map(prospectRow) : [el('p', { className: 'muted', textContent: data.prospects.length ? 'No one matches these filters.' : 'No one on the list yet.' })]));
}
for (const id of ['f-search', 'f-status', 'f-priority', 'f-show', 'f-sort']) $(id).addEventListener('input', () => { if (data) prospects(); });

export const csvEscape = (v) => { const s = String(v ?? ''); return /[",\n\r]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s; };
$('export').onclick = () => {
  const cols = ['name', 'company', 'title', 'linkedin_url', 'email', 'industry', 'business_size', 'priority', 'qualified', 'status', 'last_contact', 'follow_up', 'community_status', 'discovery_status', 'product_interest', 'notes'];
  const csv = [cols.join(','), ...visibleProspects().map((p) => cols.map((c) => csvEscape(p[c])).join(','))].join('\n');
  const a = el('a', { href: URL.createObjectURL(new Blob([csv], { type: 'text/csv' })), download: 'hitchyard-prospects.csv' }); a.click(); URL.revokeObjectURL(a.href);
};

// ---- CSV ----
export function parseCsv(text) {
  const rows = []; let row = [], cell = '', q = false;
  for (let i = 0; i < text.length; i++) {
    const ch = text[i];
    if (q) { if (ch === '"' && text[i + 1] === '"') { cell += '"'; i++; } else if (ch === '"') q = false; else cell += ch; }
    else if (ch === '"') q = true;
    else if (ch === ',') { row.push(cell); cell = ''; }
    else if (ch === '\n' || ch === '\r') { if (ch === '\r' && text[i + 1] === '\n') i++; row.push(cell); rows.push(row); row = []; cell = ''; }
    else cell += ch;
  }
  if (cell || row.length) { row.push(cell); rows.push(row); }
  return rows.filter((r) => r.some((c) => c.trim()));
}
export function csvToProspects(text) {
  const [head, ...rows] = parseCsv(text);
  const idx = (...names) => head.findIndex((h) => names.includes(h.trim().toLowerCase()));
  const col = { name: idx('name', 'full name'), first: idx('first name', 'firstname'), last: idx('last name', 'lastname'), company: idx('company', 'organization'),
    title: idx('title', 'job title', 'position'), li: idx('linkedin', 'linkedin_url', 'linkedin url', 'profile url'), email: idx('email', 'email address'), industry: idx('industry'), size: idx('size', 'business size', 'business_size') };
  const at = (r, i) => (i >= 0 ? (r[i] || '').trim() : '');
  return rows.map((r) => ({ name: at(r, col.name) || `${at(r, col.first)} ${at(r, col.last)}`.trim(), company: at(r, col.company), title: at(r, col.title),
    linkedin_url: at(r, col.li), email: at(r, col.email), industry: at(r, col.industry), business_size: ['solo', '2-5', '6-20', '21-50', '50+'].includes(at(r, col.size)) ? at(r, col.size) : 'unknown' }));
}

// ---- events ----
$('new-post').onsubmit = (e) => { e.preventDefault(); const f = e.target; act(async () => { await rpc('hy_save_post', { p_id: null, p_category: f.category.value, p_body: f.body.value }); f.reset(); })(); };
$('new-prospect').onsubmit = (e) => { e.preventDefault(); const f = e.target; act(async () => {
  await rpc('hy_save_prospect', { p: { name: f.name.value, company: f.company.value, title: f.title.value, linkedin_url: f.linkedin_url.value, email: f.email.value, industry: f.industry.value, business_size: f.business_size.value } }); f.reset(); })(); };
$('csv').onchange = (e) => act(async () => {
  const file = e.target.files[0]; if (!file) return;
  const out = await rpc('hy_import_prospects', { p_rows: csvToProspects(await file.text()) });
  say(`Added ${out.added}. Skipped ${out.skipped} (duplicates or missing names).`); e.target.value = '';
})();
$('sign-in').onsubmit = async (e) => {
  e.preventDefault(); const f = e.target;
  try { await auth.signIn(f.email.value, f.password.value); await load(); } catch (err) { say(/Not allowed/.test(err.message) ? 'This page is for the Hitchyard owner.' : err.message); await auth.signOut(); }
};
$('sign-out').onclick = async () => { await auth.signOut(); location.reload(); };

const result = new URLSearchParams(location.search).get('linkedin');
if (result) {
  history.replaceState(null, '', '/growth');
  say({ connected: 'LinkedIn connected. Approved, scheduled posts will now publish automatically.', declined: 'LinkedIn access was not approved.', failed: 'LinkedIn did not accept the connection. Check that the app is approved for the Community Management API and that you are an admin of the page.', unavailable: 'LinkedIn is not set up yet in Vercel.' }[result] || '');
}
if (auth.signedIn()) { $('sign-in').hidden = true; load().catch((e) => { say(/Not allowed/.test(e.message) ? 'This page is for the Hitchyard owner.' : e.message); $('sign-in').hidden = false; $('app').hidden = true; }); }

// ---- follow-ups and customer discovery ----
function due() {
  const today = new Date().toISOString().slice(0, 10), items = [];
  for (const p of data.prospects) if (p.follow_up && p.follow_up <= today && !['member', 'not_interested'].includes(p.status)) items.push([p.follow_up, `${p.name}${p.company ? `, ${p.company}` : ''} (${STATUSES[p.status]})`, p.notes]);
  for (const i of discovery?.interviews || []) if (i.follow_up && i.follow_up <= today) items.push([i.follow_up, `Interview: ${i.who}${i.company ? `, ${i.company}` : ''}`, i.follow_up_note]);
  for (const c of channels || []) if (c.follow_up && c.follow_up <= today && !['done', 'declined', 'parked'].includes(c.status)) items.push([c.follow_up, `${STRATEGIES[c.strategy]}: ${c.name}`, c.next_action]);
  items.sort();
  $('due').hidden = !items.length;
  $('due-list').replaceChildren(...items.map(([d, t, n]) => el('p', {}, el('strong', { textContent: t }), ` · due ${d}`, n ? el('span', { className: 'muted', textContent: ` · ${n}` }) : '')));
}

function interviews() {
  if (!discovery) { $('discovery-note').textContent = 'Customer discovery needs one more database update. It will appear here once it is added.'; $('problems').replaceChildren(); $('interviews').replaceChildren(); return; }
  const s = discovery.summary;
  $('interview-prospect').replaceChildren(el('option', { value: '', textContent: 'Not on the list' }), ...data.prospects.map((p) => el('option', { value: p.id, textContent: `${p.name}${p.company ? `, ${p.company}` : ''}` })));
  $('discovery-note').textContent = `${s.interviews} interviews · ${s.want_to_test} would test a solution · ${s.maybe} maybe. Community membership is not product interest; record it here per interview.`;
  $('problems').replaceChildren(...(discovery.problems.length
    ? [el('h3', { textContent: 'Problems that keep coming up' }), ...discovery.problems.map((p) => el('p', {}, el('strong', { textContent: PROBLEMS[p.problem] }), ` · ${p.interviews} interview${p.interviews === 1 ? '' : 's'}, ${p.often} daily or weekly`))]
    : []));
  $('interviews').replaceChildren(...discovery.interviews.map((i) => {
    const interest = el('select', {}, ...Object.entries(INTEREST).map(([k, v]) => el('option', { value: k, textContent: v, selected: k === i.test_interest })));
    const follow = el('input', { type: 'date', value: i.follow_up || '' }), note = el('input', { value: i.follow_up_note || '', maxLength: 500 });
    const notes = el('textarea', { value: i.notes || '', maxLength: 2000, style: 'min-height:56px' });
    const save = act(() => rpc('hy_save_interview', { p: { ...i, test_interest: interest.value, follow_up: follow.value || null, follow_up_note: note.value, notes: notes.value } }));
    const line = (k, v) => v ? el('p', {}, el('strong', { textContent: `${k}: ` }), v) : '';
    return el('details', { className: 'panel' },
      el('summary', {}, el('strong', { textContent: i.who }), ` ${i.company || ''} · ${i.interviewed_on} · ${INTEREST[i.test_interest]}`),
      line('Company', i.company_profile), line('Problems', i.problems.map((p) => PROBLEMS[p]).join(', ')), line('How often', i.frequency),
      line('Handles it today', i.current_solutions), line('Cost', i.impact), line('Software and process', i.software),
      el('div', { className: 'form' }, el('label', {}, 'Would they test a solution?', interest), el('label', {}, 'Follow up on', follow),
        el('label', {}, 'Follow-up needed', note), el('label', {}, 'Notes', notes),
        el('div', { className: 'actions' }, el('button', { type: 'button', textContent: 'Save', onclick: save }),
          el('button', { type: 'button', className: 'quiet', textContent: 'Delete', onclick: act(async () => { if (confirm(`Delete the interview with ${i.who}?`)) await rpc('hy_delete_interview', { p_id: i.id }); }) }))));
  }));
}
const boxes = $('problem-boxes');
for (const [k, v] of Object.entries(PROBLEMS)) boxes.append(el('label', { className: 'check' }, el('input', { type: 'checkbox', value: k }), ` ${v}`));
$('new-interview').onsubmit = (e) => { e.preventDefault(); const f = e.target; act(async () => {
  await rpc('hy_save_interview', { p: { who: f.who.value, company: f.company.value, prospect_id: f.prospect_id.value || null, company_profile: f.company_profile.value, interviewed_on: f.interviewed_on.value || null,
    problems: [...boxes.querySelectorAll('input:checked')].map((x) => x.value), frequency: f.frequency.value, current_solutions: f.current_solutions.value,
    impact: f.impact.value, software: f.software.value, test_interest: f.test_interest.value, follow_up: f.follow_up.value || null,
    follow_up_note: f.follow_up_note.value, notes: f.notes.value } });
  f.reset(); })(); };

// Posts by day: what is scheduled ahead, what went out in the last two weeks, and what has no date yet.
function calendar() {
  const day = (t) => new Date(t).toLocaleDateString(undefined, { weekday: 'short', month: 'short', day: 'numeric' });
  const time = (t) => new Date(t).toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' });
  const from = Date.now() - 14 * 864e5, groups = new Map(), loose = [];
  for (const p of data.posts) {
    const t = p.status === 'published' ? p.published_at : p.scheduled_at;
    if (p.status === 'rejected') continue;
    if (!t) { if (p.status !== 'published') loose.push(p); continue; }
    if (Date.parse(t) < from) continue;
    const k = new Date(t).toDateString(); if (!groups.has(k)) groups.set(k, []); groups.get(k).push([t, p]);
  }
  const line = (t, p) => el('p', {}, el('strong', { textContent: `${time(t)} ` }), `${p.status} · ${p.category}: `, el('span', { className: 'muted', textContent: String(p.body).slice(0, 90) }));
  const days = [...groups.values()].sort((a, b) => Date.parse(a[0][0]) - Date.parse(b[0][0]));
  $('calendar').replaceChildren(
    ...(days.length ? days.map((d) => el('div', {}, el('h3', { textContent: day(d[0][0]) }), ...d.sort((a, b) => Date.parse(a[0]) - Date.parse(b[0])).map(([t, p]) => line(t, p))))
      : [el('p', { className: 'muted', textContent: 'Nothing scheduled yet. Approve a post and give it a date.' })]),
    ...(loose.length ? [el('h3', { textContent: 'No date yet' }), ...loose.map((p) => el('p', {}, `${p.status} · ${p.category}: `, el('span', { className: 'muted', textContent: String(p.body).slice(0, 90) })))] : []));
}

// ---- roundtables ----
const REG = { registered: 'Registered', confirmed: 'Confirmed', attended: 'Attended', no_show: 'No show', cancelled: 'Cancelled' };
function roundtables() {
  if (!rounds) { $('roundtables').replaceChildren(el('p', { className: 'muted', textContent: 'Roundtables need one more database update. They will appear here once it is added.' })); return; }
  $('roundtables').replaceChildren(...(rounds.length ? rounds.map((r) => {
    const regs = r.registrations, rated = regs.filter((g) => g.rating);
    return el('details', { className: 'panel', open: r.status === 'scheduled' },
      el('summary', {}, el('strong', { textContent: r.title }), ` · ${when(r.starts_at)} · ${r.status} · ${regs.length} registered · ${regs.filter((g) => g.status === 'attended').length} attended`,
        rated.length ? ` · rating ${(rated.reduce((s, g) => s + g.rating, 0) / rated.length).toFixed(1)}` : ''),
      r.link ? el('p', {}, el('a', { href: r.link, textContent: 'Join link', target: '_blank', rel: 'noopener' })) : '',
      ...regs.map((g) => {
        const sel = el('select', { onchange: act(() => rpc('hy_set_registration', { p_id: g.id, p_status: sel.value })) }, ...opts(REG, g.status));
        return el('p', {}, el('strong', { textContent: g.name }), ` ${g.email} `, sel, g.rating ? ` · ${g.rating}/5${g.feedback ? `: ${g.feedback}` : ''}` : '');
      }),
      el('div', { className: 'actions' },
        r.status === 'scheduled' ? el('button', { type: 'button', className: 'quiet', textContent: 'Make promotion posts', onclick: act(async () => { const n = await rpc('hy_roundtable_posts', { p_id: r.id }); say(`Made ${n} LinkedIn draft${n === 1 ? '' : 's'}. Approve them in Posts.`); }) }) : '',
        r.status === 'scheduled' ? el('button', { type: 'button', textContent: 'Mark meeting done (sends thank-yous)', onclick: act(() => rpc('hy_save_roundtable', { p: { id: r.id, title: r.title, starts_at: r.starts_at, link: r.link, notes: r.notes, status: 'done' } })) }) : '',
        r.status === 'scheduled' ? el('button', { type: 'button', className: 'quiet', textContent: 'Cancel it', onclick: act(() => rpc('hy_save_roundtable', { p: { id: r.id, title: r.title, starts_at: r.starts_at, link: r.link, notes: r.notes, status: 'cancelled' } })) }) : '',
        el('button', { type: 'button', className: 'quiet', textContent: 'Delete', onclick: act(async () => { if (confirm(`Delete ${r.title} and its registrations?`)) await rpc('hy_delete_roundtable', { p_id: r.id }); }) })));
  }) : [el('p', { className: 'muted', textContent: 'No roundtable scheduled. Schedule one so the registration page has a date.' })]));
}
$('new-roundtable').onsubmit = (e) => { e.preventDefault(); const f = e.target; act(async () => {
  await rpc('hy_save_roundtable', { p: { title: f.title.value, starts_at: new Date(f.starts_at.value).toISOString(), link: f.link.value } }); f.reset(); })(); };

// ---- articles ----
function articleList() {
  if (!articles) { $('articles').replaceChildren(el('p', { className: 'muted', textContent: 'Articles need one more database update. They will appear here once it is added.' })); return; }
  $('articles').replaceChildren(...(articles.length ? articles.map((a) => {
    const title = el('input', { value: a.title, maxLength: 120 }), summary = el('input', { value: a.summary || '', maxLength: 300 });
    const body = el('textarea', { value: a.body, maxLength: 20000, style: 'min-height:200px' });
    const save = act(() => rpc('hy_save_article', { p: { id: a.id, slug: a.slug, title: title.value, summary: summary.value, body: body.value } }));
    return el('details', { className: 'panel' },
      el('summary', {}, el('strong', { textContent: a.title }), ` · ${a.status === 'published' ? 'published' : 'draft'} · ${a.posts} post${a.posts === 1 ? '' : 's'} drafted`),
      a.status === 'published' ? el('p', {}, el('a', { href: `/blog/${a.slug}`, textContent: `hitchyard.com/blog/${a.slug}`, target: '_blank', rel: 'noopener' })) : '',
      el('div', { className: 'form' }, el('label', {}, 'Title', title), el('label', {}, 'Summary', summary), el('label', {}, 'Article', body),
        el('div', { className: 'actions' }, el('button', { type: 'button', className: a.status === 'published' ? 'quiet' : '', textContent: 'Save', onclick: save }),
          a.status === 'draft' ? el('button', { type: 'button', textContent: 'Publish and draft LinkedIn posts', onclick: act(async () => { const n = await rpc('hy_publish_article', { p_id: a.id }); say(`Published. ${n} LinkedIn draft${n === 1 ? '' : 's'} are waiting in Posts.`); }) }) : '')));
  }) : [el('p', { className: 'muted', textContent: 'No articles yet.' })]));
}
$('new-article').onsubmit = (e) => { e.preventDefault(); const f = e.target; act(async () => { await rpc('hy_save_article', { p: { title: f.title.value, summary: f.summary.value, body: f.body.value } }); f.reset(); })(); };
$('approve-all').onclick = act(async () => { const n = await rpc('hy_approve_all'); say(n ? `Approved and scheduled ${n} post${n === 1 ? '' : 's'}. They publish on their own.` : 'No drafts to approve.'); });

// ---- automatic email switches ----
const SWITCHES = { pitches: 'Pitch emails to opportunities that have an email address (one to one, weekdays, 3 a day, one follow-up)', newsletter: 'New-article emails and newsletters to subscribers', confirmation: 'Registration confirmation email', reminder: 'Reminder the day before the roundtable', followup: 'Thank-you and feedback email after the meeting', digest: 'Daily email to me with follow-ups that are due' };
function switches() {
  $('automation-panel').hidden = !automation;
  if (!automation) return;
  $('automation').replaceChildren(...Object.entries(SWITCHES).map(([k, label]) => {
    const box = el('input', { type: 'checkbox', checked: automation[k], onchange: act(() => rpc('hy_set_automation', { p_key: k, p_on: box.checked })) });
    return el('label', { className: 'check' }, box, ` ${label}`);
  }));
  const af = $('address-form');
  af.elements.address.value = automation.address || '';
  af.onsubmit = act(async (e) => { e.preventDefault(); await rpc('hy_set_address', { p_text: af.elements.address.value }); });
  $('subscriber-count').textContent = `${automation.subscribers ?? 0} active subscribers.${automation.address ? '' : ' Add the mailing address above before anything is sent.'}`;
}

// ---- weekly routine, plan and opportunity queue ----
const ROUTINE = { find: 'Find and connect with potential customers', talk: 'Have meaningful conversations', learn: 'Learn about real business problems', follow: 'Follow up and build relationships', share: 'Share something useful', opportunity: 'Identify opportunities to test or sell a solution' };
const KINDS = { problem: 'Operational problem', question: 'Question that keeps coming up', opportunity: 'Product opportunity', insight: 'Industry insight', content: 'Post or article idea', roundtable: 'Roundtable topic' };
const TOPIC_STATUS = { new: 'New', researching: 'Researching', validating: 'Validating', testing: 'Testing', addressed: 'Addressed', parked: 'Parked' };
const DAYS = { mon: 'Monday', tue: 'Tuesday', wed: 'Wednesday', thu: 'Thursday', fri: 'Friday' };
const REVIEW = ['I had meaningful customer conversations', 'I noticed repeated problems', 'I completed my follow-ups', 'I shared something useful', 'A problem may be ready for a deeper look or a test', 'I know what to continue, change or stop'];

function weeklyList() {
  $('weekly-panel').hidden = !weekly;
  if (!weekly) return;
  $('weekly-progress').textContent = `${weekly.length} of ${Object.keys(ROUTINE).length} done this week. It starts fresh every Monday.`;
  $('weekly').replaceChildren(...Object.entries(ROUTINE).map(([k, label]) => {
    const box = el('input', { type: 'checkbox', checked: weekly.includes(k), onchange: act(() => rpc('hy_set_weekly', { p_step: k, p_done: box.checked })) });
    return el('label', { className: 'check' }, box, ` ${label}`);
  }));
  $('weekly-reset').onclick = act(() => rpc('hy_reset_weekly'));
  const f = $('plan'), cur = plan?.current || {};
  const set = (n, v) => { f.elements[n].value = v ?? ''; };
  set('goal', cur.goal); set('bottleneck', cur.bottleneck); set('target_date', cur.target_date); set('result', cur.result);
  [0, 1, 2].forEach((i) => set(`i${i}`, cur.ingredients?.[i]));
  Object.keys(DAYS).forEach((d) => set(`d_${d}`, cur.daily?.[d]));
  $('review-checks').replaceChildren(...REVIEW.map((label, i) => {
    const box = el('input', { type: 'checkbox', name: `r${i}`, checked: !!cur.review?.[i] });
    return el('label', { className: 'check' }, box, ` ${label}`);
  }));
  f.onsubmit = act(async (e) => {
    e.preventDefault();
    const g = (n) => f.elements[n].value.trim();
    await rpc('hy_save_plan', { p: {
      goal: g('goal'), bottleneck: g('bottleneck'), target_date: g('target_date'), result: g('result'),
      ingredients: [g('i0'), g('i1'), g('i2')],
      daily: Object.fromEntries(Object.keys(DAYS).map((d) => [d, g(`d_${d}`)])),
      review: REVIEW.map((_, i) => f.elements[`r${i}`].checked) } });
  });
  $('carry').onclick = act(() => rpc('hy_carry_forward'));
  const prev = plan?.previous;
  $('previous-plan').textContent = prev ? `Last week's goal: ${prev.goal || 'none set'}. ${prev.result ? `Result: ${prev.result}` : 'No result recorded.'}` : '';
}

function topicList() {
  $('topics-panel').hidden = !topics;
  if (!topics) return;
  const form = $('new-topic');
  form.elements.kind.replaceChildren(...Object.entries(KINDS).map(([k, v]) => el('option', { value: k }, v)));
  form.onsubmit = act(async (e) => {
    e.preventDefault();
    const f = new FormData(form);
    await rpc('hy_save_topic', { p: Object.fromEntries(['kind', 'title', 'angle', 'impact', 'workaround', 'next_action'].map((k) => [k, f.get(k)])) });
    form.reset();
  });
  $('topics').replaceChildren(...topics.map((t) => {
    const field = (name, label) => el('label', {}, `${label} `, el('input', { name, value: t[name] || '', maxLength: 500 }));
    const f = el('form', { className: 'form' },
      el('label', {}, 'Type ', el('select', { name: 'kind' }, ...Object.entries(KINDS).map(([k, v]) => el('option', { value: k, selected: k === t.kind }, v)))),
      field('title', 'What was said'), field('angle', 'Details'), field('impact', 'How often and how much'),
      field('workaround', 'What they do today'), field('next_action', 'Next step'),
      el('label', {}, 'Status ', el('select', { name: 'status' }, ...Object.entries(TOPIC_STATUS).map(([k, v]) => el('option', { value: k, selected: k === t.status }, v)))),
      el('button', {}, 'Save'),
      el('button', { type: 'button', className: 'secondary', onclick: act(() => rpc('hy_delete_topic', { p_id: t.id })) }, 'Remove'));
    f.onsubmit = act(async (e) => {
      e.preventDefault();
      await rpc('hy_save_topic', { p: { id: t.id, ...Object.fromEntries(new FormData(f)) } });
    });
    return el('details', {}, el('summary', {}, `${KINDS[t.kind]}: ${t.title} (${TOPIC_STATUS[t.status]}, heard ${t.mentions} ${t.mentions === 1 ? 'time' : 'times'})`), f,
      el('button', { type: 'button', onclick: act(() => rpc('hy_topic_heard', { p_id: t.id })) }, 'I heard this again'));
  }));
}

function transcriptList() {
  $('transcripts-panel').hidden = !transcripts;
  if (!transcripts) return;
  const form = $('new-transcript');
  form.elements.roundtable_id.replaceChildren(el('option', { value: '' }, 'None'),
    ...(rounds || []).map((r) => el('option', { value: r.id }, `${r.title}, ${when(r.starts_at)}`)));
  form.onsubmit = act(async (e) => {
    e.preventDefault();
    const f = new FormData(form);
    await rpc('hy_save_transcript', { p: Object.fromEntries(['title', 'held_on', 'roundtable_id', 'body'].map((k) => [k, f.get(k)])) });
    form.reset();
  });
  $('transcripts').replaceChildren(...transcripts.map((t) => {
    const done = t.status === 'processed';
    return el('div', { className: 'row' },
      el('span', {}, `${t.title}, ${t.held_on}: ${t.words} words, ${t.entries} entries in the list, ${done ? 'processed' : 'waiting to be processed'}`),
      el('button', { type: 'button', onclick: act(() => rpc('hy_set_transcript', { p_id: t.id, p_status: done ? 'new' : 'processed' })) }, done ? 'Mark not processed' : 'Mark processed'),
      el('button', { type: 'button', onclick: act(() => rpc('hy_delete_transcript', { p_id: t.id })) }, 'Delete'));
  }));
}

const SHARE = { 'LinkedIn post': 'linkedin-post', 'Direct message': 'dm', 'Email': 'email', 'Introduction from someone': 'referral', 'Article': 'blog' };
function shareLinks() {
  $('share-links').replaceChildren(...Object.entries(SHARE).map(([label, ref]) => {
    const url = `https://hitchyard.com/roundtable?ref=${ref}`;
    const b = el('button', { type: 'button', onclick: async () => { try { await navigator.clipboard.writeText(url); b.textContent = 'Copied'; } catch { b.textContent = 'Select and copy'; } } }, 'Copy');
    return el('div', { className: 'row' }, el('span', {}, `${label}: ${url}`), b);
  }));
}

// ---- the six Get Clients Now strategies, one list ----
const STRATEGIES = { direct: 'Direct contact and follow-up', networking: 'Networking and referrals', speaking: 'Public speaking', publicity: 'Writing and publicity', events: 'Promotional events', advertising: 'Advertising' };
const STRATEGY_HINT = {
  direct: 'People go in Prospects below. Add an item here only for a group or a campaign, such as a list you are working through.',
  networking: 'Associations, referral partners and the people who can introduce you. Record who introduced whom.',
  speaking: 'Podcasts, webinars, association meetings and conference sessions that take guests or speakers.',
  publicity: 'Publications, newsletters and editors that take guest articles or interviews. Your own blog is under Articles.',
  events: 'Events you attend or sponsor. Your own roundtables are under Roundtables below.',
  advertising: 'Sponsorships and ads. Put the price in Cost so each channel shows what it cost per sign-up.',
};
const CH_STATUS = { idea: 'Idea', researching: 'Researching', contacted: 'Contacted', in_talks: 'In talks', booked: 'Booked', done: 'Done', declined: 'Declined', parked: 'Parked' };
const money = (n) => `$${Number(n || 0).toFixed(2).replace(/\.00$/, '')}`;
function channelList() {
  $('channels-panel').hidden = !channels;
  if (!channels) return;
  $('strategy-report').replaceChildren(...strategyReport.map((r) => el('div', { className: 'row' },
    el('strong', { textContent: STRATEGIES[r.strategy] }),
    el('span', { className: 'muted', textContent: ` · ${r.items} listed, ${r.moving} moving, ${r.done} booked or done, ${r.due} due, ${money(r.cost)} spent, ${r.signups} ${r.signups === 1 ? 'sign-up' : 'sign-ups'}` }),
    el('button', { type: 'button', className: 'quiet', onclick: () => { strategyPick = r.strategy; channelList(); } }, 'Open'))));
  $('referrals').replaceChildren(...(referrals?.length ? [el('p', { className: 'muted', textContent: 'People who brought others in through their personal link:' }),
    ...referrals.map((r) => el('div', { className: 'row' }, el('strong', { textContent: r.name }), el('span', { className: 'muted', textContent: ` · ${r.signups} ${r.signups === 1 ? 'sign-up' : 'sign-ups'}` })))] : []));
  const pick = $('channel-strategy');
  pick.replaceChildren(...Object.entries(STRATEGIES).map(([k, v]) => el('option', { value: k, selected: k === strategyPick }, v)));
  pick.onchange = () => { strategyPick = pick.value; channelList(); };
  $('channel-hint').textContent = STRATEGY_HINT[strategyPick];
  const form = $('new-channel');
  form.onsubmit = act(async (e) => {
    e.preventDefault();
    const f = new FormData(form);
    await rpc('hy_channel_save', { p: { strategy: strategyPick, ...Object.fromEntries(['name', 'organization', 'email', 'url', 'next_action', 'follow_up'].map((k) => [k, f.get(k)])) } });
    form.reset();
  });
  $('channels').replaceChildren(...channels.filter((c) => c.strategy === strategyPick).map((c) => {
    const text = (name, label, max = 300) => el('label', {}, `${label} `, el('input', { name, value: c[name] || '', maxLength: max }));
    const link = `https://hitchyard.com/roundtable?ref=${c.ref}`;
    const copy = el('button', { type: 'button', className: 'quiet', onclick: async () => { try { await navigator.clipboard.writeText(link); copy.textContent = 'Copied'; } catch { copy.textContent = 'Select and copy'; } } }, 'Copy link');
    const f = el('form', { className: 'form' },
      text('name', 'Name', 120), text('organization', 'Organization or host', 120), text('contact', 'Contact', 160), text('email', 'Email for the pitch', 120), text('url', 'Link to their page'),
      el('label', {}, 'Status ', el('select', { name: 'status' }, ...Object.entries(CH_STATUS).map(([k, v]) => el('option', { value: k, selected: k === c.status }, v)))),
      el('label', {}, 'Cost ', el('input', { name: 'cost', type: 'number', min: '0', step: '0.01', value: c.cost })),
      text('next_action', 'Next step'),
      el('label', {}, 'Follow up on ', el('input', { name: 'follow_up', type: 'date', value: c.follow_up || '' })),
      el('label', {}, 'Event date ', el('input', { name: 'event_date', type: 'date', value: c.event_date || '' })),
      text('result', 'Result', 500), text('notes', 'Notes', 1000),
      el('button', {}, 'Save'),
      el('button', { type: 'button', className: 'secondary', onclick: act(() => rpc('hy_channel_delete', { p_id: c.id })) }, 'Remove'));
    f.onsubmit = act(async (e) => {
      e.preventDefault();
      await rpc('hy_channel_save', { p: { id: c.id, ...Object.fromEntries(new FormData(f)) } });
    });
    const sent = (iso) => new Date(iso).toLocaleDateString('en-US', { month: 'short', day: 'numeric' });
    const pitch = !c.pitch ? '' : el('details', {}, el('summary', {}, c.pitch_sent_at
        ? `Pitch sent ${sent(c.pitch_sent_at)}${c.pitch_followup_at ? `, follow-up ${sent(c.pitch_followup_at)}` : ''}`
        : c.email ? 'Pitch ready: it goes out on its own once pitch emails are on' : 'Pitch ready: add an email address to send it'),
      el('p', { className: 'muted', textContent: `Subject: ${c.pitch.subject}` }), el('pre', { textContent: c.pitch.body }));
    const when_ = c.event_date ? `, ${c.event_date}` : '';
    return el('details', {}, el('summary', {}, `${c.name} (${CH_STATUS[c.status]}${when_}${c.follow_up ? `, follow up ${c.follow_up}` : ''}, ${c.signups} ${c.signups === 1 ? 'sign-up' : 'sign-ups'})`),
      c.source === 'research' ? el('p', { className: 'muted', textContent: 'From public research. Check the details before relying on them.' }) : '',
      c.url ? el('p', {}, el('a', { href: c.url, target: '_blank', rel: 'noopener noreferrer', textContent: c.url })) : '',
      el('p', { className: 'muted', textContent: `Tracking link: ${link}` }), copy, pitch, f);
  }));
}

function newsletterList() {
  $('newsletter-panel').hidden = !newsletters;
  if (!newsletters) return;
  const form = $('new-newsletter');
  form.onsubmit = act(async (e) => {
    e.preventDefault();
    const f = new FormData(form);
    await rpc('hy_save_newsletter', { p: { subject: f.get('subject'), body: f.get('body') } });
    form.reset();
  });
  $('recap-start').onclick = () => {
    const month = new Date().toLocaleString('en-US', { month: 'long' });
    const items = (articles || []).filter((a) => a.status === 'published').slice(0, 5).map((a) => `- ${a.title}: https://hitchyard.com/blog/${a.slug}`).join('\n');
    const next = (rounds || []).find((r) => r.status === 'scheduled');
    form.elements.subject.value = `The Broker Ops Desk: ${month} recap`;
    form.elements.body.value = `What we talked about\n(Write 3 to 5 sentences on the roundtable topic and the workarounds people shared. No names unless they said yes.)\n\nNew on the blog\n${items || '(No new articles.)'}\n\nMember spotlight\n(Optional. Only with the person's permission.)\n\nNext roundtable\n${next ? `${next.title}, ${when(next.starts_at)}${next.link ? '' : ''}. Save a seat: https://hitchyard.com/roundtable?ref=email` : '(Date to come.)'}\n\nOne question for you\n(What is the problem that cost you the most time this month? Reply to this email.)`;
  };
  $('newsletters').replaceChildren(...newsletters.map((n) => {
    const status = n.status === 'draft' ? 'draft' : n.status === 'queued' ? `sending (${n.delivered} delivered)` : `sent to ${n.delivered}`;
    const buttons = n.status === 'draft' ? [
      el('button', { type: 'button', onclick: act(() => rpc('hy_newsletter_action', { p_id: n.id, p_action: 'test' })) }, 'Email me a test'),
      el('button', { type: 'button', onclick: act(async () => { if (confirm('Send this to every subscriber? This cannot be undone.')) await rpc('hy_newsletter_action', { p_id: n.id, p_action: 'send' }); }) }, 'Send to subscribers'),
      el('button', { type: 'button', onclick: act(() => rpc('hy_newsletter_action', { p_id: n.id, p_action: 'delete' })) }, 'Delete')] : [];
    return el('details', {}, el('summary', {}, `${n.subject} (${status}${n.test_requested ? ', test requested' : ''})`),
      el('pre', { className: 'muted', style: 'white-space:pre-wrap' }, n.body), ...buttons);
  }));
}
