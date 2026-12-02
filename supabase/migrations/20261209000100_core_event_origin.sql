-- forvex-apps core: say how each event was written, so an app can tell an event another app's
-- own code wrote from one a person sent by hand (outside review, Dec 2 2026).
--
-- core.emit_event lets any member of a workspace write an event under any app's name: it checks
-- membership, not authority for p_app. That is fine for a log, but not for an app that changes
-- its own data on another app's event (Deal moving a deal on run.record.staged). A member could
-- call core.emit_event directly and move deals as if Run had.
--
-- Every event now records its origin:
--   trigger  written by an app's trigger, in the same transaction as the write it records (the
--            person had to make that write, under that app's row-level security);
--   service  written by the service role (a forvex-apps server route or job);
--   request  a person (or an agent token) calling core.emit_event directly.
-- Events from before this migration have no origin (NULL).
--
-- Rule for consumers: an app that changes its own data because of another app's event reads only
-- events whose origin is 'trigger' or 'service'. A 'request' event is a claim, not a fact.
-- Nothing here changes how an app calls core.emit_event.

BEGIN;

ALTER TABLE core.events ADD COLUMN origin text CHECK (origin IN ('trigger', 'service', 'request'));
COMMENT ON COLUMN core.events.origin IS
  'How the event was written: trigger (an app''s own trigger), service (service role) or request (a direct call). NULL before 20261209000100.';

CREATE OR REPLACE FUNCTION core.emit_event(
  p_workspace_id uuid,
  p_app text,
  p_kind text,
  p_subject_type text DEFAULT NULL,
  p_subject_id uuid DEFAULT NULL,
  p_property_id uuid DEFAULT NULL,
  p_payload jsonb DEFAULT '{}'::jsonb,
  p_subject_revision integer DEFAULT NULL,
  p_actor_agent text DEFAULT NULL
)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_id bigint;
  v_origin text;
BEGIN
  IF NOT (core.has_role(p_workspace_id, 'member') OR core.is_service_role()) THEN
    RAISE EXCEPTION 'Not a member of this workspace' USING ERRCODE = '42501';
  END IF;
  IF split_part(p_kind, '.', 1) <> p_app THEN
    RAISE EXCEPTION 'An event kind starts with its app' USING ERRCODE = '22023';
  END IF;
  IF p_property_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM core.properties WHERE id = p_property_id AND workspace_id = p_workspace_id
  ) THEN
    RAISE EXCEPTION 'Property not in this workspace' USING ERRCODE = '22023';
  END IF;
  IF octet_length(coalesce(p_payload, '{}'::jsonb)::text) > 8192 THEN
    RAISE EXCEPTION 'Event payloads stay under 8 KB: send ids, not documents' USING ERRCODE = '22023';
  END IF;
  -- A trigger is the app's own code running on a write the person was allowed to make. A person
  -- can't reach this function at trigger depth any other way: PostgREST calls it at depth 0.
  v_origin := CASE
    WHEN pg_trigger_depth() > 0 THEN 'trigger'
    WHEN core.is_service_role() THEN 'service'
    ELSE 'request'
  END;
  INSERT INTO core.events (workspace_id, app, actor_user_id, actor_agent, kind, subject_type, subject_id,
                           subject_revision, property_id, payload, origin)
  VALUES (p_workspace_id, p_app, auth.uid(), coalesce(core.current_agent(), nullif(trim(p_actor_agent), '')), p_kind,
          p_subject_type, p_subject_id, p_subject_revision, p_property_id, coalesce(p_payload, '{}'::jsonb), v_origin)
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

REVOKE ALL ON FUNCTION core.emit_event(uuid, text, text, text, uuid, uuid, jsonb, integer, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.emit_event(uuid, text, text, text, uuid, uuid, jsonb, integer, text) TO authenticated, service_role;

COMMIT;
