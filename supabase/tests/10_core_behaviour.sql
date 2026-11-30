-- Behaviour tests for the forvex-apps core. Run by scripts/test-migrations.sh.
-- Each block acts as a person (authenticated + a sub claim) or as the server (service_role).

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
  ('00000000-0000-0000-0000-00000000000a', 'ann@example.com', '{"full_name":"Ann"}'),
  ('00000000-0000-0000-0000-00000000000b', 'bob@example.com', '{"full_name":"Bob"}'),
  ('00000000-0000-0000-0000-00000000000c', 'cat@example.com', '{}');

-- 1. First sign-in makes one personal workspace, and repeats are safe.
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000a');
SELECT core.start_workspace('train') AS s1 \gset
SELECT core.start_workspace('build') AS s2 \gset
SELECT pg_temp.check((:'s1'::jsonb ->> 'workspace_id') = (:'s2'::jsonb ->> 'workspace_id'), 'Train and Build share the personal workspace');
SELECT pg_temp.check((:'s1'::jsonb ->> 'role') = 'owner', 'first sign-in is the owner');
SELECT pg_temp.check((:'s1'::jsonb -> 'plan' ->> 'tier') = 'free', 'new Train entitlement is free');
SELECT pg_temp.check((SELECT count(*) FROM core.workspaces) = 1, 'Ann sees one workspace');
SELECT pg_temp.check((SELECT name FROM core.workspaces) = 'Ann''s workspace', 'workspace named after the person');
SELECT (:'s1'::jsonb ->> 'workspace_id') AS ws_a \gset
SELECT set_config('t.ws_a', :'ws_a', false);

-- 2. Another person sees nothing of Ann's.
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000b');
SELECT core.start_workspace('build') AS sb \gset
SELECT (:'sb'::jsonb ->> 'workspace_id') AS ws_b \gset
SELECT pg_temp.check((SELECT count(*) FROM core.workspaces WHERE id = :'ws_a') = 0, 'Bob cannot read Ann''s workspace');
SELECT pg_temp.check((SELECT count(*) FROM core.entitlements WHERE workspace_id = :'ws_a') = 0, 'Bob cannot read Ann''s entitlements');
DO $$ BEGIN
  PERFORM core.check_limit(current_setting('t.ws_a', true)::uuid, auth.uid(), 'build', 'build.ai_estimate');
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok  Bob cannot check Ann''s limits'; END $$;

-- 3. Train: 10 free sessions per person, lifetime; idempotent; the 11th is refused.
SELECT pg_temp.as_server();
SELECT pg_temp.check((core.check_limit(:'ws_a', '00000000-0000-0000-0000-00000000000a', 'train', 'train.session') ->> 'remaining')::int = 10, '10 free Train sessions to start');
DO $$ DECLARE i int; r jsonb; BEGIN
  FOR i IN 1..10 LOOP
    r := core.record_usage(current_setting('t.ws_a')::uuid, '00000000-0000-0000-0000-00000000000a', 'train', 'train.session', 'sess-' || i);
    IF NOT (r ->> 'recorded')::boolean THEN RAISE EXCEPTION 'FAILED: session % not recorded', i; END IF;
  END LOOP;
END $$ ;
SELECT core.record_usage(:'ws_a', '00000000-0000-0000-0000-00000000000a', 'train', 'train.session', 'sess-3') AS dup \gset
SELECT pg_temp.check((:'dup'::jsonb ->> 'duplicate')::boolean AND (:'dup'::jsonb ->> 'usage_event_id') IS NOT NULL, 'a retried session counts once and returns the first event');
SELECT core.record_usage(:'ws_a', '00000000-0000-0000-0000-00000000000a', 'train', 'train.session', 'sess-11') AS over \gset
SELECT pg_temp.check(NOT (:'over'::jsonb ->> 'recorded')::boolean AND (:'over'::jsonb ->> 'reason') = 'limit_reached', 'the 11th free session is refused');
SELECT pg_temp.check((SELECT count(*) FROM core.usage_events WHERE app = 'train') = 10, 'exactly 10 usage events');

