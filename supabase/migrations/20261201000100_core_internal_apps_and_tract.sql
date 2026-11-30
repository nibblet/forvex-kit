-- forvex-apps core, part 7: internal apps (forVEX Run) and the census tract on properties.
--
-- core.apps.internal already exists (part 1): internal apps are hidden from people, and
-- core.start_workspace never makes a free entitlement for one. This part closes the rest:
--   * core.has_app(workspace, app): the second check every private policy makes, beside
--     core.has_role. An internal app counts only with an admin or internal entitlement.
--   * Nothing but an admin grant can give an internal app: no App Store product, no
--     entitlement from any other source.
--   * core.start_workspace refuses an internal app to a person with no entitled workspace,
--     before it writes anything, and opens the entitled workspace for one who has it.
--   * core.admin_create_workspace: a platform admin makes a team workspace (audited). Until
--     now a workspace only came from a first sign-in, and it was personal.
--   * The forVEX Run app row (internal, not self-serve, not sold).
--   * core.properties.tract_geoid: the 2020 Census tract (11-digit GEOID), stamped by the
--     server from the Census geocoder as a public_record fact with provider 'census'. People
--     cannot set it.

BEGIN;

-- ---------------------------------------------------------------------------
-- 1. core.has_app
-- ---------------------------------------------------------------------------

