# Hitchyard

Prototype of an operations exception manager for regional freight brokers and carriers.
It runs one flow end to end on made-up data: receive documents, extract fields, find
missing documents, delays and mismatches, compare them with the load's requirements,
recommend a fix, wait for a person to approve or reject it, and keep an audit log.

## What is here

- `index.html`, `css/`, `js/app.js`: the one-page demo (no build step)
- `supabase/migrations/`: tables, extraction, rule checks, approval and audit log
- `js/read.mjs`, `js/fields.mjs`: read a PDF or photo in the browser (no API key, no upload) and pick out the fields
- `vendor/`: self-hosted PDF.js and Tesseract.js, with their licenses
- `vercel.json`: security headers

## Run it

1. Apply the file in `supabase/migrations/` to the Supabase project named in `js/app.js`
   (SQL editor, or `supabase db push`). It only creates objects prefixed `hy_`.
2. Serve the folder, for example `python3 -m http.server`, or deploy it to Vercel as a static site.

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
- There are no user accounts. Each browser gets a private demo session, and the approver
  name is typed, not verified. Add sign-in and roles before any pilot.
- The audit log is append-only through the app; a database administrator can still alter it.
- Nothing is emailed or written to a TMS. Approval records the decision only.