-- 4. Build: 1 AI estimate a month on Free; Pro after a verified purchase; Free again after expiry.
SELECT pg_temp.check((core.record_usage(:'ws_a', '00000000-0000-0000-0000-00000000000a', 'build', 'build.ai_estimate', 'est-1') ->> 'recorded')::boolean, 'first AI estimate on Free');
SELECT pg_temp.check(NOT (core.record_usage(:'ws_a', '00000000-0000-0000-0000-00000000000a', 'build', 'build.ai_estimate', 'est-2') ->> 'recorded')::boolean, 'second AI estimate this month refused on Free');
SELECT core.apply_app_store_subscription('otx-1', :'ws_a', '00000000-0000-0000-0000-00000000000a', 'app.forvex.rebuild',
  'app.forvex.rebuild.pro.monthly', 'active', now() + interval '30 days', 'tx-1', NULL, 'Sandbox') AS sub \gset
SELECT pg_temp.check((:'sub'::jsonb ->> 'tier') = 'pro', 'purchase puts the workspace on Pro');
SELECT pg_temp.check((core.record_usage(:'ws_a', '00000000-0000-0000-0000-00000000000a', 'build', 'build.ai_estimate', 'est-2') ->> 'remaining')::int = 58, 'Pro allows 60 a month (2 used)');
SELECT core.apply_app_store_subscription('otx-1', '00000000-0000-0000-0000-0000000000ff', NULL, 'app.forvex.rebuild',
  'app.forvex.rebuild.pro.monthly', 'expired', now() - interval '1 day', 'tx-2', 'EXPIRED', 'Sandbox') AS sub2 \gset
SELECT pg_temp.check((:'sub2'::jsonb ->> 'workspace_id') = :'ws_a', 'a later notification cannot move the subscription');
SELECT pg_temp.check((:'sub2'::jsonb ->> 'tier') = 'free', 'expiry returns the workspace to Free');
SELECT pg_temp.check((core.apply_app_store_subscription('otx-2', :'ws_a', NULL, 'app.forvex.train',
  'app.forvex.rebuild.pro.monthly', 'active', now() + interval '30 days', 'tx-3', NULL, 'Sandbox') ->> 'error') = 'bundle_mismatch',
  'a product from another app''s bundle is refused');
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000a');
DO $$ BEGIN
  PERFORM core.apply_app_store_subscription('otx-3', current_setting('t.ws_a')::uuid, auth.uid(), 'app.forvex.rebuild',
    'app.forvex.rebuild.pro.monthly', 'active', now() + interval '30 days', 'tx', NULL, 'Sandbox');
  RAISE EXCEPTION 'FAILED: a person recorded their own purchase';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok  only the server records purchases'; END $$;

-- 5. Properties: one per address per workspace, facts ranked by source.
SELECT core.resolve_property(:'ws_a', '12 Main St.', 'Louisville', 'ky', '40202') AS p1 \gset
SELECT core.resolve_property(:'ws_a', '12  MAIN ST', 'louisville', 'KY', '40202') AS p2 \gset
SELECT pg_temp.check((:'p1'::jsonb ->> 'property_id') = (:'p2'::jsonb ->> 'property_id'), 'the same address resolves to one property');
SELECT pg_temp.check((SELECT normalized_address FROM core.properties) = '12 MAIN ST LOUISVILLE KY 40202', 'address normalised like reecosystem');
SELECT (:'p1'::jsonb ->> 'property_id') AS prop \gset
SELECT pg_temp.as_server();
SELECT core.set_property_fact(:'prop', 'sqft', '1500', 'ai', 'build');
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000a');
SELECT core.set_property_fact(:'prop', 'sqft', '1420', 'user', 'build');
SELECT pg_temp.as_server();
SELECT core.set_property_fact(:'prop', 'sqft', '1600', 'ai', 'deal');
SELECT pg_temp.check((SELECT sqft FROM core.properties WHERE id = :'prop') = 1420, 'a person''s own fact beats a newer AI fact');
SELECT pg_temp.check((SELECT count(*) FROM core.property_facts WHERE property_id = :'prop') = 3, 'every fact is kept with its source');
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000b');
DO $$ BEGIN
  PERFORM core.resolve_property(current_setting('t.ws_a')::uuid, '1 Elm St', 'Louisville', 'KY', '40202');
  RAISE EXCEPTION 'FAILED: Bob added a property to Ann''s workspace';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok  outsiders cannot add properties'; END $$;

