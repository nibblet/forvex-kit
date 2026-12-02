-- forvex-apps core: reserve AI capacity before a model call, settle it after (outside review,
-- Dec 2 2026).
--
-- The gateway checked the free meter (core.check_limit) and the daily dollar cap
-- (core.ai_budget), called the model, and recorded usage afterwards with enforcement off. Two
-- requests at once could both pass both checks and both spend: the last free use twice, or past
-- the $5 cap.
--
-- core.reserve_ai takes the decision under a lock: for the workspace (the cap and workspace
-- meters) and for the person (per-person meters), it counts open reservations as already spent,
-- and writes one before returning. core.settle_ai closes it after the call: on success it records
-- the meter (core.record_usage) and the reservation stops counting either way. The dollars are
-- still core.record_ai_call's, at the real price; a reservation holds only an estimate meanwhile.
-- A reservation that is never settled (a crashed request) stops counting after 10 minutes.
--
-- core.check_limit, core.record_usage and core.ai_budget are unchanged, so callers that don't use
-- reservations behave as before.

BEGIN;

CREATE TABLE core.ai_reservations (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  app text NOT NULL REFERENCES core.apps (key),
  feature text NOT NULL,
  workspace_id uuid NOT NULL REFERENCES core.workspaces (id) ON DELETE CASCADE,
  user_id uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  -- The meter this call spends, or null for a call with only the dollar cap.
  meter text,
  idempotency_key text,
  -- Held against the daily cap until settled: an estimate, not the price paid.
  reserved_usd numeric(12, 6) NOT NULL DEFAULT 0 CHECK (reserved_usd >= 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL DEFAULT now() + interval '10 minutes',
  settled_at timestamptz,
  ok boolean,
  usage_event_id bigint REFERENCES core.usage_events (id) ON DELETE SET NULL,
  CHECK ((meter IS NULL) OR (idempotency_key IS NOT NULL AND length(idempotency_key) > 0))
);
CREATE INDEX ai_reservations_open_idx ON core.ai_reservations (workspace_id, expires_at) WHERE settled_at IS NULL;
CREATE INDEX ai_reservations_user_open_idx ON core.ai_reservations (user_id, app, meter) WHERE settled_at IS NULL;

ALTER TABLE core.ai_reservations ENABLE ROW LEVEL SECURITY;
GRANT ALL ON core.ai_reservations TO service_role;

-- Decides and holds, atomically. Service role only.
-- { allowed, reservation_id?, reason?, limit?, budget? }; reason is not_entitled, limit_reached
-- or daily_cap. A meter's idempotency key that already has a usage event (the same action asked
-- again) spends nothing more on the meter.
CREATE FUNCTION core.reserve_ai(
  p_workspace_id uuid,
  p_user_id uuid,
  p_app text,
  p_feature text,
  p_meter text DEFAULT NULL,
  p_idempotency_key text DEFAULT NULL,
  p_reserve_usd numeric DEFAULT 0.05
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_limit jsonb;
  v_rule core.plan_limits%ROWTYPE;
  v_open integer := 0;
  v_spent numeric;
  v_held numeric;
  v_cap numeric;
  v_id bigint;
  v_paid boolean := false;
BEGIN
  IF NOT core.is_service_role() THEN
    RAISE EXCEPTION 'Only the AI gateway reserves AI calls.' USING ERRCODE = '42501';
  END IF;
  IF p_meter IS NOT NULL AND coalesce(length(p_idempotency_key), 0) = 0 THEN
    RAISE EXCEPTION 'A metered call needs an idempotency key' USING ERRCODE = '22023';
  END IF;
  -- Workspace first, then person, always in that order: no two reservations deadlock.
  PERFORM pg_advisory_xact_lock(hashtextextended('core.ai:workspace:' || p_workspace_id::text, 0));
  IF p_user_id IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended('core.ai:user:' || p_user_id::text, 0));
  END IF;

  IF p_meter IS NOT NULL THEN
    v_paid := EXISTS (SELECT 1 FROM core.usage_events WHERE app = p_app AND idempotency_key = p_idempotency_key);
    IF v_paid THEN
      v_limit := core.check_limit(p_workspace_id, p_user_id, p_app, p_meter, 0);
    ELSE
      SELECT * INTO v_rule FROM core.plan_limits
      WHERE app = p_app AND tier = core.workspace_tier(p_workspace_id, p_app) AND meter = p_meter;
      -- Open reservations on the same meter and subject count as used.
      SELECT count(*) INTO v_open FROM core.ai_reservations r
      WHERE r.app = p_app AND r.meter = p_meter AND r.settled_at IS NULL AND r.expires_at > now()
        AND CASE WHEN v_rule.per = 'user' THEN r.user_id = p_user_id ELSE r.workspace_id = p_workspace_id END;
      v_limit := core.check_limit(p_workspace_id, p_user_id, p_app, p_meter, 1 + v_open);
    END IF;
    IF (v_limit ->> 'allowed')::boolean IS NOT TRUE THEN
      RETURN jsonb_build_object('allowed', false, 'reason', coalesce(v_limit ->> 'reason', 'limit_reached'), 'limit', v_limit);
    END IF;
  ELSIF core.workspace_tier(p_workspace_id, p_app) IS NULL THEN
    RETURN jsonb_build_object('allowed', false, 'reason', 'not_entitled');
  END IF;

  SELECT coalesce(sum(c.cost_usd), 0) INTO v_spent FROM core.ai_calls c
  WHERE c.workspace_id = p_workspace_id AND c.occurred_at >= (core.period_start('day'))::timestamptz;
  SELECT coalesce(sum(r.reserved_usd), 0) INTO v_held FROM core.ai_reservations r
  WHERE r.workspace_id = p_workspace_id AND r.settled_at IS NULL AND r.expires_at > now();
  SELECT a.ai_daily_cap_usd INTO v_cap FROM core.apps a WHERE a.key = p_app;
  IF v_cap IS NOT NULL AND v_spent + v_held + greatest(coalesce(p_reserve_usd, 0), 0) > v_cap THEN
    RETURN jsonb_build_object('allowed', false, 'reason', 'daily_cap',
      'budget', jsonb_build_object('spent_today_usd', v_spent, 'held_usd', v_held, 'cap_usd', v_cap));
  END IF;

  INSERT INTO core.ai_reservations (app, feature, workspace_id, user_id, meter, idempotency_key, reserved_usd)
  VALUES (p_app, p_feature, p_workspace_id, p_user_id, CASE WHEN v_paid THEN NULL ELSE p_meter END,
          CASE WHEN v_paid THEN NULL ELSE p_idempotency_key END, greatest(coalesce(p_reserve_usd, 0), 0))
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('allowed', true, 'reservation_id', v_id, 'limit', v_limit, 'already_metered', v_paid);
END;
$$;

