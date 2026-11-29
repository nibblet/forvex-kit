-- forvex-apps core, part 6: the first apps, their App Store products and their free limits.
--
-- Data, not code: change a limit or add a product with a new migration (or by hand in an
-- emergency, then a migration to match). Paul's numbers from 2026-11-29 are examples:
--   Scan: always free. AI runs on the phone or on the person's own key.
--   Train: the first 10 sessions free, lifetime, counted per person.
--   Build: 1 AI estimate a month free, per workspace. Solo and Pro carry over today's REbuild
--          allowances (20 and 60 AI houses a month) as a starting point.
-- Bundle ids are today's: com.forvex.rescan, app.forvex.train, app.forvex.rebuild.
-- forVEX Deal has no bundle id yet.
--
-- Account deletion: Scan has no tables yet, so it registers the no-op plan and purge. Train,
-- Build and Deal register theirs when their schemas land (each app's first migration sets
-- plan_fn and purge_fn), and until then deletion reports them as not ready.

BEGIN;

INSERT INTO core.apps (key, name, bundle_ids, self_serve, internal, trial_tier, trial_days, ai_daily_cap_usd,
                       schemas, workspace_buckets, plan_fn, purge_fn) VALUES
  ('scan',  'forVEX Scan',  '{com.forvex.rescan}', true, false, NULL, 0, NULL, '{}', '{}',
     'core.account_plan_none', 'core.account_purge_none'),
  ('train', 'forVEX Train', '{app.forvex.train}',  true, false, NULL, 0, 5.00, '{train}', '{train-media}', NULL, NULL),
  ('build', 'forVEX Build', '{app.forvex.rebuild}', true, false, NULL, 0, 5.00, '{build}', '{build-media}', NULL, NULL),
  ('deal',  'forVEX Deal',  '{}',                   true, false, NULL, 0, 5.00, '{deal}',  '{deal-documents}', NULL, NULL);

-- Build's existing App Store products (one subscription group, "forVEX Build").
INSERT INTO core.app_products (product_id, app, tier, period, kind) VALUES
  ('app.forvex.rebuild.solo.monthly', 'build', 'solo', 'monthly', 'subscription'),
  ('app.forvex.rebuild.solo.yearly',  'build', 'solo', 'yearly',  'subscription'),
  ('app.forvex.rebuild.pro.monthly',  'build', 'pro',  'monthly', 'subscription'),
  ('app.forvex.rebuild.pro.yearly',   'build', 'pro',  'yearly',  'subscription');

INSERT INTO core.plan_limits (app, tier, meter, limit_value, period, per) VALUES
  -- Train
  ('train', 'free', 'train.session',     10,   'lifetime', 'user'),
  ('train', 'pro',  'train.session',     NULL, 'month',    'workspace'),
  -- Build
  ('build', 'free', 'build.ai_estimate', 1,    'month',    'workspace'),
  ('build', 'solo', 'build.ai_estimate', 20,   'month',    'workspace'),
  ('build', 'pro',  'build.ai_estimate', 60,   'month',    'workspace'),
  ('build', 'free', 'build.seats',       1,    'lifetime', 'workspace'),
  ('build', 'solo', 'build.seats',       1,    'lifetime', 'workspace'),
  ('build', 'pro',  'build.seats',       3,    'lifetime', 'workspace');

COMMIT;
