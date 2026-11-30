# forvex-kit

Shared code for the public forvex-apps line: ForvexCore (Swift), the forvex-apps core
migrations, the connector contract and the forvex.json schema. See README.md.

- **Core migrations live only here.** Apps never alter `core`. A new migration is a new file
  in `supabase/migrations` with a later timestamp; never edit one that Paul has applied.
- `bash scripts/test-migrations.sh` must pass (it starts a local Postgres; as root, run it as
  the postgres user). Add a check to `supabase/tests/` (`10_core_behaviour.sql`, or a new numbered file for a new area) for every rule you add.
- No business or HomeVestors data, no secrets, no project keys in this repo.
- Every FK to `auth.users`, `core.users` or `core.workspaces` says CASCADE or SET NULL.
- Functions callable by people check the caller in the body; internal ones are revoked from
  PUBLIC. Billing, usage and AI writes are service role only.
- ForvexCore here and in reecosystem-core may diverge. Don't sync them.
- Tags are ForvexCore versions only.
