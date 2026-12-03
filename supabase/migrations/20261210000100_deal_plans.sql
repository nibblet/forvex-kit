-- forvex-apps core: forVEX Deal's bundle id, its App Store products and its plan limits
-- (pricing agreed by Paul, Dec 3 2026).
--
--   Free:     10 saved deals, 3 RentCast estimates, 10 house-fact lookups and 1 AI explanation
--             a month.
--   Deal Pro: unlimited deals, 30 estimates, 60 house-fact lookups and 30 AI explanations a
--             month. $9.99 a month or $79.99 a year, one subscription group "forVEX Deal".
--
-- Meters (forvex-apps-api spends them; the phone only reads them):
--   deal.saved_deals  a cap, not a counter: deal.deals refuses an insert past it (Deal's own
--                     migration reads this row). period 'lifetime' because it never resets.
--   deal.estimate     one per "Get estimates" tap that reaches RentCast (a cached answer is free).
--   deal.house_facts  one per public-record lookup that reaches RentCast (cached is free).
--   deal.ai_explain   one per explained revision (lib/deal/explain.ts).
-- deal.street_view stays at 100 a day on every tier (20261209000300).
--
-- RentCast's own monthly allowance (RENTCAST_MONTHLY_LIMIT on the server, shared with Build)
-- still applies on top: these are per workspace, that one is for the whole account.

BEGIN;

UPDATE core.apps SET bundle_ids = '{app.forvex.deal}' WHERE key = 'deal' AND bundle_ids = '{}';

INSERT INTO core.app_products (product_id, app, tier, period, kind) VALUES
  ('app.forvex.deal.pro.monthly', 'deal', 'pro', 'monthly', 'subscription'),
  ('app.forvex.deal.pro.yearly',  'deal', 'pro', 'yearly',  'subscription')
ON CONFLICT (product_id) DO NOTHING;

INSERT INTO core.plan_limits (app, tier, meter, limit_value, period, per) VALUES
  ('deal', 'free', 'deal.saved_deals', 10,   'lifetime', 'workspace'),
  ('deal', 'pro',  'deal.saved_deals', NULL, 'lifetime', 'workspace'),
  ('deal', 'free', 'deal.estimate',    3,    'month',    'workspace'),
  ('deal', 'pro',  'deal.estimate',    30,   'month',    'workspace'),
  ('deal', 'free', 'deal.house_facts', 10,   'month',    'workspace'),
  ('deal', 'pro',  'deal.house_facts', 60,   'month',    'workspace'),
  ('deal', 'free', 'deal.ai_explain',  1,    'month',    'workspace'),
  ('deal', 'pro',  'deal.ai_explain',  30,   'month',    'workspace')
ON CONFLICT (app, tier, meter) DO NOTHING;

COMMIT;
