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

## Run it

1. Apply the file in `supabase/migrations/` to the Supabase project named in `js/app.js`
   (SQL editor, or `supabase db push`). It only creates objects prefixed `hy_`.
2. Serve the folder, for example `python3 -m http.server`, or deploy it to Vercel as a static site.

## Add a team member

1. In Supabase, Authentication, Users, "Add user": enter their email and a password, with auto-confirm on.
2. In the SQL editor: `select public.hy_add_member('person@broker.com', 'Broker name', 'Their name');`

People with the same team name see the same loads. An account on no team is asked for company details and gets its own.

## Sign-ups

People create their own account and get an empty pilot workspace at once. Sign-ups and full-access
sign-ups are listed in the `hy_requests` table (Supabase, Table Editor). No notification is sent and no
payment is taken in the app. A pilot ending does not lock anyone out. For instant access, "Confirm email"
must be off under Supabase, Authentication, Sign In / Providers, Email.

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
- Teammates are added by hand (see "Add a team member"). There are no roles, and no
  password reset until an email sender is connected. 
- The audit log is append-only through the app; a database administrator can still alter it.
- Nothing is emailed or written to a TMS. Approval records the decision only.
