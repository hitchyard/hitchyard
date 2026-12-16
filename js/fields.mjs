// Picks the fields the rules need out of the text of a freight document.
// Only clearly labelled values are taken; anything else is left for the person to type.
const LABELS = {
  rate_confirmation: ['Load', 'Rate', 'Weight', 'Delivery appointment'],
  bol: ['Load', 'Shipper', 'Weight'],
  check_in: ['Load', 'Status', 'ETA', 'Arrived', 'Note'],
  pod: ['Load', 'Signed by'],
  invoice: ['Load', 'Amount'],
};
const MONTHS = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
const pad = (n) => String(n).padStart(2, '0');

// "12/11/2026 2:00 PM", "Dec 11, 2026 14:00", "2026-12-11 1400" -> "2026-12-11 14:00"
export function dateTime(s) {
  let y, m, d, rest, x;
  if ((x = s.match(/\b(\d{4})-(\d{1,2})-(\d{1,2})/))) [, y, m, d] = x;
  else if ((x = s.match(/\b(\d{1,2})\/(\d{1,2})\/(\d{4}|\d{2})\b/))) [, m, d, y] = x;
  else if ((x = s.match(/\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.? +(\d{1,2}),? +(\d{4})/i))) {
    [, m, d, y] = x;
    m = MONTHS.indexOf(m.toLowerCase()) + 1;
  } else return null;
  rest = s.slice(x.index + x[0].length);
  const t = rest.match(/\b([01]?\d|2[0-3]):([0-5]\d)\s*([ap])?\.?(?:m\b)?/i)
    || rest.match(/\b([01]\d|2[0-3])([0-5]\d)\b/)
    || rest.match(/\b(1[0-2]|0?[1-9])()\s*([ap])\.?m\b/i);
  if (!t || +m > 12 || +d > 31) return null;
  let h = +t[1];
  if (t[3]) h = (h % 12) + (t[3].toLowerCase() === 'p' ? 12 : 0);
  return `${String(y).length === 2 ? `20${y}` : y}-${pad(m)}-${pad(d)} ${pad(h)}:${t[2] || '00'}`;
}

// A starting choice only; the person confirms it before filing.
export function guessType(s) {
  const t = s.toLowerCase().replace(/[_.-]+/g, ' ');
  if (/rate ?con|rate confirmation/.test(t)) return 'rate_confirmation';
  if (/\bpod\b|proof of delivery|delivery receipt/.test(t)) return 'pod';
  if (/\bbol\b|\bb\/l\b|bill of lading/.test(t)) return 'bol';
  if (/invoice/.test(t)) return 'invoice';
  return '';
}

// First line matching a label, trying the most specific label first.
function after(lines, labels, value) {
  for (const label of labels) {
    for (const line of lines) {
      const x = line.match(new RegExp(`\\b(?:${label})(?![a-z])\\s*[:#=\\-]?\\s*(.*)$`, 'i'));
      const v = x && value(x[1].trim());
      if (v) return v;
    }
  }
  return null;
}

const money = (s) => s.match(/^(?:\(?USD\)?\s*)?(\$\s*\d[\d,]*(?:\.\d\d)?|\d[\d,]*\.\d\d\b|\d{1,3}(?:,\d{3})+\b|\d{3,}\b)/i)?.[1].replace(/\s/g, '');
const weight = (s) => s.match(/^(?:\(?(?:lbs?|pounds)\)?\s*:?\s*)?(\d{1,3}(?:,\d{3})+|\d{2,6})(?:\.\d+)?\b(?!\s*(?:\/|kg))/i)?.[1];
const words = (s) => s.split(/\s{2,}|\s+(?=date\b|time\b|signature\b)/i)[0].replace(/_+/g, '').trim();
const name = (s) => { const v = words(s); return /^[a-z][a-z .,'-]{1,40}$/i.test(v) && !/^(date|time|signature|print)/i.test(v) ? v : null; };

export function fieldsFrom(text, docType, loadRef = '') {
  const lines = text.split(/\r?\n/).map((l) => l.trim()).filter(Boolean);
  const num = (s) => s.match(/^([A-Z]{0,6}[- ]?\d[A-Z0-9-]{1,18})\b/i)?.[1];
  const found = {
    Load: after(lines, ['load\\s*(?:confirmation\\s*)?(?:number|no\\.?|id|#)', 'load'], num)
      || (loadRef && text.toUpperCase().includes(loadRef.toUpperCase()) ? loadRef : null),
    Rate: after(lines, ['total\\s+(?:carrier\\s+)?(?:rate|pay|charges)', 'agreed\\s+(?:rate|amount)', 'carrier\\s+pay', 'all[- ]in\\s+rate', 'rate', 'line\\s*haul'], money),
    Amount: after(lines, ['(?:total\\s+)?amount\\s+due', 'balance\\s+due', 'total\\s+due', 'invoice\\s+total', 'total\\s+amount', '(?<!sub[- ]?)total', 'amount'], money),
    Weight: after(lines, ['(?:total|gross)\\s+weight', 'weight', 'wt\\.?'], weight)
      || text.match(/\b(\d{1,3},\d{3}|\d{4,6})\s*(?:lbs?|pounds)\b/i)?.[1],
    'Delivery appointment': after(lines, ['delivery\\s+(?:appointment|appt\\.?)', 'deliver(?:y)?\\s+(?:by|date(?:\\s*(?:/|and|&)\\s*time)?)', 'delivery'], dateTime),
    Shipper: after(lines, ['shipper(?:\\s+name)?', 'ship\\s+from'], (s) => words(s) || null),
    'Signed by': after(lines, ['signed\\s+by', 'received\\s+by', "(?:receiver|consignee)(?:'s)?\\s+(?:signature|name)", 'print(?:ed)?\\s+name'], name),
    Status: after(lines, ['status'], (s) => s || null),
    ETA: after(lines, ['eta'], dateTime),
    Arrived: after(lines, ['arrived(?:\\s+at)?', 'arrival(?:\\s+time)?'], dateTime),
    Note: after(lines, ['notes?'], (s) => s.slice(0, 200) || null),
  };
  const wanted = LABELS[docType];
  return {
    text: wanted.filter((k) => found[k]).map((k) => `${k}: ${found[k]}`).join('\n'),
    missing: wanted.filter((k) => !found[k] && !['Note', 'ETA', 'Arrived'].includes(k)),
  };
}
