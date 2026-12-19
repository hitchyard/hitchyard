# Hitchyard

Prototype of an operations exception manager for regional freight brokers and carriers.
It runs one flow end to end on made-up data: receive documents, extract fields, find
missing documents, delays and mismatches, compare them with the load's requirements,
recommend a fix, wait for a person to approve or reject it, and keep an audit log.

## What is here

- `index.html`, `css/`, `js/app.js`: the one-page app (no build step)
- `supabase/migrations/`: tables, extraction, rule checks, approval and audit log
- `js/read.mjs`, `js/fields.mjs`: read a PDF or photo in the browser (no API key, no upload) and pick out the fields
- `vendor/`: self-hosted PDF.js and Tesseract.js, with their licenses
- `vercel.json`: security headers

## Growth engine (owner only, `/growth`)

- `/` Broker Ops Desk, `/pilot` Exception Manager, `/roundtable` registration, `/blog` articles, `/feedback` post-meeting form
- `growth.html`, `js/growth.js`: dashboard, prospect CRM (CSV import/export, history), customer discovery interviews,
  roundtables and registrations, article editor, LinkedIn post queue, automatic-email switches, weekly routine, article ideas
- `api/`: LinkedIn publishing and OAuth, roundtable mail and registration, daily follow-up digest, blog pages, billing, Stripe webhook
- Schedules: `pg_cron` calls `/api/linkedin` and `/api/roundtable-mail`; Vercel Cron calls `/api/linkedin` and `/api/followups` daily
- Environment variables are set in Vercel; none are committed. Every database change is a file in `supabase/migrations/`

## Growth System status (what is actually done)

**Completed and tested:** the seven-step method on `/growth`; weekly checklist (six activities, progress count, resets each Monday, manual clear);
weekly plan (goal, three success ingredients, bottleneck, target date, Monday to Friday actions, review and result) with
"start from last week's plan"; topic and opportunity queue (six entry types, status, frequency/impact, workaround, next step; add, edit, remove);
call transcripts (pasted, stored privately, linked to a roundtable; queue entries can point back to them and count repeats with "I heard this again"); prospect CRM, discovery interviews, roundtable workflow, blog and LinkedIn queue (see above). All saved in the database, so they survive refreshes.
The queue and plan are written for the freight venture first; every table has a `venture` column for later ventures.
The application form's six challenge options match the Independent Freight Network brief exactly (`roundtable.html`; the page is at `/roundtable`, not `/network`).

**Six ways to reach people (Get Clients Now):** the six strategies are one tracker on `/growth`, not six systems. Direct contact is the Prospects list; networking and referrals, public speaking, writing and publicity, promotional events and advertising are items in "Six ways to reach people" (`hy_channels`), each with a status, follow-up date, cost, notes and its own link (`/roundtable?ref=CODE`). Application sign-ups that came through a link are credited to that channel, and the built-in links (`dm`, `email`, `referral`, `blog`, `linkedin-post`) count toward direct contact, networking and publicity. Follow-ups join the "Follow up today" list and the daily email. Your own roundtables are the promotional event; the blog, newsletter and LinkedIn posts are writing and publicity. A starting list of 16 opportunities came from public web research on 2026-12-18 (marked "From public research"; dates, rates and submission rules are unchecked and nothing has been contacted). Nothing in this tracker contacts anyone: no scraping, no automatic messages.

**Phase 4:** no separate Phase 4 specification exists in this repository, its history, or the supplied Growth System and Independent Freight Network
documents. The network brief has three phases (Website, Applications, Operations). Customer discovery and product testing are steps 3 and 5 of the
growth method and are implemented (interviews, test interest, qualified testing count).

