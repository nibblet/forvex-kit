-- Event origin: a trigger's event, a server's event and a person's direct call are told apart,
-- so an app never acts on another app's event that a person sent by hand. Runs after
-- 30_shared_foundation.sql (Fay owns a workspace there; Gus is a plain member).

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

-- A stand-in app table whose trigger writes its event, the way Run's pipeline does.
CREATE SCHEMA origin_test;
CREATE TABLE origin_test.records (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_id uuid NOT NULL REFERENCES core.workspaces (id) ON DELETE CASCADE,
  stage text NOT NULL
);
CREATE FUNCTION origin_test.record_events() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  PERFORM core.emit_event(NEW.workspace_id, 'run', 'run.record.staged', 'record', NEW.id, NULL,
    jsonb_build_object('to', NEW.stage));
  RETURN NEW;
END $$;
CREATE TRIGGER record_events AFTER INSERT ON origin_test.records FOR EACH ROW EXECUTE FUNCTION origin_test.record_events();
GRANT USAGE ON SCHEMA origin_test TO authenticated;
GRANT SELECT, INSERT ON origin_test.records TO authenticated;

SELECT m.workspace_id AS ws FROM core.workspace_members m JOIN core.workspaces w ON w.id = m.workspace_id
WHERE m.user_id = '00000000-0000-0000-0000-0000000000f2' AND m.role = 'member'
  AND w.owner_user_id = '00000000-0000-0000-0000-0000000000f1' LIMIT 1 \gset
\set gus '00000000-0000-0000-0000-0000000000f2'

SELECT pg_temp.as_user(:'gus');
INSERT INTO origin_test.records (workspace_id, stage) VALUES (:'ws', 'offer') RETURNING id AS rec \gset
SELECT core.emit_event(:'ws', 'run', 'run.record.staged', 'record', :'rec', NULL, '{"to":"contract"}'::jsonb) AS forged \gset
RESET ROLE;
SELECT pg_temp.check((SELECT origin FROM core.events WHERE subject_id = :'rec' AND payload ->> 'to' = 'offer') = 'trigger',
  'an event written by an app''s trigger says trigger');
SELECT pg_temp.check((SELECT origin FROM core.events WHERE id = :forged) = 'request',
  'a member calling emit_event directly, under another app''s name, says request');

SELECT pg_temp.as_server();
SELECT core.emit_event(:'ws', 'run', 'run.nightly.completed', 'workspace', :'ws', NULL, '{}'::jsonb) AS served \gset
RESET ROLE;
SELECT pg_temp.check((SELECT origin FROM core.events WHERE id = :served) = 'service',
  'an event the service role writes says service');

SELECT pg_temp.as_user(:'gus');
DO $$
BEGIN
  UPDATE core.events SET origin = 'trigger' WHERE origin = 'request';
  RAISE EXCEPTION 'FAILED: a member could change an event''s origin';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'ok  a member can''t change an event''s origin';
END $$;
DO $$
BEGIN
  INSERT INTO core.events (workspace_id, app, kind, origin)
  SELECT workspace_id, 'run', 'run.record.staged', 'trigger' FROM core.events LIMIT 1;
  RAISE EXCEPTION 'FAILED: a member could write core.events directly';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'ok  a member can''t write core.events directly';
END $$;
RESET ROLE;

DROP SCHEMA origin_test CASCADE;