-- 6. Invites: Ann invites Bob as a member; the workspace becomes a team.
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000a');
SELECT core.rpc_create_invite(:'ws_a', 'bob@example.com', 'member', repeat('a', 64));
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000b');
SELECT core.rpc_accept_invite(repeat('a', 64));
SELECT pg_temp.check((SELECT kind FROM core.workspaces WHERE id = :'ws_a') = 'team', 'a second member makes it a team workspace');
SELECT pg_temp.check((SELECT count(*) FROM core.properties WHERE workspace_id = :'ws_a') = 1, 'the new member sees the workspace''s house');
DO $$ BEGIN
  PERFORM core.rpc_set_member_role(current_setting('t.ws_a')::uuid, auth.uid(), 'owner');
  RAISE EXCEPTION 'FAILED: a member made themselves owner';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok  members cannot promote themselves'; END $$;
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000a');
DO $$ BEGIN
  PERFORM core.rpc_remove_member(current_setting('t.ws_a')::uuid, auth.uid());
  RAISE EXCEPTION 'FAILED: the only owner left';
EXCEPTION WHEN raise_exception THEN RAISE NOTICE 'ok  the only owner cannot leave'; END $$;

-- 7. Events and files.
SELECT core.emit_event(:'ws_a', 'build', 'build.estimate.saved', 'estimate', gen_random_uuid(), :'prop', '{"total": 42000}');
SELECT pg_temp.check((SELECT count(*) FROM core.events WHERE workspace_id = :'ws_a') = 1, 'event recorded');
DO $$ BEGIN
  INSERT INTO core.files (workspace_id, app, bucket, path, created_by)
  VALUES (current_setting('t.ws_a')::uuid, 'build', 'build-media', 'not-a-workspace/build/x.jpg', auth.uid());
  RAISE EXCEPTION 'FAILED: a file outside the workspace folder';
EXCEPTION WHEN check_violation THEN RAISE NOTICE 'ok  file paths start with workspace and app'; END $$;

-- 8. AI calls priced in dollars from the dated price table.
SELECT pg_temp.as_server();
INSERT INTO ref.ai_prices (provider, model, effective_from, input_usd_per_mtok, cached_input_usd_per_mtok, output_usd_per_mtok)
VALUES ('test', 'model-1', '2026-01-01', 2.00, 0.50, 8.00), ('test', 'model-1', '2099-01-01', 99, 99, 99);
SELECT core.record_ai_call('build', 'build.estimate', :'ws_a', '00000000-0000-0000-0000-00000000000a', 'test', 'model-1',
  1000000, 200000, 100000) AS call \gset
SELECT pg_temp.check((:'call'::jsonb ->> 'cost_usd')::numeric = 2.5, 'cost = 0.8M x $2 + 0.2M x $0.50 + 0.1M x $8 = $2.50');
SELECT pg_temp.check((core.record_ai_call('build', 'build.estimate', :'ws_a', NULL, 'test', 'unknown', 10, 0, 10) ->> 'priced')::boolean = false, 'unpriced model still recorded');
SELECT pg_temp.check((core.ai_budget(:'ws_a', 'build') ->> 'allowed')::boolean, 'under the $5 daily cap');

-- 9. Account deletion. Cat uses only Scan: the login and her personal workspace go.
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000c');
SELECT core.start_workspace('scan') AS sc \gset
SELECT core.rpc_account_deletion_plan('scan', 'app') AS plan \gset
SELECT pg_temp.check((:'plan'::jsonb ->> 'login') = 'delete' AND jsonb_array_length(:'plan'::jsonb -> 'blockers') = 0, 'Scan-only account: the login will be deleted');
SELECT core.rpc_delete_account('scan', 'app', 'DELETE');
RESET ROLE;
SELECT pg_temp.check(NOT EXISTS (SELECT 1 FROM auth.users WHERE id = '00000000-0000-0000-0000-00000000000c'), 'Cat''s login is gone');
SELECT pg_temp.check(NOT EXISTS (SELECT 1 FROM core.workspaces WHERE id = (:'sc'::jsonb ->> 'workspace_id')::uuid), 'her personal workspace is gone');
SELECT pg_temp.check((SELECT login_deleted AND user_id IS NULL FROM core.account_deletions) , 'deletion logged without the person');

-- Ann owns a team workspace with Bob in it and uses Train, which has not shipped its purge.
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000a');
SELECT core.rpc_account_deletion_plan('train', 'everything') AS plan2 \gset
SELECT pg_temp.check((SELECT bool_or(b ->> 'code' = 'app_not_ready') FROM jsonb_array_elements(:'plan2'::jsonb -> 'blockers') b), 'apps without a purge block deletion');
SELECT pg_temp.check((SELECT bool_or(b ->> 'code' = 'sole_owner') FROM jsonb_array_elements(:'plan2'::jsonb -> 'blockers') b), 'the sole owner of a shared workspace is stopped');

