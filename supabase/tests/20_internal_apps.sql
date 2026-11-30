-- Internal apps (forVEX Run) and the census tract. Run by scripts/test-migrations.sh after
-- 10_core_behaviour.sql. Dee is the platform admin who owns the business workspace; Eve uses
-- only public apps and must never reach anything of Run's.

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

-- A private schema like Run's, with the policy every Run table uses.
CREATE SCHEMA private_test;
CREATE TABLE private_test.deals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_id uuid NOT NULL REFERENCES core.workspaces (id) ON DELETE CASCADE,
  title text NOT NULL
);
ALTER TABLE private_test.deals ENABLE ROW LEVEL SECURITY;
CREATE POLICY deals_read ON private_test.deals FOR SELECT TO authenticated
  USING (core.has_role(workspace_id, 'viewer') AND core.has_app(workspace_id, 'run'));
GRANT USAGE ON SCHEMA private_test TO authenticated, service_role;
GRANT SELECT ON private_test.deals TO authenticated;
GRANT ALL ON private_test.deals TO service_role;

INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
  ('00000000-0000-0000-0000-00000000000d', 'dee@example.com', '{"full_name":"Dee"}'),
  ('00000000-0000-0000-0000-00000000000e', 'eve@example.com', '{"full_name":"Eve"}');

-- 1. Run is invisible and closed to a stranger, and calling it leaves nothing behind.
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000e');
SELECT pg_temp.check((SELECT count(*) FROM core.apps WHERE key = 'run') = 0, 'people cannot see the run app row');
DO $$ BEGIN
  PERFORM core.start_workspace('run');
  RAISE EXCEPTION 'FAILED: a stranger opened Run';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok  start_workspace(run) is refused to a stranger'; END $$;
RESET ROLE;
SELECT pg_temp.check(NOT EXISTS (SELECT 1 FROM core.users WHERE id = '00000000-0000-0000-0000-00000000000e'), 'the refused call left no person');
SELECT pg_temp.check(NOT EXISTS (SELECT 1 FROM core.app_accounts WHERE user_id = '00000000-0000-0000-0000-00000000000e'), 'the refused call left no app account');
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000e');
SELECT core.start_workspace('build') AS se \gset

-- 2. Nothing but an admin can grant Run.
SELECT pg_temp.as_server();
DO $$ BEGIN
  INSERT INTO core.app_products (product_id, app, tier, period, kind) VALUES ('app.forvex.run.monthly', 'run', 'pro', 'monthly', 'subscription');
  RAISE EXCEPTION 'FAILED: an App Store product for Run';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok  Run has no App Store products'; END $$;
DO $$ BEGIN
  INSERT INTO core.entitlements (workspace_id, app, tier, source)
  VALUES ((SELECT workspace_id FROM core.workspace_members WHERE user_id = '00000000-0000-0000-0000-00000000000e'), 'run', 'free', 'default');
  RAISE EXCEPTION 'FAILED: a default entitlement for Run';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok  a Run entitlement needs an admin source'; END $$;

-- 3. The admin makes the business workspace and grants Run.
RESET ROLE;
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000d');
SELECT core.start_workspace('deal') AS sd \gset
DO $$ BEGIN
  PERFORM core.admin_create_workspace('Business', auth.uid(), 'Run business workspace');
  RAISE EXCEPTION 'FAILED: a non-admin created a workspace';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok  only a platform admin creates a workspace'; END $$;
RESET ROLE;
UPDATE core.users SET platform_role = 'admin' WHERE id = '00000000-0000-0000-0000-00000000000d';
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000d');
SELECT core.admin_create_workspace('Business', '00000000-0000-0000-0000-00000000000d', 'Run business workspace') AS ws_run \gset
SELECT pg_temp.check((SELECT kind FROM core.workspaces WHERE id = :'ws_run') = 'team', 'the business workspace is a team workspace');
SELECT pg_temp.check(core.has_role(:'ws_run', 'owner'), 'the named person owns it');
SELECT pg_temp.check(NOT core.has_app(:'ws_run', 'run'), 'no Run before the grant');
SELECT core.admin_grant_entitlement(:'ws_run', 'run', 'internal', 'internal', 'Paul''s business app');
SELECT pg_temp.check(core.has_app(:'ws_run', 'run'), 'Run after the admin grant');
SELECT pg_temp.check((SELECT count(*) FROM core.admin_audit_log WHERE workspace_id = :'ws_run') = 2, 'creation and grant are both audited');
SELECT core.start_workspace('run') AS sr \gset
SELECT pg_temp.check((:'sr'::jsonb ->> 'workspace_id') = :'ws_run', 'start_workspace(run) opens the entitled workspace, not the personal one');

