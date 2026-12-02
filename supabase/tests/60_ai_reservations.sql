-- AI reservations: the free meter and the daily dollar cap are decided and held atomically
-- before a model call, so two calls at once can't both take the last free use or both pass the
-- cap (outside review, Dec 2 2026). Dee and Eli each have their own Build workspace on Free
-- (1 AI estimate a month, $5 a day).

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

INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
  ('00000000-0000-0000-0000-0000000060d1', 'dee@example.com', '{"full_name":"Dee"}'),
  ('00000000-0000-0000-0000-0000000060e1', 'eli@example.com', '{"full_name":"Eli"}');
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000060d1');
SELECT (core.start_workspace('build') ->> 'workspace_id') AS ws_d \gset
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000060e1');
SELECT (core.start_workspace('build') ->> 'workspace_id') AS ws_e \gset
\set dee '00000000-0000-0000-0000-0000000060d1'
\set eli '00000000-0000-0000-0000-0000000060e1'

-- 1. People can't reserve or settle: only the gateway (service role).
SELECT pg_temp.as_user(:'dee');
DO $$ BEGIN
  PERFORM core.reserve_ai(gen_random_uuid(), auth.uid(), 'build', 'build.estimate');
  RAISE EXCEPTION 'FAILED: a person reserved an AI call';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok  a person can''t reserve an AI call'; END $$;
RESET ROLE;

-- 2. The last free use can't be taken twice: an open reservation counts as used.
SELECT pg_temp.as_server();
SELECT core.reserve_ai(:'ws_d', :'dee', 'build', 'build.estimate', 'build.ai_estimate', 'est-a') AS r1 \gset
SELECT core.reserve_ai(:'ws_d', :'dee', 'build', 'build.estimate', 'build.ai_estimate', 'est-b') AS r2 \gset
SELECT pg_temp.check((:'r1'::jsonb ->> 'allowed')::boolean, 'the first call reserves the one free estimate');
SELECT pg_temp.check(NOT (:'r2'::jsonb ->> 'allowed')::boolean AND (:'r2'::jsonb ->> 'reason') = 'limit_reached',
  'a second call at the same time is refused before it spends');

-- 3. Settling a success records the meter once; the slot stays used.
SELECT core.settle_ai((:'r1'::jsonb ->> 'reservation_id')::bigint, true) AS s1 \gset
SELECT pg_temp.check((:'s1'::jsonb ->> 'usage_event_id') IS NOT NULL
                     AND (SELECT count(*) FROM core.usage_events WHERE app = 'build' AND idempotency_key = 'est-a') = 1,
  'a settled success records the meter once');
SELECT pg_temp.check((core.settle_ai((:'r1'::jsonb ->> 'reservation_id')::bigint, true) ->> 'duplicate')::boolean
                     AND (SELECT count(*) FROM core.usage_events WHERE app = 'build' AND idempotency_key = 'est-a') = 1,
  'settling twice records nothing more');
SELECT pg_temp.check(NOT (core.reserve_ai(:'ws_d', :'dee', 'build', 'build.estimate', 'build.ai_estimate', 'est-c') ->> 'allowed')::boolean,
  'once used, the free estimate is gone');
SELECT pg_temp.check((core.reserve_ai(:'ws_d', :'dee', 'build', 'build.estimate', 'build.ai_estimate', 'est-a') ->> 'already_metered')::boolean,
  'the same action asked again spends nothing more on the meter');

-- 4. A failed call gives its reservation back.
SELECT core.reserve_ai(:'ws_e', :'eli', 'build', 'build.estimate', 'build.ai_estimate', 'eli-1') AS e1 \gset
SELECT core.settle_ai((:'e1'::jsonb ->> 'reservation_id')::bigint, false) AS es1 \gset
SELECT pg_temp.check((:'es1'::jsonb ->> 'usage_event_id') IS NULL
                     AND (core.reserve_ai(:'ws_e', :'eli', 'build', 'build.estimate', 'build.ai_estimate', 'eli-2') ->> 'allowed')::boolean,
  'a failed call records no use and frees the slot');

-- 5. The daily dollar cap counts what open calls hold.
SELECT core.reserve_ai(:'ws_e', :'eli', 'build', 'build.plan', NULL, NULL, 3) AS c1 \gset
SELECT core.reserve_ai(:'ws_e', :'eli', 'build', 'build.plan', NULL, NULL, 3) AS c2 \gset
SELECT pg_temp.check((:'c1'::jsonb ->> 'allowed')::boolean
                     AND NOT (:'c2'::jsonb ->> 'allowed')::boolean AND (:'c2'::jsonb ->> 'reason') = 'daily_cap',
  'two calls can''t both pass the $5 cap at once');
SELECT core.settle_ai((:'c1'::jsonb ->> 'reservation_id')::bigint, true);
SELECT pg_temp.check((core.reserve_ai(:'ws_e', :'eli', 'build', 'build.plan', NULL, NULL, 3) ->> 'allowed')::boolean,
  'a settled call stops holding its estimate (its real cost is core.record_ai_call''s)');

-- 6. A reservation never settled (a crashed request) stops counting after it expires.
UPDATE core.ai_reservations SET expires_at = now() - interval '1 second' WHERE workspace_id = :'ws_e' AND settled_at IS NULL;
SELECT pg_temp.check((core.reserve_ai(:'ws_e', :'eli', 'build', 'build.plan', NULL, NULL, 3) ->> 'allowed')::boolean,
  'an expired reservation holds nothing');

-- 7. No entitlement, no reservation.
SELECT pg_temp.check((core.reserve_ai(:'ws_e', :'eli', 'scan', 'scan.ocr') ->> 'reason') = 'not_entitled',
  'an app the workspace doesn''t have is refused');
RESET ROLE;

-- 8. Deal's Street View photos stop at 100 a day per workspace (20261209000300).
SELECT pg_temp.as_user(:'dee');
SELECT (core.start_workspace('deal') ->> 'workspace_id') AS ws_deal \gset
RESET ROLE;
SELECT pg_temp.as_server();
SELECT set_config('t.ws_deal', :'ws_deal', false);
DO $$ DECLARE i int; r jsonb; BEGIN
  FOR i IN 1..100 LOOP
    r := core.record_usage(current_setting('t.ws_deal')::uuid, '00000000-0000-0000-0000-0000000060d1', 'deal', 'deal.street_view', 'sv-' || i);
    IF NOT (r ->> 'recorded')::boolean THEN RAISE EXCEPTION 'FAILED: photo % refused', i; END IF;
  END LOOP;
END $$;
SELECT pg_temp.check(NOT (core.record_usage(:'ws_deal', :'dee', 'deal', 'deal.street_view', 'sv-101') ->> 'recorded')::boolean,
  'the 101st Street View photo today is refused');
RESET ROLE;
