// Public blog: articles are written on the Growth page and read here. Pages are rendered on the server so search
// engines and AI assistants can read them. Only published articles are ever returned (see hy_public_articles).
const SITE = 'https://hitchyard.com';
const URL_DB = (env) => env.SUPABASE_URL || 'https://sdhwpzwbwtpkrfrcqxlw.supabase.co';
const KEY = (env) => env.SUPABASE_ANON_KEY || 'sb_publishable__KZfPSQoMoen5PtPF1pRxQ_hg2LbzFF';

export const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const inline = (s) => esc(s).replace(/\*\*(.+?)\*\*/g, '<strong>$1</strong>');

// Small, safe format: "## Heading", "- list item", blank line between paragraphs. Everything else is plain text.
export function render(body) {
  return String(body).split(/\n{2,}/).map((block) => {
    const b = block.trim();
    if (!b) return '';
    if (b.startsWith('## ')) {
      const [head, ...rest] = b.split('\n');
      return `<h2>${inline(head.slice(3))}</h2>${rest.length ? render(rest.join('\n')) : ''}`;
    }
    const lines = b.split('\n');
    if (lines.every((l) => l.startsWith('- '))) return `<ul>${lines.map((l) => `<li>${inline(l.slice(2))}</li>`).join('')}</ul>`;
    return `<p>${lines.map(inline).join('<br>')}</p>`;
  }).join('\n');
}

const page = ({ title, description, path, body, extra = '' }) => `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${esc(title)}</title>
<meta name="description" content="${esc(description)}">
<link rel="canonical" href="${SITE}${path}">
<meta property="og:type" content="article">
<meta property="og:title" content="${esc(title)}">
<meta property="og:description" content="${esc(description)}">
<meta property="og:url" content="${SITE}${path}">
<meta property="og:image" content="${SITE}/assets/og.png">
<link rel="icon" href="/assets/favicon.svg" type="image/svg+xml">
<link rel="alternate" type="application/rss+xml" title="The Broker Ops Desk" href="/blog/feed.xml">
<meta name="theme-color" content="#253746">
${extra}
<link rel="stylesheet" href="/css/styles.css">
</head>
<body>
<header class="top">
  <p class="brand"><a href="/"><img src="/assets/logo.svg" alt="" width="28" height="32">Hitchyard</a></p>
  <div class="account"><a class="navlink" href="/">Ops Desk</a><a class="navlink" href="/blog">Blog</a><a class="navlink" href="/pilot">Exception Manager</a></div>
</header>
<main class="lp article">
${body}
<p class="muted foot"><a href="/privacy">Privacy</a></p>
</main>
<script type="module" src="/js/analytics.js"></script>
<script type="module" src="/js/subscribe.js"></script>
</body>
</html>`;

async function rpc(env, send, fn, args = {}) {
  const res = await send(`${URL_DB(env)}/rest/v1/rpc/${fn}`, { method: 'POST',
    headers: { apikey: KEY(env), Authorization: `Bearer ${KEY(env)}`, 'Content-Type': 'application/json' }, body: JSON.stringify(args) });
  if (!res.ok) throw new Error(`${fn} failed (${res.status})`);
  return res.json();
}
const html = (text, status = 200) => new Response(text, { status, headers: { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'public, s-maxage=300, stale-while-revalidate=3600' } });
const day = (iso) => new Date(iso).toLocaleDateString('en-US', { year: 'numeric', month: 'long', day: 'numeric', timeZone: 'UTC' });

const sub = `<form id="subscribe" class="panel signup-card"><h2>Get new articles by email</h2><p class="muted">One short email when we publish. Unsubscribe any time.</p><label>Email <input name="email" type="email" required maxlength="120" autocomplete="email"></label><label class="trap" aria-hidden="true">Website <input name="website" tabindex="-1" autocomplete="off"></label><button>Subscribe</button><p id="subscribe-note" role="status"></p></form>`;
const cta = sub + `<div class="panel signup-card"><h2>Join the Freight Ops Roundtable</h2><p>A free monthly 45-minute conversation for independent freight brokers about one real operational problem at a time.</p><p><a class="cta" href="/roundtable?ref=blog">Save my seat</a></p></div>`;

// RSS feed of published articles (summaries only), so readers, aggregators and newsletters can pick up new posts by themselves.
export const feed = (list) => `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:atom="http://www.w3.org/2005/Atom"><channel>
<title>The Broker Ops Desk</title><link>${SITE}/blog</link><description>Practical fixes for independent freight brokers.</description><language>en-us</language>
<atom:link href="${SITE}/blog/feed.xml" rel="self" type="application/rss+xml"/>
${list.map((a) => `<item><title>${esc(a.title)}</title><link>${SITE}/blog/${esc(a.slug)}</link><guid isPermaLink="true">${SITE}/blog/${esc(a.slug)}</guid><pubDate>${new Date(a.published_at).toUTCString()}</pubDate><description>${esc(a.summary)}</description></item>`).join('\n')}
</channel></rss>
`;