RESET ROLE;
SELECT 'core behaviour: all checks passed' AS result;

-- Train's model prices (20261129130000_ref_ai_prices_train.sql).
RESET ROLE;
SELECT pg_temp.check((SELECT cost_usd FROM core.ai_cost('openai', 'gpt-5.4-mini', now(), 1000000, 0, 1000000, 0, 0)) = 5.25,
  'gpt-5.4-mini: 1M in and 1M out cost $5.25');
SELECT pg_temp.check((SELECT cost_usd FROM core.ai_cost('openai', 'gpt-realtime-2:audio', now(), 1000000, 500000, 0, 0, 0)) = 16.2,
  'realtime audio tokens are priced on their own row, cached input at the cached rate');
SELECT pg_temp.check((SELECT cost_usd FROM core.ai_cost('openai', 'tts-1', now(), 0, 0, 0, 0, 2000)) = 0.03,
  'tts-1 is priced by characters');

-- Proof & Ash (20261130000100_core_app_proofash.sql): catalog only, no customer accounts.
RESET ROLE;
SELECT pg_temp.check((SELECT NOT self_serve AND schemas = '{proofash}' AND 'com.paulcobb.cellar' = ANY (bundle_ids)
                        AND purge_fn = 'core.account_purge_none' FROM core.apps WHERE key = 'proofash'),
  'Proof & Ash is registered, not self-serve, with the no-op purge');
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000b');
DO $$
BEGIN
  PERFORM core.rpc_account_deletion_plan('proofash', 'app');
  RAISE EXCEPTION 'FAILED: a Proof & Ash account could be closed from the app';
EXCEPTION WHEN invalid_parameter_value THEN
  RAISE NOTICE 'ok  nobody closes a Proof & Ash account from the app';
END $$;

