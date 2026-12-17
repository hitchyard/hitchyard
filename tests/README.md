# Tests

- `node --test tests/billing.test.mjs`: signature checking, plan lookup, webhook and checkout guards. No setup.
- `tests/billing.sql`: the billing rules in the database (allowance, authorization, duplicates, invoices,
  permissions). It needs a scratch Postgres with every file in `supabase/migrations` applied and a stand-in
  `auth` schema providing `auth.users`, `auth.uid()` (reading `request.jwt.claim.sub`) and the `anon`,
  `authenticated` and `service_role` roles. Run `psql -v ON_ERROR_STOP=1 -f tests/billing.sql`; it rolls back
  and prints `billing tests passed`. Never run it against the live database.

- `node --test tests/*.test.mjs`: billing, LinkedIn, follow-up digest, roundtable mail and blog rendering. No setup.
- `tests/growth.sql`, `discovery.sql`, `followups.sql`, `crm.sql`, `content.sql`, `switches.sql`, `topics.sql`, `planner.sql`, `transcripts.sql`, `stale.sql`, `newsletter.sql`: database rules for the
  growth engine, run the same way as `billing.sql` against a scratch database (each prints `... tests passed`).
