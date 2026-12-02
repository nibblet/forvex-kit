-- forvex-apps core: a server-side limit on Deal's Google Street View photos (outside review,
-- Dec 2 2026).
--
-- forvex-apps-api's GET /api/deal/deals/{id}/photo fetches a paid Street View image every time
-- it is asked for a covered house. The image can't be kept on the server (Google's terms), and
-- the phone's own cache doesn't stop a caller asking again and again. The route now spends one
-- `deal.street_view` use per image through core.record_usage (enforced, so the counter row lock
-- decides), and stops at 100 images per workspace per day on any tier. The free metadata call
-- that finds no coverage spends nothing.
--
-- No plan_limits row means "not limited" (core.check_limit), so the route works the same before
-- this is applied; it just isn't capped.

BEGIN;

INSERT INTO core.plan_limits (app, tier, meter, limit_value, period, per) VALUES
  ('deal', 'free', 'deal.street_view', 100, 'day', 'workspace'),
  ('deal', 'solo', 'deal.street_view', 100, 'day', 'workspace'),
  ('deal', 'pro',  'deal.street_view', 100, 'day', 'workspace')
ON CONFLICT (app, tier, meter) DO NOTHING;

COMMIT;