**Email to subscribers:** people opt in with a checkbox on the roundtable form or the blog form. New articles are emailed to subscribers who joined before publication; newsletters are written on `/growth`, tested, then sent by one click. Each email has an unsubscribe link (served by `api/subscribe.mjs`; Vercel's free plan allows at most 12 functions in `api/`, and there are now exactly 12) and the mailing address saved on `/growth`; nothing sends without that address and the switch on.

**Recorded calls arrive by themselves:** Circleback (free plan, its bot joins the Google Meet call) sends the transcript to `https://hitchyard.com/api/receive-email?from=circleback` when a call is ready (handled in `api/_circleback.mjs`, no extra function). The signature is checked with `CIRCLEBACK_SIGNING_SECRET`, the transcript is saved privately (`hy_transcript_ingest`), repeats are ignored, and it is linked to the roundtable held that day. It then appears under Call transcripts on `/growth`. Circleback's documented payload is used (id, name, createdAt, transcript segments); it has not been tried with a real call yet. A Fathom receiver (`?from=fathom`, `FATHOM_WEBHOOK_SECRET`) is also in place but unused, because Fathom's cloud recording needed a work account.

**Outreach that runs by itself:** `/api/roundtable-mail` (every 15 minutes) also sends pitch emails and pings search engines (`api/_outreach.mjs`, rules in migration 20270107).
- Pitch emails: every item in the six-ways list with an email address gets one short one-to-one pitch (wording in `hy_pitch_text`, shown on `/growth`), plain text with the mailing address and a "reply no" line, weekdays 8 a.m. to 4 p.m. Mountain, 3 a day at most, then one follow-up a week later. Marking an item declined, parked or done stops it. Off until the "Pitch emails" switch on `/growth` is turned on, and it needs the mailing address.
- Referral links: everyone who registers for a roundtable gets a personal link (`/roundtable?ref=r-xxxxxxxx`) on the thank-you card and in the confirmation, reminder and thank-you emails. Sign-ups through it are credited to them and counted under Networking.
- Public roundtable: the page publishes Event data for search engines, an "Add to calendar" file (`/roundtable.ics`, also subscribable by event calendars) and an RSS feed of the blog (`/blog/feed.xml`).
- Search pings: each new article is announced once to search engines that support IndexNow (key file `<key>.txt` at the site root).

**Not automated:** turning a transcript into queue entries and an article draft. That is done on request in a Claude chat (no paid AI key, nothing goes live without approval). A self-hosted Dify/Groq step was not built because no such service is connected.

**Remaining work:** LinkedIn app approval (posts go out by copy and paste until then); Resend sending-domain verification for emails;
Stripe webhook; submitting the sitemaps to Google Search Console.
**Future enhancements:** a second-venture workspace switcher; reminder emails to individual prospects were deliberately left out (no mass messaging).

## Run it

1. Apply the file in `supabase/migrations/` to the Supabase project named in `js/app.js`
   (SQL editor, or `supabase db push`). It only creates objects prefixed `hy_`.
2. Serve the folder, for example `python3 -m http.server`, or deploy it to Vercel as a static site.

## Add a team member

1. In Supabase, Authentication, Users, "Add user": enter their email and a password, with auto-confirm on.
2. In the SQL editor: `select public.hy_add_member('person@broker.com', 'Broker name', 'Their name');`

People with the same team name see the same loads. An account on no team is asked for company details and gets its own.

## Sign-ups and teammates

People create their own account and get an empty pilot workspace at once. The owner sees sign-ups and
full-access sign-ups under "Sign-ups" in the app (`hy_members.is_owner`, set in the database). Members
add teammates with "Copy invite link"; anyone holding the link can join that team. No notification is
sent, no payment is taken, and a pilot ending does not lock anyone out. "Confirm email" must be off under
Supabase, Authentication, Sign In / Providers, Email.

## Rules checked

| Exception | Trigger |
|---|---|
| Missing BOL | Load is picked up, in transit or delivered with no bill of lading |
| Missing POD | Load is delivered with no proof of delivery |
| Unsigned POD | POD has no `Signed by` line |
| Late | ETA or arrival is more than 30 minutes past the appointment |
| Rate mismatch | Invoice amount differs from the rate confirmation |
| Weight mismatch | BOL weight differs from the rate confirmation by more than 2% |
| Wrong load | A document names a different load |
| No baseline | Rate or appointment cannot be read from a rate confirmation |

## Limits

- File reading handles clearly labelled, printed English documents (first 3 pages of a PDF). Handwriting
  and unusual layouts will miss fields, so a person checks them before saving. It has not been tested on
  real freight paperwork.
- There is no way to remove a member or replace an invite link from the app. There are no roles, and no
  password reset until an email sender is connected. 
- The audit log is append-only through the app; a database administrator can still alter it.
- Nothing is emailed or written to a TMS. Approval records the decision only.

## Email intake

Each team forwards paperwork to `<code>@in.hitchyard.com`. Resend receives it and calls
`api/receive-email.mjs` on Vercel (it checks Resend signature).
Files wait in `hy_inbox` until a member reads and files them, then the file is deleted.

Setup: in Resend, add `in.hitchyard.com` with receiving on (the root domain keeps Cloudflare Email Routing for replies to opsdesk@), and a webhook for `email.received`
pointing at `https://sdhwpzwbwtpkrfrcqxlw.supabase.co/functions/v1/receive-email`.
In Supabase, set the function secrets `RESEND_API_KEY` and `RESEND_WEBHOOK_SECRET`.

The receiver runs on Vercel at `https://hitchyard.com/api/receive-email`. Vercel environment variables:
`RESEND_API_KEY`, `RESEND_WEBHOOK_SECRET`, `SUPABASE_SERVICE_ROLE_KEY`. The Supabase copy of the function is unused.

## Billing (Stripe)

Subscriptions are sold through Stripe Checkout and managed in the Stripe customer portal. The app keeps
the usage ledger and enforces the monthly allowance; Stripe does all the charging.

- `supabase/migrations/20261223_hitchyard_billing.sql`: plan and subscription state on each team, the
  usage ledger (`hy_usage`, one row per reviewed exception, unique per exception), the allowance and
  authorization check inside `hy_decide`, and the server-only functions the webhook calls.
- `api/_billing.mjs`: the Stripe webhook (`/api/stripe-webhook`), Checkout and portal (`/api/billing`).
- Plans are found by product name and amount (Shipment Exception Desk $349, Multi-Workflow Exception Desk
  $899, High-Volume Exception Desk $1,799). No price ids are configured. If a product is renamed or repriced,
  update `CATALOG` in `api/_billing.mjs`.
- How an additional review is billed: reviews inside the plan's allowance are included. Past it, a review is
  refused unless the team has authorized additional reviews with a monthly dollar limit. Authorized reviews
  are recorded as pending. When Stripe creates the renewal invoice (it stays a draft for about an hour), the
  webhook adds one line to it, so the customer pays once a month. The Founding Partner Rate is the $349 price
  with a $100-off, 6-month coupon (`hitchyard-founding-6mo`, created on first use).

Settings (Vercel environment variables, all marked Sensitive): `STRIPE_SECRET_KEY` (a restricted key: write
Checkout Sessions, Customer portal, Invoice Items and Coupons; read Products, Prices, Customers, Invoices and
Subscriptions), `STRIPE_WEBHOOK_SECRET` (the endpoint's `whsec_` secret) and `SUPABASE_SERVICE_ROLE_KEY`.
Optional: `STRIPE_AUTOMATIC_TAX=1` (needs Stripe Tax set up), `STRIPE_TAX_CODE`, `SITE_URL`.

Stripe endpoint: `https://hitchyard.com/api/stripe-webhook`, snapshot payload, events `checkout.session.completed`,
`customer.subscription.created|updated|deleted`, `invoice.created|paid|payment_failed|voided|marked_uncollectible`.
In Stripe settings also turn on the customer portal, Smart Retries for failed payments, and "email customers
about failed payments".

Tests: `node --test tests/billing.test.mjs` (no setup needed) and `tests/billing.sql` (see `tests/README.md`).