-- 4. The private table: the member sees rows, the outsider sees none even with the id.
SELECT pg_temp.as_server();
INSERT INTO private_test.deals (workspace_id, title) VALUES (:'ws_run', '12 Main St');
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000d');
SELECT pg_temp.check((SELECT count(*) FROM private_test.deals) = 1, 'the entitled owner sees the private row');
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000e');
SELECT pg_temp.check((SELECT count(*) FROM private_test.deals) = 0, 'a public-only user sees zero private rows');
SELECT pg_temp.check((SELECT count(*) FROM private_test.deals WHERE workspace_id = :'ws_run') = 0, 'knowing the workspace id does not help');
SELECT pg_temp.check(NOT core.has_app(:'ws_run', 'run'), 'has_app is false for an outsider');

-- 5. A closed entitlement shuts Run, even for the owner.
RESET ROLE;
UPDATE core.entitlements SET closed_at = now(), closed_reason = 'test' WHERE workspace_id = :'ws_run' AND app = 'run';
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000d');
SELECT pg_temp.check(NOT core.has_app(:'ws_run', 'run'), 'a closed entitlement gives false');
SELECT pg_temp.check((SELECT count(*) FROM private_test.deals) = 0, 'and hides the private rows');
RESET ROLE;
UPDATE core.entitlements SET closed_at = NULL, closed_reason = NULL WHERE workspace_id = :'ws_run' AND app = 'run';

-- 6. Public apps keep working through has_app.
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000e');
SELECT pg_temp.check(core.has_app((:'se'::jsonb ->> 'workspace_id')::uuid, 'build'), 'a public app counts with its default entitlement');

-- 7. The tract comes only from the census geocoder.
SELECT pg_temp.as_user('00000000-0000-0000-0000-00000000000d');
SELECT core.resolve_property(:'ws_run', '1 Elm St', 'Louisville', 'KY', '40202') AS pr \gset
SELECT (:'pr'::jsonb ->> 'property_id') AS prop \gset
SELECT set_config('t.prop', :'prop', false);
DO $$ BEGIN
  PERFORM core.set_property_fact(current_setting('t.prop')::uuid, 'tract_geoid', '"21111004900"', 'user', 'run');
  RAISE EXCEPTION 'FAILED: a person set the tract';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok  people cannot set the tract'; END $$;
SELECT pg_temp.as_server();
SELECT core.set_property_fact(:'prop', 'tract_geoid', '"21111004900"', 'public_record', 'run', NULL, now(), 'census');
SELECT pg_temp.check((SELECT tract_geoid FROM core.properties WHERE id = :'prop') = '21111004900', 'the server stamps the tract');
DO $$ BEGIN
  PERFORM core.set_property_fact(current_setting('t.prop')::uuid, 'tract_geoid', '"21111004800"', 'public_record', 'run', NULL, now(), 'rentcast');
  RAISE EXCEPTION 'FAILED: a tract from another provider';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok  only the census provider sets the tract'; END $$;
DO $$ BEGIN
  PERFORM core.set_property_fact(current_setting('t.prop')::uuid, 'tract_geoid', '"4900"', 'public_record', 'run', NULL, now(), 'census');
  RAISE EXCEPTION 'FAILED: a malformed tract was stored';
EXCEPTION WHEN check_violation THEN RAISE NOTICE 'ok  a tract must be an 11-digit GEOID'; END $$;
SELECT pg_temp.check((SELECT tract_geoid FROM core.properties WHERE id = :'prop') = '21111004900', 'the refused stamp changed nothing');

RESET ROLE;
DROP SCHEMA private_test CASCADE;
SELECT 'internal apps: all checks passed' AS result;
