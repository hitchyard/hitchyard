import test from 'node:test';
import assert from 'node:assert/strict';
import { handle, render, esc } from '../api/_blog.mjs';

const art = { slug: 'stop-chasing-pods', title: 'Stop <Chasing> PODs', summary: 'A routine.', body: 'Intro **bold**.\n\n## Step one\nDo this.\n\n- a\n- b', published_at: '2027-01-05T12:00:00Z' };
const send = (map) => async (u) => { for (const [k, v] of Object.entries(map)) if (u.includes(k)) return Response.json(v); return Response.json(null); };
const get = (path, s) => handle(new Request('https://hitchyard.com' + path), {}, s);

test('render escapes HTML and supports headings, lists and bold', () => {
  const h = render('Hi <script>x</script> **b**\n\n## Head\nBody\n\n- one\n- two');
  assert.ok(!h.includes('<script>')); assert.match(h, /<strong>b<\/strong>/); assert.match(h, /<h2>Head<\/h2><p>Body<\/p>/); assert.match(h, /<ul><li>one<\/li><li>two<\/li><\/ul>/);
});
test('an article page has a title, canonical link, structured data and the roundtable call to action', async () => {
  const res = await get('/blog?slug=stop-chasing-pods', send({ hy_public_article: art }));
  const t = await res.text();
  assert.equal(res.status, 200); assert.match(t, /<title>Stop &lt;Chasing&gt; PODs \| Hitchyard<\/title>/);
  assert.match(t, /rel="canonical" href="https:\/\/hitchyard.com\/blog\/stop-chasing-pods"/); assert.match(t, /application\/ld\+json/); assert.match(t, /href="\/roundtable\?ref=blog"/);
  assert.ok(!t.includes('<Chasing>'));
});
test('an unknown or unpublished article is a 404, and bad slugs never reach the database', async () => {
  assert.equal((await get('/blog?slug=nope', send({ hy_public_article: null }))).status, 404);
  let called = false;
  const res = await get('/blog?slug=..%2Fadmin', async () => { called = true; return Response.json(null); });
  assert.equal(res.status, 404); assert.equal(called, false);
});
test('the blog home lists published articles and the sitemap lists their addresses', async () => {
  const s = send({ hy_public_articles: [art] });
  assert.match(await (await get('/blog', s)).text(), /href="\/blog\/stop-chasing-pods"/);
  const xml = await (await get('/blog?sitemap=1', s)).text();
  assert.match(xml, /<loc>https:\/\/hitchyard.com\/blog\/stop-chasing-pods<\/loc>/);
});
test('a database failure shows a friendly 500 page', async () => {
  const res = await get('/blog', async () => new Response('x', { status: 500 }));
  assert.equal(res.status, 500);
});
test('esc handles quotes', () => assert.equal(esc(`"'&`), '&quot;&#39;&amp;'));