-- 10. Public-record facts (20261130130000_core_public_record_facts.sql).
RESET ROLE;
CREATE OR REPLACE FUNCTION pg_temp.refused(p_sql text, p_what text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    EXECUTE p_sql;
  EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'ok  %', p_what;
    RETURN;
  END;
  RAISE EXCEPTION 'FAILED: % (it was allowed)', p_what;
END $$;
GRANT EXECUTE ON FUNCTION pg_temp.refused(text, text) TO PUBLIC;
SELECT set_config('t.prop', :'prop', false);

-- Sources are kinds ranked user > county > public_record > import > ai; the vendor is the provider.
SELECT pg_temp.check(core.fact_source_rank('user') > core.fact_source_rank('county')
  AND core.fact_source_rank('county') > core.fact_source_rank('public_record')
  AND core.fact_source_rank('public_record') > core.fact_source_rank('import')
  AND core.fact_source_rank('import') > core.fact_source_rank('ai'), 'sources rank user > county > public_record > import > ai');
SELECT pg_temp.check(core.fact_source_rank('realie') = 0, 'a vendor name is no longer a source');
SELECT pg_temp.refused($$INSERT INTO core.property_facts (property_id, field, value, source) VALUES (current_setting('t.prop')::uuid, 'sqft', '1', 'realie')$$,
  'a vendor-named source is refused');
SELECT pg_temp.refused($$INSERT INTO core.property_facts (property_id, field, value, source) VALUES (current_setting('t.prop')::uuid, 'sqft', '1', 'public_record')$$,
  'a public-record fact must name its provider');

SELECT pg_temp.as_server();
SELECT core.set_property_fact(:'prop', 'year_built', '1961', 'public_record', 'build', NULL, now(), 'rentcast');
SELECT core.set_property_fact(:'prop', 'year_built', '1958', 'ai', 'build');
SELECT pg_temp.check((SELECT year_built FROM core.properties WHERE id = :'prop') = 1961, 'a public record beats a newer AI guess');
SELECT core.set_property_fact(:'prop', 'year_built', '1962', 'county', 'deal');
SELECT pg_temp.check((SELECT year_built FROM core.properties WHERE id = :'prop') = 1962, 'a county record beats a public record');
SELECT core.set_property_fact(:'prop', 'sqft', '1500', 'public_record', 'build', NULL, now(), 'rentcast');
SELECT pg_temp.check((SELECT sqft FROM core.properties WHERE id = :'prop') = 1420, 'a person''s own fact still beats a public record');
SELECT core.set_property_fact(:'prop', 'year_built', '1961', 'public_record', 'build', NULL, now(), 'rentcast') AS again \gset
SELECT pg_temp.check(NOT (:'again'::jsonb ->> 'recorded')::boolean
  AND (SELECT count(*) FROM core.property_facts WHERE property_id = :'prop' AND field = 'year_built' AND provider = 'rentcast') = 1,
  'the same public-record value is not stored twice');
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000a');
DO $$ BEGIN
  PERFORM core.set_property_fact(current_setting('t.prop')::uuid, 'sqft', '1', 'public_record', 'build', NULL, now(), 'rentcast');
  RAISE EXCEPTION 'FAILED: a person recorded a public-record fact';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok  only the server records public-record facts'; END $$;

-- New fields: stories is a column; the rest are facts only, read through the current-facts view.
SELECT pg_temp.as_server();
SELECT core.set_property_fact(:'prop', 'stories', '1.5', 'public_record', 'build', NULL, now(), 'rentcast');
SELECT pg_temp.check((SELECT stories FROM core.properties WHERE id = :'prop') = 1.5, 'stories lands on core.properties');
SELECT core.set_property_fact(:'prop', 'roof_type', '"Asphalt Shingle"', 'public_record', 'build', NULL, now(), 'rentcast');
SELECT core.set_property_fact(:'prop', 'foundation_type', '"Crawl"', 'public_record', 'build', NULL, now(), 'rentcast');
SELECT core.set_property_fact(:'prop', 'exterior_type', '"Brick"', 'public_record', 'build', NULL, now(), 'rentcast');
SELECT core.set_property_fact(:'prop', 'architecture_style', '"Ranch"', 'public_record', 'build', NULL, now(), 'rentcast');
SELECT core.set_property_fact(:'prop', 'heating', '{"has": true, "type": "Forced Air"}', 'public_record', 'build', NULL, now(), 'rentcast');
SELECT core.set_property_fact(:'prop', 'cooling', '{"has": true, "type": "Central"}', 'public_record', 'build', NULL, now(), 'rentcast');
SELECT core.set_property_fact(:'prop', 'subdivision', '"Highlands"', 'public_record', 'build', NULL, now(), 'rentcast');
SELECT core.set_property_fact(:'prop', 'zoning', '"R5"', 'public_record', 'build', NULL, now(), 'rentcast');
SELECT core.set_property_fact(:'prop', 'legal_description', '"LOT 12 BLK 3"', 'public_record', 'build', NULL, now(), 'rentcast');
SELECT core.set_property_fact(:'prop', 'owner_occupied', 'false', 'public_record', 'build', NULL, now(), 'rentcast');
SELECT pg_temp.refused($$SELECT core.set_property_fact(current_setting('t.prop')::uuid, 'heating', '"Forced Air"', 'public_record', 'build', NULL, now(), 'rentcast')$$,
  'heating must be {has, type}');
SELECT pg_temp.refused($$SELECT core.set_property_fact(current_setting('t.prop')::uuid, 'owner_name', '"Jane Doe"', 'public_record', 'build', NULL, now(), 'rentcast')$$,
  'owner names are never stored as facts');
SELECT pg_temp.refused($$SELECT core.set_property_fact(current_setting('t.prop')::uuid, 'owner_mailing_address', '"1 Main"', 'public_record', 'build', NULL, now(), 'rentcast')$$,
  'owner mailing addresses are never stored as facts');
SELECT pg_temp.check(NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema IN ('core', 'ref')
  AND table_name <> 'public_record_cache' AND (column_name ILIKE '%owner_name%' OR column_name ILIKE '%mailing%')),
  'no core or ref table outside the cache has an owner name or mailing address column');

SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000a');
SELECT pg_temp.check((SELECT value ->> 'type' FROM core.property_current_facts WHERE property_id = :'prop' AND field = 'heating') = 'Forced Air',
  'a member reads the current heating fact');
SELECT pg_temp.check((SELECT source || '/' || provider FROM core.property_current_facts WHERE property_id = :'prop' AND field = 'roof_type') = 'public_record/rentcast',
  'the current fact says where it came from');