-- Closes a reservation. On success with a meter, records the usage (it was reserved, so it is
-- recorded even if a plan change since took the slot). Idempotent: a second settle returns the
-- first result. Service role only. { settled, usage_event_id?, limit? }
CREATE FUNCTION core.settle_ai(p_reservation_id bigint, p_ok boolean, p_metadata jsonb DEFAULT '{}'::jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  r core.ai_reservations%ROWTYPE;
  v_usage jsonb := NULL;
  v_event bigint;
BEGIN
  IF NOT core.is_service_role() THEN
    RAISE EXCEPTION 'Only the AI gateway settles AI calls.' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO r FROM core.ai_reservations WHERE id = p_reservation_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'No such reservation' USING ERRCODE = 'P0002';
  END IF;
  IF r.settled_at IS NOT NULL THEN
    RETURN jsonb_build_object('settled', true, 'duplicate', true, 'ok', r.ok, 'usage_event_id', r.usage_event_id);
  END IF;
  IF p_ok AND r.meter IS NOT NULL THEN
    v_usage := core.record_usage(r.workspace_id, r.user_id, r.app, r.meter, r.idempotency_key, 1,
                                 coalesce(p_metadata, '{}'::jsonb) || jsonb_build_object('feature', r.feature), false);
    v_event := nullif(v_usage ->> 'usage_event_id', '')::bigint;
  END IF;
  UPDATE core.ai_reservations SET settled_at = now(), ok = coalesce(p_ok, false), usage_event_id = v_event WHERE id = r.id;
  RETURN jsonb_build_object('settled', true, 'ok', coalesce(p_ok, false), 'usage_event_id', v_event, 'limit', v_usage);
END;
$$;

REVOKE ALL ON FUNCTION core.reserve_ai(uuid, uuid, text, text, text, text, numeric) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.settle_ai(bigint, boolean, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.reserve_ai(uuid, uuid, text, text, text, text, numeric) TO service_role;
GRANT EXECUTE ON FUNCTION core.settle_ai(bigint, boolean, jsonb) TO service_role;

-- Settled reservations are bookkeeping; keep a week.
CREATE OR REPLACE FUNCTION core.purge_ai_reservations()
RETURNS integer
LANGUAGE sql
SECURITY DEFINER
SET search_path = core, public
AS $$
  WITH gone AS (
    DELETE FROM core.ai_reservations
    WHERE (settled_at IS NOT NULL AND settled_at < now() - interval '7 days')
       OR (settled_at IS NULL AND expires_at < now() - interval '7 days')
    RETURNING 1)
  SELECT count(*)::integer FROM gone;
$$;
REVOKE ALL ON FUNCTION core.purge_ai_reservations() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.purge_ai_reservations() TO service_role;

COMMIT;
