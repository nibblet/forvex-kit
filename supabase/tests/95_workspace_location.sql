-- The workspace's home market (20261216000100): server only, owner or admin as the actor, ZIP,
-- state and time zone checked, every member reads it. Runs after 30_shared_foundation.sql
-- (Fay owns a workspace there; Gus is a plain member; Hal is an outsider).

\set ON_ERROR_STOP 1

CREATE OR REPLACE FUNCTION pg_temp.as_user(p_id uuid) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('request.jwt.claim.sub', p_id::text, false);
  PERFORM set_config('request.jwt.claim.role', 'authenticated', false);
  PERFORM set_config('request.jwt.claim.forvex_agent', '', false);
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

SELECT m.workspace_id AS ws FROM core.workspace_members m JOIN core.workspaces w ON w.id = m.workspace_id
WHERE m.user_id = '00000000-0000-0000-0000-0000000000f2' AND m.role = 'member'
  AND w.owner_user_id = '00000000-0000-0000-0000-0000000000f1' LIMIT 1 \gset
SELECT set_config('t.ws', :'ws', false);

-- 1. Not set yet: every member sees null.
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f2');
SELECT pg_temp.check((SELECT core.workspace_location_json(w) IS NULL FROM core.workspaces w WHERE id = :'ws'),
  'a new workspace has no home market');

-- 2. A person can't call it, not even the owner: the server places the market.
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f1');
DO $$ BEGIN
  PERFORM core.set_workspace_location(current_setting('t.ws')::uuid, '28205', 'Charlotte', 'NC', '16740', 'Charlotte');
  RAISE EXCEPTION 'FAILED: the owner called set_workspace_location directly';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok  a person cannot set the home market directly';
END $$ LANGUAGE plpgsql;
SELECT pg_temp.check(NOT EXISTS (SELECT 1 FROM core.workspaces WHERE id = :'ws' AND location_set_at IS NOT NULL),
  'nothing changed');

-- 3. The server, for a member who is not an admin: refused.
SELECT pg_temp.as_server();
DO $$ BEGIN
  PERFORM core.set_workspace_location(current_setting('t.ws')::uuid, '28205', 'Charlotte', 'NC', '16740', 'Charlotte',
    NULL, NULL, NULL, '00000000-0000-0000-0000-0000000000f2');
  RAISE EXCEPTION 'FAILED: a plain member set the home market';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok  a plain member cannot set the home market';
END $$ LANGUAGE plpgsql;

-- 4. Bad input is refused.
DO $$ BEGIN
  PERFORM core.set_workspace_location(current_setting('t.ws')::uuid, '2820', 'Charlotte', 'NC', '16740', 'Charlotte');
  RAISE EXCEPTION 'FAILED: a four-digit ZIP was saved';
EXCEPTION WHEN invalid_parameter_value THEN RAISE NOTICE 'ok  a ZIP must be five digits';
END $$ LANGUAGE plpgsql;
DO $$ BEGIN
  PERFORM core.set_workspace_location(current_setting('t.ws')::uuid, '28205', 'Charlotte', 'North Carolina', '16740', 'Charlotte');
  RAISE EXCEPTION 'FAILED: a state name was saved';
EXCEPTION WHEN invalid_parameter_value THEN RAISE NOTICE 'ok  a state must be two letters';
END $$ LANGUAGE plpgsql;
DO $$ BEGIN
  PERFORM core.set_workspace_location(current_setting('t.ws')::uuid, '28205', 'Charlotte', 'NC', '16740', 'Charlotte', 'Mars/Olympus');
  RAISE EXCEPTION 'FAILED: an unknown time zone was saved';
EXCEPTION WHEN invalid_parameter_value THEN RAISE NOTICE 'ok  an unknown time zone is refused';
END $$ LANGUAGE plpgsql;
DO $$ BEGIN
  PERFORM core.set_workspace_location(current_setting('t.ws')::uuid, '28205', 'Charlotte', 'NC', '16740', 'Charlotte', NULL, 35.2, NULL);
  RAISE EXCEPTION 'FAILED: a latitude without a longitude was saved';
EXCEPTION WHEN invalid_parameter_value THEN RAISE NOTICE 'ok  latitude and longitude come together';
END $$ LANGUAGE plpgsql;

-- 5. The server, for the owner: saved, with ZIP+4 trimmed and the state upper-cased.
SELECT core.set_workspace_location(:'ws', '28205-1234', 'Charlotte', 'nc', '16740', 'Charlotte-Concord-Gastonia, NC-SC',
  'America/New_York', 35.2271, -80.8431, '00000000-0000-0000-0000-0000000000f1') AS loc \gset
SELECT pg_temp.check((:'loc'::jsonb ->> 'zip') = '28205' AND (:'loc'::jsonb ->> 'state') = 'NC'
  AND (:'loc'::jsonb ->> 'market_id') = '16740' AND (:'loc'::jsonb ->> 'market_label') = 'Charlotte-Concord-Gastonia, NC-SC'
  AND (:'loc'::jsonb ->> 'time_zone') = 'America/New_York' AND (:'loc'::jsonb ->> 'set_at') IS NOT NULL,
  'the owner''s home market is saved and returned');
SELECT pg_temp.check((SELECT location_set_by FROM core.workspaces WHERE id = :'ws') = '00000000-0000-0000-0000-0000000000f1',
  'who set it is kept');

-- 6. Every member reads it; an outsider sees no workspace.
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f2');
SELECT pg_temp.check((SELECT core.workspace_location_json(w) ->> 'city' FROM core.workspaces w WHERE id = :'ws') = 'Charlotte',
  'a member reads the home market');
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f3');
SELECT pg_temp.check(NOT EXISTS (SELECT 1 FROM core.workspaces WHERE id = :'ws'), 'an outsider cannot read it');

-- 7. Changing it later keeps the time zone when none is sent, and clears a stale point.
SELECT pg_temp.as_server();
SELECT core.set_workspace_location(:'ws', '40208', 'Louisville', 'KY', '31140', 'Louisville/Jefferson County, KY-IN') AS loc2 \gset
SELECT pg_temp.check((:'loc2'::jsonb ->> 'zip') = '40208' AND (:'loc2'::jsonb ->> 'time_zone') = 'America/New_York'
  AND (:'loc2'::jsonb -> 'latitude') = 'null'::jsonb, 'a new ZIP replaces the old one and keeps the time zone');

RESET ROLE;
