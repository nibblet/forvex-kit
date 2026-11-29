-- forvex-apps core, part 4: the event ledger, files, the AI cost ledger, connector links
-- and the admin audit log.
--
-- core.events is the cross-app ledger. It joins on ids only, never on address text. The
-- connector and later agents read it.
-- core.ai_calls has one row per model call, written only by the AI gateway in
-- forvex-apps-api, with cost_usd worked out at write time from ref.ai_prices (dated, so old
-- rows keep the price paid then).
-- core.connector_links holds a workspace's optional link to reecosystem (REcontrol OAuth).
-- It stores an encrypted refresh token and never any reecosystem data.
--
-- Retention (core.purge_old_logs, run daily by forvex-apps-api's cron):
--   ai_calls 400 days, usage_events 25 months, admin_audit_log 7 years,
--   file_purge_queue rows are deleted once the file is gone. events are kept.

BEGIN;

-- ---------------------------------------------------------------------------
-- 1. Events
-- ---------------------------------------------------------------------------

CREATE TABLE core.events (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  occurred_at timestamptz NOT NULL DEFAULT now(),
  workspace_id uuid NOT NULL REFERENCES core.workspaces (id) ON DELETE CASCADE,
  app text NOT NULL REFERENCES core.apps (key),
  actor_user_id uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  -- '<app>.<noun>.<verb>', for example 'scan.document.captured', 'build.estimate.sent'.
  kind text NOT NULL CHECK (kind ~ '^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*){2}$'),
  subject_type text,
  subject_id uuid,
  property_id uuid REFERENCES core.properties (id) ON DELETE SET NULL,
  payload jsonb NOT NULL DEFAULT '{}'::jsonb,
  -- Set when the connector pushed this somewhere: { provider, remote_type, remote_id }.
  external_ref jsonb
);
CREATE INDEX events_workspace_idx ON core.events (workspace_id, occurred_at DESC);
CREATE INDEX events_subject_idx ON core.events (subject_type, subject_id);
CREATE INDEX events_property_idx ON core.events (property_id) WHERE property_id IS NOT NULL;

CREATE FUNCTION core.emit_event(
  p_workspace_id uuid,
  p_app text,
  p_kind text,
  p_subject_type text DEFAULT NULL,
  p_subject_id uuid DEFAULT NULL,
  p_property_id uuid DEFAULT NULL,
  p_payload jsonb DEFAULT '{}'::jsonb
)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_id bigint;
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
  INSERT INTO core.events (workspace_id, app, actor_user_id, kind, subject_type, subject_id, property_id, payload)
  VALUES (p_workspace_id, p_app, auth.uid(), p_kind, p_subject_type, p_subject_id, p_property_id, coalesce(p_payload, '{}'::jsonb))
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

-- ---------------------------------------------------------------------------
-- 2. Files
-- ---------------------------------------------------------------------------

-- Storage paths are {workspace_id}/{app}/..., so account deletion can find a workspace's
-- files in any bucket.
CREATE TABLE core.files (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_id uuid NOT NULL REFERENCES core.workspaces (id) ON DELETE CASCADE,
  app text NOT NULL REFERENCES core.apps (key),
  property_id uuid REFERENCES core.properties (id) ON DELETE SET NULL,
  bucket text NOT NULL,
  path text NOT NULL,
  content_type text,
  size_bytes bigint CHECK (size_bytes IS NULL OR size_bytes >= 0),
  sha256 text,
  created_by uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (bucket, path),
  CHECK (split_part(path, '/', 1) = workspace_id::text AND split_part(path, '/', 2) = app)
);
CREATE INDEX files_workspace_idx ON core.files (workspace_id, app);
CREATE INDEX files_property_idx ON core.files (property_id) WHERE property_id IS NOT NULL;

-- ---------------------------------------------------------------------------
-- 3. AI cost ledger
-- ---------------------------------------------------------------------------

-- Prices per provider and model, dated. A price change is a new row, never an edit.
CREATE TABLE ref.ai_prices (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  provider text NOT NULL,
  model text NOT NULL,
  effective_from date NOT NULL,
  input_usd_per_mtok numeric(12, 6),
  cached_input_usd_per_mtok numeric(12, 6),
  output_usd_per_mtok numeric(12, 6),
  audio_usd_per_minute numeric(12, 6),
  usd_per_1k_chars numeric(12, 6),
  source_url text,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (provider, model, effective_from)
);

CREATE TABLE core.ai_calls (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  occurred_at timestamptz NOT NULL DEFAULT now(),
  app text NOT NULL REFERENCES core.apps (key),
  -- '<app>.<feature>', for example 'build.estimate', 'train.realtime_seller'.
  feature text NOT NULL,
  workspace_id uuid REFERENCES core.workspaces (id) ON DELETE SET NULL,
  user_id uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  tier text,
  provider text NOT NULL,
  model text NOT NULL,
  input_tokens integer NOT NULL DEFAULT 0,
  cached_input_tokens integer NOT NULL DEFAULT 0,
  output_tokens integer NOT NULL DEFAULT 0,
  audio_seconds numeric(10, 2) NOT NULL DEFAULT 0,
  characters integer NOT NULL DEFAULT 0,
  -- Null only when ref.ai_prices had no price for the model (the gateway logs a warning).
  cost_usd numeric(12, 6),
  price_id bigint REFERENCES ref.ai_prices (id),
  duration_ms integer,
  ok boolean NOT NULL DEFAULT true,
  error_code text,
  request_id text,
  usage_event_id bigint REFERENCES core.usage_events (id) ON DELETE SET NULL
);
CREATE INDEX ai_calls_workspace_day_idx ON core.ai_calls (workspace_id, occurred_at DESC);
CREATE INDEX ai_calls_app_day_idx ON core.ai_calls (app, occurred_at DESC);

-- Price row and cost for one call, at a given time.
CREATE FUNCTION core.ai_cost(
  p_provider text, p_model text, p_at timestamptz,
  p_input integer, p_cached integer, p_output integer, p_audio_seconds numeric, p_characters integer
)
RETURNS TABLE (price_id bigint, cost_usd numeric)
LANGUAGE sql
STABLE
SET search_path = core, ref, public
AS $$
  SELECT p.id,
         round((
           coalesce(p.input_usd_per_mtok, 0) * greatest(coalesce(p_input, 0) - coalesce(p_cached, 0), 0) / 1e6 +
           coalesce(p.cached_input_usd_per_mtok, p.input_usd_per_mtok, 0) * coalesce(p_cached, 0) / 1e6 +
           coalesce(p.output_usd_per_mtok, 0) * coalesce(p_output, 0) / 1e6 +
           coalesce(p.audio_usd_per_minute, 0) * coalesce(p_audio_seconds, 0) / 60 +
           coalesce(p.usd_per_1k_chars, 0) * coalesce(p_characters, 0) / 1e3
         )::numeric, 6)
  FROM ref.ai_prices p
  WHERE p.provider = p_provider AND p.model = p_model AND p.effective_from <= (p_at AT TIME ZONE 'UTC')::date
  ORDER BY p.effective_from DESC
  LIMIT 1;
$$;

-- The gateway's only write. Service role. Returns { id, cost_usd, priced }.
CREATE FUNCTION core.record_ai_call(
  p_app text, p_feature text, p_workspace_id uuid, p_user_id uuid,
  p_provider text, p_model text,
  p_input_tokens integer DEFAULT 0, p_cached_input_tokens integer DEFAULT 0, p_output_tokens integer DEFAULT 0,
  p_audio_seconds numeric DEFAULT 0, p_characters integer DEFAULT 0,
  p_duration_ms integer DEFAULT NULL, p_ok boolean DEFAULT true, p_error_code text DEFAULT NULL,
  p_request_id text DEFAULT NULL, p_usage_event_id bigint DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, ref, public
AS $$
DECLARE
  v_price bigint;
  v_cost numeric;
  v_id bigint;
BEGIN
  IF NOT core.is_service_role() THEN
    RAISE EXCEPTION 'Only the AI gateway records AI calls.' USING ERRCODE = '42501';
  END IF;
  SELECT c.price_id, c.cost_usd INTO v_price, v_cost
  FROM core.ai_cost(p_provider, p_model, now(), p_input_tokens, p_cached_input_tokens, p_output_tokens,
                    p_audio_seconds, p_characters) c;
  INSERT INTO core.ai_calls (app, feature, workspace_id, user_id, tier, provider, model, input_tokens, cached_input_tokens,
                             output_tokens, audio_seconds, characters, cost_usd, price_id, duration_ms, ok, error_code,
                             request_id, usage_event_id)
  VALUES (p_app, p_feature, p_workspace_id, p_user_id,
          CASE WHEN p_workspace_id IS NOT NULL THEN core.workspace_tier(p_workspace_id, p_app) END,
          p_provider, p_model, coalesce(p_input_tokens, 0), coalesce(p_cached_input_tokens, 0), coalesce(p_output_tokens, 0),
          coalesce(p_audio_seconds, 0), coalesce(p_characters, 0), v_cost, v_price, p_duration_ms, coalesce(p_ok, true),
          p_error_code, p_request_id, p_usage_event_id)
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('id', v_id, 'cost_usd', v_cost, 'priced', v_price IS NOT NULL);
END;
$$;

-- Today's AI dollars for a workspace against its app's daily cap (the safety valve).
CREATE FUNCTION core.ai_budget(p_workspace_id uuid, p_app text)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = core, public
AS $$
  SELECT jsonb_build_object(
    'spent_today_usd', coalesce((SELECT sum(c.cost_usd) FROM core.ai_calls c
                                 WHERE c.workspace_id = p_workspace_id
                                   AND c.occurred_at >= (core.period_start('day'))::timestamptz), 0),
    'cap_usd', (SELECT a.ai_daily_cap_usd FROM core.apps a WHERE a.key = p_app),
    'allowed', coalesce((SELECT sum(c.cost_usd) FROM core.ai_calls c
                         WHERE c.workspace_id = p_workspace_id
                           AND c.occurred_at >= (core.period_start('day'))::timestamptz), 0)
               < coalesce((SELECT a.ai_daily_cap_usd FROM core.apps a WHERE a.key = p_app), 'Infinity'::numeric)
  );
$$;

-- ---------------------------------------------------------------------------
-- 4. Connector links (optional, per workspace; see contracts/CONNECTOR.md)
-- ---------------------------------------------------------------------------

CREATE TABLE core.connector_links (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_id uuid NOT NULL REFERENCES core.workspaces (id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users (id) ON DELETE CASCADE,
  provider text NOT NULL CHECK (provider IN ('recontrol')),
  -- The remote side's ids, as opaque text. Never a foreign key.
  remote_user_id text,
  remote_workspace_id text,
  remote_workspace_name text,
  scope text NOT NULL,
  -- AES-256-GCM, key CONNECTOR_TOKEN_KEY in forvex-apps-api. Never readable by clients.
  refresh_token_ciphertext text,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'needs_reconnect', 'revoked')),
  contract_version text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  last_used_at timestamptz,
  UNIQUE (workspace_id, user_id, provider)
);
CREATE TRIGGER connector_links_touch BEFORE UPDATE ON core.connector_links FOR EACH ROW EXECUTE FUNCTION core.touch_updated_at();

-- What was pushed where. Both sides keep (app, workspace, object) references, never keys.
CREATE TABLE core.connector_refs (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  link_id uuid REFERENCES core.connector_links (id) ON DELETE SET NULL,
  workspace_id uuid NOT NULL REFERENCES core.workspaces (id) ON DELETE CASCADE,
  app text NOT NULL REFERENCES core.apps (key),
  local_type text NOT NULL,
  local_id uuid NOT NULL,
  provider text NOT NULL,
  remote_type text NOT NULL,
  remote_id text NOT NULL,
  pushed_at timestamptz NOT NULL DEFAULT now(),
  push_idempotency_key text NOT NULL,
  UNIQUE (provider, push_idempotency_key)
);
CREATE INDEX connector_refs_local_idx ON core.connector_refs (workspace_id, local_type, local_id);

-- ---------------------------------------------------------------------------
-- 5. Admin audit log
-- ---------------------------------------------------------------------------

CREATE TABLE core.admin_audit_log (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  occurred_at timestamptz NOT NULL DEFAULT now(),
  actor_user_id uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  workspace_id uuid REFERENCES core.workspaces (id) ON DELETE SET NULL,
  action text NOT NULL,
  resource_type text NOT NULL,
  resource_id text,
  before_state jsonb,
  after_state jsonb,
  reason text,
  ip_address inet,
  user_agent text
);
CREATE INDEX admin_audit_log_occurred_idx ON core.admin_audit_log (occurred_at DESC);

-- Platform admins grant an app to a workspace (internal apps, comps, support). Audited.
CREATE FUNCTION core.admin_grant_entitlement(p_workspace_id uuid, p_app text, p_tier text, p_source text, p_reason text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_before jsonb;
BEGIN
  IF NOT core.is_platform_admin() THEN
    RAISE EXCEPTION 'Unauthorized: platform admin required' USING ERRCODE = '42501';
  END IF;
  IF p_source NOT IN ('admin', 'internal') THEN
    RAISE EXCEPTION 'source must be admin or internal' USING ERRCODE = '22023';
  END IF;
  IF length(trim(coalesce(p_reason, ''))) < 10 THEN
    RAISE EXCEPTION 'Reason must be at least 10 characters' USING ERRCODE = '22023';
  END IF;
  SELECT to_jsonb(e) INTO v_before FROM core.entitlements e WHERE workspace_id = p_workspace_id AND app = p_app;
  INSERT INTO core.entitlements AS e (workspace_id, app, tier, source, enabled)
  VALUES (p_workspace_id, p_app, p_tier, p_source, true)
  ON CONFLICT (workspace_id, app) DO UPDATE
    SET tier = EXCLUDED.tier, source = EXCLUDED.source, enabled = true, closed_at = NULL, closed_reason = NULL;
  INSERT INTO core.admin_audit_log (actor_user_id, workspace_id, action, resource_type, resource_id, before_state, after_state, reason)
  VALUES (auth.uid(), p_workspace_id, 'grant_entitlement', 'entitlement', p_app, v_before,
          (SELECT to_jsonb(e) FROM core.entitlements e WHERE workspace_id = p_workspace_id AND app = p_app), p_reason);
END;
$$;

-- ---------------------------------------------------------------------------
-- 6. Retention
-- ---------------------------------------------------------------------------

CREATE FUNCTION core.purge_old_logs()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_ai integer;
  v_usage integer;
  v_audit integer;
BEGIN
  IF NOT core.is_service_role() THEN
    RAISE EXCEPTION 'Server only' USING ERRCODE = '42501';
  END IF;
  DELETE FROM core.ai_calls WHERE occurred_at < now() - interval '400 days';
  GET DIAGNOSTICS v_ai = ROW_COUNT;
  DELETE FROM core.usage_events WHERE occurred_at < now() - interval '25 months';
  GET DIAGNOSTICS v_usage = ROW_COUNT;
  DELETE FROM core.admin_audit_log WHERE occurred_at < now() - interval '7 years';
  GET DIAGNOSTICS v_audit = ROW_COUNT;
  DELETE FROM core.usage_counters WHERE period IN ('day', 'month') AND period_start < (now() - interval '25 months')::date;
  RETURN jsonb_build_object('ai_calls', v_ai, 'usage_events', v_usage, 'admin_audit_log', v_audit);
END;
$$;

-- ---------------------------------------------------------------------------
-- 7. Row-level security and grants
-- ---------------------------------------------------------------------------

ALTER TABLE core.events ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.files ENABLE ROW LEVEL SECURITY;
ALTER TABLE ref.ai_prices ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.ai_calls ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.connector_links ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.connector_refs ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.admin_audit_log ENABLE ROW LEVEL SECURITY;

CREATE POLICY events_read ON core.events FOR SELECT TO authenticated USING (core.has_role(workspace_id, 'viewer'));
CREATE POLICY files_read ON core.files FOR SELECT TO authenticated USING (core.has_role(workspace_id, 'viewer'));
CREATE POLICY files_insert ON core.files FOR INSERT TO authenticated
  WITH CHECK (core.has_role(workspace_id, 'member') AND created_by = auth.uid());
CREATE POLICY files_delete ON core.files FOR DELETE TO authenticated
  USING (core.has_role(workspace_id, 'admin') OR (created_by = auth.uid() AND core.has_role(workspace_id, 'member')));
CREATE POLICY ai_calls_read ON core.ai_calls FOR SELECT TO authenticated USING (core.is_platform_admin());
CREATE POLICY connector_links_read ON core.connector_links FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR core.has_role(workspace_id, 'admin'));
CREATE POLICY connector_refs_read ON core.connector_refs FOR SELECT TO authenticated USING (core.has_role(workspace_id, 'viewer'));
CREATE POLICY admin_audit_read ON core.admin_audit_log FOR SELECT TO authenticated USING (core.is_platform_admin());

GRANT SELECT ON core.events, core.files, core.ai_calls, core.connector_refs, core.admin_audit_log TO authenticated;
GRANT INSERT (workspace_id, app, property_id, bucket, path, content_type, size_bytes, sha256, created_by),
      DELETE ON core.files TO authenticated;
-- The ciphertext is never selectable by a client.
GRANT SELECT (id, workspace_id, user_id, provider, remote_user_id, remote_workspace_id, remote_workspace_name,
              scope, status, contract_version, created_at, updated_at, last_used_at)
  ON core.connector_links TO authenticated;
GRANT ALL ON core.events, core.files, core.ai_calls, core.connector_links, core.connector_refs, core.admin_audit_log TO service_role;
GRANT ALL ON ref.ai_prices TO service_role;

REVOKE ALL ON FUNCTION core.emit_event(uuid, text, text, text, uuid, uuid, jsonb) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.ai_cost(text, text, timestamptz, integer, integer, integer, numeric, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.record_ai_call(text, text, uuid, uuid, text, text, integer, integer, integer, numeric, integer, integer, boolean, text, text, bigint) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.ai_budget(uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.admin_grant_entitlement(uuid, text, text, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.purge_old_logs() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.emit_event(uuid, text, text, text, uuid, uuid, jsonb) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.ai_cost(text, text, timestamptz, integer, integer, integer, numeric, integer) TO service_role;
GRANT EXECUTE ON FUNCTION core.record_ai_call(text, text, uuid, uuid, text, text, integer, integer, integer, numeric, integer, integer, boolean, text, text, bigint) TO service_role;
GRANT EXECUTE ON FUNCTION core.ai_budget(uuid, text) TO service_role;
GRANT EXECUTE ON FUNCTION core.admin_grant_entitlement(uuid, text, text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION core.purge_old_logs() TO service_role;

COMMIT;
