# Tests (paths assume the machine they were written on; adjust the /home/claude/... paths)
- sql/: `rebuild.sh` builds a scratch Postgres DB with a Supabase-style stub and applies ALL_IN_ONE.sql; run `psql -f flow*.sql`; `node audit.js` cross-checks every table/column/rpc the code uses.
- ui/: esbuild bundles the real app with React Native stubbed to DOM; `run.js` (apps), `admin_test.js` and `admin_auth_test.js` (admin) run in headless Chromium.
- functions/: `build_fn.sh` then `node fn_test.mjs` runs the Edge Functions against a fake Supabase and fake DPO.