-- True when the workspace holds an open, enabled entitlement for the app and the caller is
-- in the workspace (or is the server). For an internal app the entitlement must come from an
-- admin grant. Outsiders always get false, so it cannot be used to probe workspaces.
CREATE FUNCTION core.has_app(p_workspace_id uuid, p_app text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = core, public
AS $$
  SELECT (core.is_service_role() OR core.has_role(p_workspace_id, 'viewer'))
     AND EXISTS (
       SELECT 1
       FROM core.entitlements e
       JOIN core.apps a ON a.key = e.app
       WHERE e.workspace_id = p_workspace_id
         AND e.app = p_app
         AND e.enabled
         AND e.closed_at IS NULL
         AND (NOT a.internal OR e.source IN ('admin', 'internal'))
     );
$$;

REVOKE ALL ON FUNCTION core.has_app(uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.has_app(uuid, text) TO authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2. Internal apps are never sold and never granted by anything but an admin
-- ---------------------------------------------------------------------------

CREATE FUNCTION core.refuse_internal_app_product()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = core, public
AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM core.apps WHERE key = NEW.app AND internal) THEN
    RAISE EXCEPTION 'Internal apps have no App Store products' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER app_products_not_internal BEFORE INSERT OR UPDATE ON core.app_products
  FOR EACH ROW EXECUTE FUNCTION core.refuse_internal_app_product();

CREATE FUNCTION core.refuse_unearned_internal_entitlement()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = core, public
AS $$
BEGIN
  IF NEW.source NOT IN ('admin', 'internal')
     AND EXISTS (SELECT 1 FROM core.apps WHERE key = NEW.app AND internal) THEN
    RAISE EXCEPTION 'An internal app is granted only by an admin' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER entitlements_internal_by_admin BEFORE INSERT OR UPDATE ON core.entitlements
  FOR EACH ROW EXECUTE FUNCTION core.refuse_unearned_internal_entitlement();

REVOKE ALL ON FUNCTION core.refuse_internal_app_product() FROM PUBLIC;
REVOKE ALL ON FUNCTION core.refuse_unearned_internal_entitlement() FROM PUBLIC;

-- ---------------------------------------------------------------------------
-- 3. core.start_workspace: internal apps only for entitled members
-- ---------------------------------------------------------------------------
-- Same as part 2 except the internal-app check right after the app lookup.

CREATE OR REPLACE FUNCTION core.start_workspace(p_app text, p_workspace_id uuid DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_app core.apps%ROWTYPE;
  v_email text;
  v_name text;
  v_ws uuid;
  v_account core.app_accounts%ROWTYPE;
  v_trial boolean := false;
  v_entitled uuid;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_app FROM core.apps WHERE key = p_app;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Unknown app' USING ERRCODE = '22023';
  END IF;

  -- Internal apps open only for a member of a workspace that holds the app, and before
  -- anything is written, so a stranger leaves no person, account or workspace behind.
  IF v_app.internal THEN
    SELECT m.workspace_id INTO v_entitled
    FROM core.workspace_members m
    JOIN core.entitlements e ON e.workspace_id = m.workspace_id AND e.app = p_app
    WHERE m.user_id = v_uid AND e.enabled AND e.closed_at IS NULL AND e.source IN ('internal', 'admin')
    ORDER BY (m.workspace_id = p_workspace_id) DESC NULLS LAST, m.created_at, m.workspace_id
    LIMIT 1;
    IF v_entitled IS NULL THEN
      RAISE EXCEPTION 'This app is not available' USING ERRCODE = '42501';
    END IF;
    p_workspace_id := v_entitled;
  END IF;

  SELECT u.email, coalesce(u.raw_user_meta_data ->> 'full_name', u.raw_user_meta_data ->> 'name')
    INTO v_email, v_name
  FROM auth.users u WHERE u.id = v_uid;

  INSERT INTO core.users (id, email, display_name)
  VALUES (v_uid, v_email, nullif(trim(v_name), ''))
  ON CONFLICT (id) DO UPDATE SET email = coalesce(EXCLUDED.email, core.users.email);

  -- One start at a time per person, so two apps opening at once make one workspace.
  PERFORM 1 FROM core.users WHERE id = v_uid FOR UPDATE;

  INSERT INTO core.app_accounts AS a (user_id, app)
  VALUES (v_uid, p_app)
  ON CONFLICT (user_id, app) DO UPDATE
    SET opened_at = CASE WHEN a.closed_at IS NULL THEN a.opened_at ELSE now() END,
        closed_at = NULL;
  SELECT * INTO v_account FROM core.app_accounts WHERE user_id = v_uid AND app = p_app;

  IF NOT EXISTS (SELECT 1 FROM core.workspace_members WHERE user_id = v_uid) THEN
    INSERT INTO core.workspaces (name, kind, owner_user_id)
    VALUES (coalesce(nullif(trim(v_name), '') || '''s workspace', 'My workspace'), 'personal', v_uid)
    RETURNING id INTO v_ws;
    INSERT INTO core.workspace_members (workspace_id, user_id, role) VALUES (v_ws, v_uid, 'owner');
    UPDATE core.users SET default_workspace_id = v_ws WHERE id = v_uid;
  END IF;

  SELECT m.workspace_id INTO v_ws
  FROM core.workspace_members m
  LEFT JOIN core.users u ON u.id = m.user_id
  WHERE m.user_id = v_uid
  ORDER BY (m.workspace_id = p_workspace_id) DESC NULLS LAST,
           (m.workspace_id = v_account.last_workspace_id) DESC NULLS LAST,
           (m.workspace_id = u.default_workspace_id) DESC NULLS LAST,
           m.created_at, m.workspace_id
  LIMIT 1;

  UPDATE core.app_accounts SET last_workspace_id = v_ws WHERE user_id = v_uid AND app = p_app;

  -- Internal apps open only with an entitlement an admin granted.
  IF NOT v_app.internal AND NOT EXISTS (
    SELECT 1 FROM core.entitlements WHERE workspace_id = v_ws AND app = p_app
  ) THEN
    v_trial := v_app.trial_days > 0 AND v_account.trial_started_at IS NULL
               AND core.has_role(v_ws, 'owner');
    INSERT INTO core.entitlements (workspace_id, app, tier, source, trial_tier, trial_ends_at)
    VALUES (v_ws, p_app, 'free', 'default',
            CASE WHEN v_trial THEN v_app.trial_tier END,
            CASE WHEN v_trial THEN now() + make_interval(days => v_app.trial_days) END)
    ON CONFLICT (workspace_id, app) DO NOTHING;
    IF v_trial THEN
      UPDATE core.app_accounts SET trial_started_at = now() WHERE user_id = v_uid AND app = p_app;
    END IF;
  END IF;

  -- Coming back after closing the app reopens the same row: no second trial.
  UPDATE core.entitlements
  SET enabled = true, closed_at = NULL, closed_reason = NULL
  WHERE workspace_id = v_ws AND app = p_app AND closed_reason = 'account_deleted';

  RETURN jsonb_build_object(
    'user', (SELECT jsonb_build_object('id', u.id, 'email', u.email, 'display_name', u.display_name,
                                       'time_zone', u.time_zone, 'platform_role', u.platform_role)
             FROM core.users u WHERE u.id = v_uid),
    'workspace_id', v_ws,
    'role', core.member_role(v_ws),
    'workspaces', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', w.id, 'name', w.name, 'kind', w.kind, 'role', m.role)
                                             ORDER BY w.name), '[]'::jsonb)
                   FROM core.workspace_members m JOIN core.workspaces w ON w.id = m.workspace_id
                   WHERE m.user_id = v_uid),
    'plan', core.rpc_workspace_plan(v_ws, p_app)
  );
END;
$$;

-- ---------------------------------------------------------------------------
-- 4. core.admin_create_workspace
-- ---------------------------------------------------------------------------

-- A platform admin makes a team workspace for a person, who becomes its owner. Audited.
CREATE FUNCTION core.admin_create_workspace(p_name text, p_owner_user_id uuid, p_reason text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_ws uuid;
BEGIN
  IF NOT core.is_platform_admin() THEN
    RAISE EXCEPTION 'Unauthorized: platform admin required' USING ERRCODE = '42501';
  END IF;
  IF length(trim(coalesce(p_reason, ''))) < 10 THEN
    RAISE EXCEPTION 'Reason must be at least 10 characters' USING ERRCODE = '22023';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM core.users WHERE id = p_owner_user_id) THEN
    RAISE EXCEPTION 'The owner must have signed in to a forVEX app first' USING ERRCODE = '22023';
  END IF;
  INSERT INTO core.workspaces (name, kind, owner_user_id)
  VALUES (trim(p_name), 'team', p_owner_user_id)
  RETURNING id INTO v_ws;
  INSERT INTO core.workspace_members (workspace_id, user_id, role) VALUES (v_ws, p_owner_user_id, 'owner');
  INSERT INTO core.admin_audit_log (actor_user_id, workspace_id, action, resource_type, resource_id, before_state, after_state, reason)
  VALUES (auth.uid(), v_ws, 'create_workspace', 'workspace', v_ws::text, NULL,
          (SELECT to_jsonb(w) FROM core.workspaces w WHERE w.id = v_ws), p_reason);
  RETURN v_ws;
END;
$$;

REVOKE ALL ON FUNCTION core.admin_create_workspace(text, uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.admin_create_workspace(text, uuid, text) TO authenticated;

-- ---------------------------------------------------------------------------
-- 5. forVEX Run
-- ---------------------------------------------------------------------------

-- Private business app. Never sold, never self-serve, no AI cap (Paul, 2026-11-30). Run's own
-- first migration sets plan_fn and purge_fn, as every app does (ADOPTING.md).
INSERT INTO core.apps (key, name, bundle_ids, self_serve, internal, trial_tier, trial_days, ai_daily_cap_usd,
                       schemas, workspace_buckets, plan_fn, purge_fn)
VALUES ('run', 'forVEX Run', '{}', false, true, NULL, 0, NULL, '{pipeline,operate,kpi,sense}', '{run-files}', NULL, NULL);

-- ---------------------------------------------------------------------------
-- 6. Census tract on properties
-- ---------------------------------------------------------------------------

-- The 2020 Census tract GEOID: state (2) + county (3) + tract (6). Market data in ref is keyed
-- by it; ZIP comes from the address. Neighborhoods are private and stay out of core.
ALTER TABLE core.properties
  ADD COLUMN tract_geoid text CHECK (tract_geoid IS NULL OR tract_geoid ~ '^[0-9]{11}$');
CREATE INDEX properties_tract_idx ON core.properties (tract_geoid) WHERE tract_geoid IS NOT NULL;

-- tract_geoid joins the fact fields (the list from 20261130130000 plus tract_geoid) and the
-- fields that are columns on core.properties.
ALTER TABLE core.property_facts DROP CONSTRAINT property_facts_field_check;
ALTER TABLE core.property_facts ADD CONSTRAINT property_facts_field_check CHECK (field IN (
  'beds', 'baths', 'sqft', 'year_built', 'lot_sqft', 'property_type', 'county', 'apn', 'latitude', 'longitude',
  'stories', 'roof_type', 'foundation_type', 'exterior_type', 'architecture_style', 'heating', 'cooling',
  'subdivision', 'zoning', 'legal_description', 'owner_occupied', 'tract_geoid'));

CREATE OR REPLACE FUNCTION core.property_fact_column_type(p_field text)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = core, public
AS $$
  SELECT CASE p_field
    WHEN 'beds' THEN 'numeric' WHEN 'baths' THEN 'numeric' WHEN 'stories' THEN 'numeric'
    WHEN 'sqft' THEN 'integer' WHEN 'year_built' THEN 'integer' WHEN 'lot_sqft' THEN 'integer'
    WHEN 'latitude' THEN 'double precision' WHEN 'longitude' THEN 'double precision'
    WHEN 'property_type' THEN 'text' WHEN 'county' THEN 'text' WHEN 'apn' THEN 'text'
    WHEN 'tract_geoid' THEN 'text'
    ELSE NULL END;
$$;

-- The tract comes only from the census geocoder, run by the server: source public_record,
-- provider census.
CREATE FUNCTION core.tract_from_census_only()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = core, public
AS $$
BEGIN
  IF NEW.field = 'tract_geoid' AND (NEW.source <> 'public_record' OR NEW.provider IS DISTINCT FROM 'census') THEN
    RAISE EXCEPTION 'The tract is set only from the census geocoder' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER property_facts_tract_source BEFORE INSERT ON core.property_facts
  FOR EACH ROW EXECUTE FUNCTION core.tract_from_census_only();

REVOKE ALL ON FUNCTION core.tract_from_census_only() FROM PUBLIC;

COMMIT;