// Calendar file for the next roundtable (no join link: that is sent to people who register). Calendars and event listings can subscribe to it.
export function calendar(next) {
  const stamp = (d) => new Date(d).toISOString().replace(/[-:]|\.\d{3}/g, '');
  const lines = ['BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//Hitchyard//The Broker Ops Desk//EN', 'CALSCALE:GREGORIAN', 'METHOD:PUBLISH', 'X-WR-CALNAME:Freight Ops Roundtable'];
  if (next?.starts_at) {
    const start = new Date(next.starts_at);
    lines.push('BEGIN:VEVENT', `UID:roundtable-${stamp(start)}@hitchyard.com`, `DTSTAMP:${stamp(Date.now())}`, `DTSTART:${stamp(start)}`, `DTEND:${stamp(start.getTime() + 45 * 60000)}`,
      `SUMMARY:${String(next.title || 'Freight Ops Roundtable').replace(/[,;\\]/g, ' ')}`,
      'DESCRIPTION:A free 45-minute conversation for independent freight brokers about one real operational problem. Register at ' + SITE + '/roundtable',
      `URL:${SITE}/roundtable`, 'LOCATION:Online (the join link is emailed when you register)', 'END:VEVENT');
  }
  lines.push('END:VCALENDAR');
  return lines.join('\r\n') + '\r\n';
}

export async function handle(request, env, send = fetch) {
  const u = new URL(request.url), slug = u.searchParams.get('slug') || '';
  try {
    if (u.searchParams.has('feed')) return new Response(feed(await rpc(env, send, 'hy_public_articles')), { headers: { 'Content-Type': 'application/rss+xml; charset=utf-8', 'Cache-Control': 'public, s-maxage=600' } });
    if (u.searchParams.has('ics')) return new Response(calendar(await rpc(env, send, 'hy_next_roundtable')), { headers: { 'Content-Type': 'text/calendar; charset=utf-8', 'Content-Disposition': 'inline; filename="freight-ops-roundtable.ics"', 'Cache-Control': 'public, s-maxage=300' } });
    if (u.searchParams.has('sitemap')) {
      const list = await rpc(env, send, 'hy_public_articles');
      const urls = [`${SITE}/blog`, ...list.map((a) => `${SITE}/blog/${a.slug}`)];
      return new Response(`<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n${urls.map((x) => `  <url><loc>${esc(x)}</loc></url>`).join('\n')}\n</urlset>\n`,
        { headers: { 'Content-Type': 'application/xml', 'Cache-Control': 'public, s-maxage=600' } });
    }
    if (!slug) {
      const list = await rpc(env, send, 'hy_public_articles');
      const items = list.length ? list.map((a) => `<div class="tile"><h3><a href="/blog/${esc(a.slug)}">${esc(a.title)}</a></h3><p>${esc(a.summary)}</p><p class="muted">${day(a.published_at)}</p></div>`).join('') : '<p class="muted">The first articles are coming soon.</p>';
      return html(page({ title: 'Freight Broker Operations Blog | Hitchyard', description: 'Practical fixes for independent freight brokers: missing PODs, carrier fall-offs, detention disputes and more.', path: '/blog',
        body: `<div class="hero"><h1>The Broker Ops Desk blog</h1><p class="lead">Practical fixes for independent freight brokers.</p></div><div class="tiles">${items}</div>${cta}` }));
    }
    if (!/^[a-z0-9]+(-[a-z0-9]+)*$/.test(slug) || slug.length > 80) return html(page({ title: 'Not found | Hitchyard', description: 'Page not found.', path: '/blog', body: '<div class="hero"><h1>Not found</h1><p class="lead"><a href="/blog">Back to the blog</a></p></div>' }), 404);
    const a = await rpc(env, send, 'hy_public_article', { p_slug: slug });
    if (!a) return html(page({ title: 'Not found | Hitchyard', description: 'Page not found.', path: '/blog', body: '<div class="hero"><h1>Not found</h1><p class="lead"><a href="/blog">Back to the blog</a></p></div>' }), 404);
    const ld = `<script type="application/ld+json">${JSON.stringify({ '@context': 'https://schema.org', '@type': 'Article', headline: a.title, description: a.summary, datePublished: a.published_at,
      mainEntityOfPage: `${SITE}/blog/${a.slug}`, publisher: { '@type': 'Organization', name: 'Hitchyard', url: SITE } }).replace(/</g, '\\u003c')}</script>`;
    return html(page({ title: `${a.title} | Hitchyard`, description: a.summary || a.title, path: `/blog/${a.slug}`, extra: ld,
      body: `<article><h1>${esc(a.title)}</h1><p class="muted">${day(a.published_at)} · The Broker Ops Desk</p>${render(a.body)}</article>${cta}` }));
  } catch (e) { console.error(e.message); return html(page({ title: 'Hitchyard', description: 'Please try again.', path: '/blog', body: '<div class="hero"><h1>Please try again</h1></div>' }), 500); }
}
