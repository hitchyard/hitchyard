// Turns plain message text into a simple styled HTML email. The plain text is still sent as the fallback.
const esc = (s) => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
const link = (s) => esc(s).replace(/(https?:\/\/[^\s<]+)/g, (u) => `<a href="${u}" style="color:#0b57d0;text-decoration:underline">${u}</a>`);
const FONT = "-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif";

function blocks(text) {
  return String(text).trim().split(/\n{2,}/).map((b) => {
    const lines = b.split('\n');
    if (/^## /.test(b)) return `<h2 style="font-size:20px;line-height:1.3;margin:28px 0 8px;color:#111">${link(b.replace(/^## /, ''))}</h2>`;
    if (lines.every((l) => /^- /.test(l))) return `<ul style="margin:0 0 16px;padding-left:20px">${lines.map((l) => `<li style="margin:0 0 6px">${link(l.slice(2))}</li>`).join('')}</ul>`;
    return `<p style="margin:0 0 16px">${lines.map(link).join('<br>')}</p>`;
  }).join('');
}

// body: message text. address: saved address lines. unsubscribe: URL or null (test copy).
export function htmlEmail({ body, address, unsubscribe, note }) {
  const lines = String(address || '').split(/\r?\n/).map((x) => x.trim()).filter(Boolean);
  const small = `font-size:12px;line-height:1.6;color:#6b6b6b`;
  return `<!doctype html><html><body style="margin:0;padding:0;background:#f5f5f7"><div style="max-width:600px;margin:0 auto;padding:32px 20px;font-family:${FONT}">
<div style="font-size:13px;font-weight:600;letter-spacing:.08em;text-transform:uppercase;color:#111;margin:0 0 24px">The Broker Ops Desk</div>
<div style="background:#fff;border-radius:12px;padding:28px;font-size:16px;line-height:1.6;color:#1d1d1f">${blocks(body)}</div>
<div style="padding:20px 4px 0;${small}"><div style="font-weight:600;color:#111">The Broker Ops Desk</div>${lines.map((l) => `<div>${esc(l)}</div>`).join('')}${(note || []).map((l) => `<div>${esc(l)}</div>`).join('')}<div style="margin-top:8px">${unsubscribe ? `<a href="${esc(unsubscribe)}" style="color:#6b6b6b;text-decoration:underline">Unsubscribe</a>` : (note ? '' : '(Test copy: real emails include an unsubscribe link.)')}</div></div>
</div></body></html>`;
}

// For member emails written as plain text that end with "The Broker Ops Desk" and a reply line.
export function htmlFromText(text) {
  const mark = '\nThe Broker Ops Desk\n';
  const i = String(text).lastIndexOf(mark);
  if (i < 0) return null;
  const note = text.slice(i + mark.length).split('\n').map((x) => x.trim()).filter(Boolean);
  return htmlEmail({ body: text.slice(0, i), address: '', unsubscribe: null, note });
}
