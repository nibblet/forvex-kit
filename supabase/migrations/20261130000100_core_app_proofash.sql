-- forvex-apps core: register Proof & Ash (bundle com.paulcobb.cellar).
--
-- Proof & Ash moves only its shared bourbon and cigar catalog onto forvex-apps (Paul,
-- 2026-11-30). Owners have no account: shelves, pours and photos stay on the phone and in
-- the owner's private iCloud, and purchases are StoreKit on the phone. So:
--   * self_serve is false. Nobody makes an account from Proof & Ash, and it never calls
--     core.start_workspace. The only people who sign in are catalog maintainers.
--   * No workspace tables. The catalog in the `proofash` schema is shared reference data,
--     read anonymously, written by maintainers.
--   * Account deletion uses the no-op plan and purge. The one person table,
--     proofash.maintainers, cascades with the login, and the catalog's person columns are
--     ON DELETE SET NULL.
-- The schema itself is an app migration in nibblet/cellar-ios (forvex-apps/supabase/migrations).

BEGIN;

INSERT INTO core.apps (key, name, bundle_ids, self_serve, internal, trial_tier, trial_days, ai_daily_cap_usd,
                       schemas, workspace_buckets, plan_fn, purge_fn)
VALUES ('proofash', 'Proof & Ash', '{com.paulcobb.cellar}', false, false, NULL, 0, NULL,
        '{proofash}', '{}', 'core.account_plan_none', 'core.account_purge_none')
ON CONFLICT (key) DO NOTHING;

COMMIT;
