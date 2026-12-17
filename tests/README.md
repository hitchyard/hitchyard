# Tests

- `node --test tests/billing.test.mjs`: signature checking, plan lookup, webhook and checkout guards. No setup.
- `tests/billing.sql`: the billing rules in the database (allowance, authorization, duplicates, invoices,
  permissions). It needs a scratch Postgres with every file in `supabase/migrations` applied and a stand-in
  `auth` schema providing `auth.users`, `auth.uid()` (reading `request.jwt.claim.sub`) and the `anon`,
  `authenticated` and `service_role` roles. Run `psql -v ON_ERROR_STOP=1 -f tests/billing.sql`; it rolls back
  and prints `billing tests passed`. Never run it against the live database.
