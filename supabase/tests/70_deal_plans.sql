-- forVEX Deal's plans (Dec 3 2026): the bundle id, the two Deal Pro products, and the free and
-- Pro limits as core.check_limit reports them. Fay has a Deal workspace on Free.

\set ON_ERROR_STOP 1

CREATE OR REPLACE FUNCTION pg_temp.as_user(p_id uuid) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('request.jwt.claim.sub', p_id::text, false);
  PERFORM set_config('request.jwt.claim.role', 'authenticated', false);
  EXECUTE 'SET ROLE authenticated';
END $$;
CREATE OR REPLACE FUNCTION pg_temp.as_server() RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('request.jwt.claim.sub', '', false);
  PERFORM set_config('request.jwt.claim.role', 'service_role', false);
  EXECUTE 'SET ROLE service_role';
END $$;
CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_what text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'FAILED: %', p_what; END IF;
  RAISE NOTICE 'ok  %', p_what;
END $$;
GRANT EXECUTE ON FUNCTION pg_temp.as_user(uuid), pg_temp.as_server(), pg_temp.check(boolean, text) TO PUBLIC;

SELECT pg_temp.check((SELECT bundle_ids FROM core.apps WHERE key = 'deal') = '{app.forvex.deal}',
  'Deal has its bundle id');
SELECT pg_temp.check((SELECT count(*) FROM core.app_products WHERE app = 'deal' AND tier = 'pro' AND kind = 'subscription') = 2,
  'Deal Pro is sold monthly and yearly');

INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
  ('00000000-0000-0000-0000-0000000070f1', 'fay@example.com', '{"full_name":"Fay"}');
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000070f1');
SELECT (core.start_workspace('deal') ->> 'workspace_id') AS ws \gset
\set fay '00000000-0000-0000-0000-0000000070f1'

SELECT pg_temp.check((core.check_limit(:'ws', :'fay', 'deal', 'deal.estimate') ->> 'limit')::int = 3,
  'Free: 3 RentCast estimates a month');
SELECT pg_temp.check((core.check_limit(:'ws', :'fay', 'deal', 'deal.ai_explain') ->> 'limit')::int = 1,
  'Free: 1 AI explanation a month');
SELECT pg_temp.check((core.check_limit(:'ws', :'fay', 'deal', 'deal.saved_deals') ->> 'limit')::int = 10,
  'Free: 10 saved deals');

RESET ROLE;
UPDATE core.entitlements SET tier = 'pro', source = 'app_store', billing_status = 'active',
  billing_expires_at = now() + interval '1 month' WHERE workspace_id = :'ws' AND app = 'deal';
SELECT pg_temp.as_user(:'fay');
SELECT pg_temp.check((core.check_limit(:'ws', :'fay', 'deal', 'deal.estimate') ->> 'limit')::int = 30,
  'Pro: 30 RentCast estimates a month');
SELECT pg_temp.check((core.check_limit(:'ws', :'fay', 'deal', 'deal.ai_explain') ->> 'limit')::int = 30,
  'Pro: 30 AI explanations a month');
SELECT pg_temp.check(core.check_limit(:'ws', :'fay', 'deal', 'deal.saved_deals') -> 'limit' = 'null'::jsonb,
  'Pro: unlimited saved deals');
RESET ROLE;