SELECT pg_temp.check((SELECT value::text FROM core.property_current_facts WHERE property_id = :'prop' AND field = 'year_built') = '1962',
  'the view gives the winning value');
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000c');
SELECT pg_temp.check((SELECT count(*) FROM core.property_current_facts WHERE property_id = :'prop') = 0, 'outsiders see no current facts');

-- Sales and taxes: global, server-written, keyed by parcel, address hash as fallback.
RESET ROLE;
UPDATE core.properties SET apn = '0123-45', county = 'Jefferson' WHERE id = :'prop';
SELECT pg_temp.as_server();
SELECT core.public_record_save_history('0123-45', 'jefferson', 'h-prop', 'rentcast',
  '[{"date": "2019-05-01", "price": 150000}, {"date": "2024-11-18", "price": 240000}]',
  '[{"year": 2024, "assessed_value": 200000, "land_value": 40000, "improvement_value": 160000, "tax_amount": 2100}]') AS hist \gset
SELECT pg_temp.check((:'hist'::jsonb ->> 'parcel_key') = '0123-45|JEFFERSON' AND (:'hist'::jsonb ->> 'sales')::int = 2,
  'history is keyed by parcel number and county');
SELECT core.public_record_save_history('0123-45', 'Jefferson', 'h-prop', 'rentcast', '[{"date": "2024-11-18", "price": 240000}]', '[]');
SELECT pg_temp.check((SELECT count(*) FROM ref.property_sales) = 2, 're-reading a record adds no duplicate sale');
SELECT core.public_record_save_history(NULL, NULL, 'h-other', 'rentcast', '[{"date": "2020-01-02", "price": 99000}]', '[]') AS hist2 \gset
SELECT pg_temp.check((:'hist2'::jsonb ->> 'parcel_key') = 'hash:h-other', 'without a parcel the address hash is the key');
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000a');
SELECT core.property_history(:'prop') AS ph \gset
SELECT pg_temp.check(jsonb_array_length(:'ph'::jsonb -> 'sales') = 2 AND (:'ph'::jsonb -> 'sales' -> 0 ->> 'date') = '2024-11-18'
  AND (:'ph'::jsonb -> 'taxes' -> 0 ->> 'tax_amount')::numeric = 2100, 'a member reads the house''s sales and taxes, newest first');
SELECT pg_temp.refused($$SELECT core.public_record_save_history('1', 'X', NULL, 'rentcast', '[]', '[]')$$, 'only the server records sales and taxes');
SELECT pg_temp.refused($$SELECT * FROM ref.property_sales$$, 'people cannot read the sales table directly');
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000c');
SELECT pg_temp.refused($$SELECT core.property_history(current_setting('t.prop')::uuid)$$, 'outsiders cannot read a house''s history');

-- Cache and the central lookup count: server only; RentCast answers kept 12 months.
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000a');
SELECT pg_temp.refused($$SELECT core.public_record_get('rentcast', 'k')$$, 'people cannot read the public-record cache');
SELECT pg_temp.refused($$SELECT core.public_record_reserve('rentcast', 45)$$, 'people cannot take a lookup');
SELECT pg_temp.as_server();
SELECT core.public_record_save('rentcast', 'k1', '{"record": {}}', 'h1');
SELECT core.public_record_save('realie', 'k1', '{}', 'h1');
SELECT pg_temp.check((SELECT expires_at = fetched_at + interval '12 months' FROM ref.public_record_cache WHERE provider = 'rentcast' AND lookup_key = 'k1'),
  'a RentCast answer is kept for 12 months');
SELECT pg_temp.check((SELECT expires_at = fetched_at + interval '180 days' FROM ref.public_record_cache WHERE provider = 'realie' AND lookup_key = 'k1'),
  'other providers keep 180 days');
SELECT pg_temp.check((core.public_record_get('rentcast', 'k1') ->> 'address_hash') = 'h1', 'the server reads a cached answer');
SELECT pg_temp.check(core.public_record_reserve('rentcast', 2) AND core.public_record_reserve('rentcast', 2)
  AND NOT core.public_record_reserve('rentcast', 2), 'the monthly count stops at the limit');
SELECT core.public_record_release('rentcast');
SELECT pg_temp.check(core.public_record_usage('rentcast') = 1, 'an unbilled lookup is given back');
SELECT pg_temp.check(core.public_record_usage('realie') = 0, 'each provider is counted on its own');
RESET ROLE;
