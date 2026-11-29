-- forvex-apps core, part 2: entitlements, App Store billing, plan limits and usage.
--
-- A workspace is what is entitled to an app: the workspace pays and its members benefit.
-- Plan, trial and billing state are real columns. jsonb (features) holds feature flags only,
-- for example {"readvise_link": true}.
--
-- Billing is the App Store only for now. forvex-apps-api verifies every signed transaction
-- and App Store Server Notification against Apple's root certificate, then calls
-- core.apply_app_store_subscription as the service role. Nothing else writes billing state.
--
-- Free-with-limits is data: core.plan_limits says how many of a meter each tier allows per
-- period. forvex-apps-api asks core.check_limit before it spends money, and records the
-- action with core.record_usage, which enforces the limit atomically.

BEGIN;

-- ---------------------------------------------------------------------------
-- 1. Entitlements
-- ---------------------------------------------------------------------------

CREATE TABLE core.entitlements (
  workspace_id uuid NOT NULL REFERENCES core.workspaces (id) ON DELETE CASCADE,
  app text NOT NULL REFERENCES core.apps (key) ON DELETE CASCADE,
  enabled boolean NOT NULL DEFAULT true,
  -- The tier granted while billing is live (or by an admin). 'free' when nothing is bought.
  tier text NOT NULL DEFAULT 'free',
  -- Where the tier comes from.
  source text NOT NULL DEFAULT 'default' CHECK (source IN ('default', 'app_store', 'admin', 'internal')),
  trial_tier text,
  trial_ends_at timestamptz,
  billing_status text CHECK (billing_status IN ('active', 'grace_period', 'billing_retry', 'expired', 'revoked')),
  billing_expires_at timestamptz,
  billing_product_id text,
  billing_period text CHECK (billing_period IN ('monthly', 'yearly', 'lifetime')),
  -- Members allowed. Null uses the tier's 'seats' limit in core.plan_limits.
  seats integer CHECK (seats IS NULL OR seats > 0),
  features jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(features) = 'object'),
  closed_at timestamptz,
  closed_reason text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (workspace_id, app)
);
CREATE INDEX entitlements_app_idx ON core.entitlements (app);
CREATE TRIGGER entitlements_touch BEFORE UPDATE ON core.entitlements FOR EACH ROW EXECUTE FUNCTION core.touch_updated_at();

-- App Store products are data, so a new product is an INSERT.
CREATE TABLE core.app_products (
  product_id text PRIMARY KEY,
  app text NOT NULL REFERENCES core.apps (key) ON DELETE CASCADE,
  tier text NOT NULL CHECK (tier <> 'free'),
  period text NOT NULL CHECK (period IN ('monthly', 'yearly', 'lifetime')),
  kind text NOT NULL CHECK (kind IN ('subscription', 'non_consumable')),
  CHECK ((kind = 'non_consumable') = (period = 'lifetime'))
);

-- One row per App Store original transaction, for every app. Later notifications carry no
-- user, so this is how they find their workspace. The row outlives the workspace (SET NULL)
-- so a late renewal after an account deletion can still be matched.
CREATE TABLE core.subscriptions (
  original_transaction_id text PRIMARY KEY,
  app text NOT NULL REFERENCES core.apps (key),
  workspace_id uuid REFERENCES core.workspaces (id) ON DELETE SET NULL,
  purchased_by uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  bundle_id text NOT NULL,
  product_id text NOT NULL,
  tier text NOT NULL,
  period text NOT NULL CHECK (period IN ('monthly', 'yearly', 'lifetime')),
  status text NOT NULL CHECK (status IN ('active', 'grace_period', 'billing_retry', 'expired', 'revoked')),
  expires_at timestamptz,
  last_transaction_id text,
  last_notification_type text,
  environment text NOT NULL DEFAULT 'Production',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX subscriptions_workspace_idx ON core.subscriptions (workspace_id, app);
CREATE TRIGGER subscriptions_touch BEFORE UPDATE ON core.subscriptions FOR EACH ROW EXECUTE FUNCTION core.touch_updated_at();

-- ---------------------------------------------------------------------------
-- 2. Plan limits (data, not code)
-- ---------------------------------------------------------------------------

-- limit_value null is unlimited. A meter with no row for a tier is not limited for it.
-- per 'user' counts the person across every workspace (lifetime allowances must be per
-- person, or a new workspace would reset them). per 'workspace' counts the workspace.
CREATE TABLE core.plan_limits (
  app text NOT NULL REFERENCES core.apps (key) ON DELETE CASCADE,
  tier text NOT NULL,
  meter text NOT NULL CHECK (meter ~ '^[a-z][a-z0-9_]*\.[a-z][a-z0-9_]*$'),
  limit_value integer CHECK (limit_value IS NULL OR limit_value >= 0),
  period text NOT NULL CHECK (period IN ('day', 'month', 'lifetime')),
  per text NOT NULL DEFAULT 'workspace' CHECK (per IN ('workspace', 'user')),
  PRIMARY KEY (app, tier, meter)
);

-- ---------------------------------------------------------------------------
-- 3. Usage
-- ---------------------------------------------------------------------------

-- One row per paid action. Retention: 25 months (core.purge_old_logs); the counters below
-- keep the totals.
CREATE TABLE core.usage_events (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  app text NOT NULL REFERENCES core.apps (key),
  meter text NOT NULL,
  workspace_id uuid REFERENCES core.workspaces (id) ON DELETE SET NULL,
  user_id uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  quantity integer NOT NULL DEFAULT 1 CHECK (quantity > 0),
  idempotency_key text NOT NULL,
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  occurred_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (app, idempotency_key)
);
CREATE INDEX usage_events_workspace_idx ON core.usage_events (workspace_id, app, meter, occurred_at DESC);

-- Rolling totals, so a limit check is one row read. period_start is the first day of the
-- month, the day itself, or 1970-01-01 for lifetime. subject is a workspace or a person.
CREATE TABLE core.usage_counters (
  app text NOT NULL REFERENCES core.apps (key) ON DELETE CASCADE,
  meter text NOT NULL,
  per text NOT NULL CHECK (per IN ('workspace', 'user')),
  subject_id uuid NOT NULL,
  period text NOT NULL CHECK (period IN ('day', 'month', 'lifetime')),
  period_start date NOT NULL,
  quantity integer NOT NULL DEFAULT 0,
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (app, meter, per, subject_id, period, period_start)
);

CREATE FUNCTION core.period_start(p_period text, p_at timestamptz DEFAULT now())
RETURNS date
LANGUAGE sql
IMMUTABLE
SET search_path = core, public
AS $$
  SELECT CASE p_period
    WHEN 'day' THEN (p_at AT TIME ZONE 'UTC')::date
    WHEN 'month' THEN date_trunc('month', p_at AT TIME ZONE 'UTC')::date
    ELSE DATE '1970-01-01'
  END;
$$;

-- ---------------------------------------------------------------------------
-- 4. The tier a workspace is on now
-- ---------------------------------------------------------------------------

-- Paid and live beats trial; trial beats free. Grace period and billing retry keep access
-- past the period end (Apple sends EXPIRED when they end). Admin and internal grants hold
-- until switched off. A closed or disabled entitlement is no access at all (null).
CREATE FUNCTION core.effective_tier(e core.entitlements, p_now timestamptz DEFAULT now())
RETURNS text
LANGUAGE plpgsql
STABLE
SET search_path = core, public
AS $$
BEGIN
  IF e IS NULL OR NOT e.enabled OR e.closed_at IS NOT NULL THEN
    RETURN NULL;
  END IF;
  IF e.source IN ('admin', 'internal') THEN
    RETURN e.tier;
  END IF;
  IF e.source = 'app_store' AND e.billing_status IN ('active', 'grace_period', 'billing_retry')
     AND (e.billing_expires_at IS NULL OR e.billing_expires_at > p_now OR e.billing_status <> 'active') THEN
    RETURN e.tier;
  END IF;
  IF e.trial_tier IS NOT NULL AND e.trial_ends_at > p_now THEN
    RETURN e.trial_tier;
  END IF;
  RETURN 'free';
END;
$$;

CREATE FUNCTION core.workspace_tier(p_workspace_id uuid, p_app text)
RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = core, public
AS $$
  SELECT core.effective_tier(e) FROM core.entitlements e WHERE e.workspace_id = p_workspace_id AND e.app = p_app;
$$;

-- What the app shows on its Plan row, for a workspace the caller belongs to.
CREATE FUNCTION core.rpc_workspace_plan(p_workspace_id uuid, p_app text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  e core.entitlements%ROWTYPE;
BEGIN
  IF NOT (core.has_role(p_workspace_id, 'viewer') OR core.is_service_role()) THEN
    RAISE EXCEPTION 'Not a member of this workspace' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO e FROM core.entitlements WHERE workspace_id = p_workspace_id AND app = p_app;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('app', p_app, 'workspace_id', p_workspace_id, 'tier', NULL, 'enabled', false);
  END IF;
  RETURN jsonb_build_object(
    'app', p_app,
    'workspace_id', p_workspace_id,
    'enabled', e.enabled AND e.closed_at IS NULL,
    'tier', core.effective_tier(e),
    'purchased_tier', CASE WHEN e.source = 'app_store' THEN e.tier END,
    'source', e.source,
    'trial', e.trial_tier IS NOT NULL AND e.trial_ends_at > now() AND core.effective_tier(e) = e.trial_tier,
    'trial_ends_at', e.trial_ends_at,
    'billing_status', e.billing_status,
    'renews_at', e.billing_expires_at,
    'period', e.billing_period,
    'features', e.features
  );
END;
$$;

-- ---------------------------------------------------------------------------
-- 5. First sign-in: the one start-workspace call (no trigger)
-- ---------------------------------------------------------------------------

-- Every app calls this after every sign-in. Safe to repeat. It:
--   * creates core.users from auth.users the first time,
--   * opens the person's account for this app (reopens a closed one),
--   * creates a personal workspace (owner) when the person belongs to none,
--   * picks the workspace: p_workspace_id if given and the person is in it, else the one
--     last used in this app, else the default, else the oldest,
--   * makes sure that workspace has an entitlement for the app (free, plus the app's trial
--     once per person),
-- and returns the person, the workspace, every workspace they can switch to, and the plan.
CREATE FUNCTION core.start_workspace(p_app text, p_workspace_id uuid DEFAULT NULL)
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
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_app FROM core.apps WHERE key = p_app;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Unknown app' USING ERRCODE = '22023';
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
-- 6. App Store (service role only, after Apple's signature is verified)
-- ---------------------------------------------------------------------------

-- p_workspace_id (the purchase's appAccountToken) is used only the first time an original
-- transaction is seen; after that the stored workspace wins, so a later notification can't
-- move a subscription. The product decides the app and the tier. Returns
-- { app, workspace_id, tier, status } or { workspace_id: null } when nothing matched.
CREATE FUNCTION core.apply_app_store_subscription(
  p_original_transaction_id text,
  p_workspace_id uuid,
  p_purchased_by uuid,
  p_bundle_id text,
  p_product_id text,
  p_status text,
  p_expires_at timestamptz,
  p_transaction_id text,
  p_notification_type text,
  p_environment text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_product core.app_products%ROWTYPE;
  v_ws uuid;
BEGIN
  IF NOT core.is_service_role() THEN
    RAISE EXCEPTION 'Only the billing server can record App Store purchases.' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_product FROM core.app_products WHERE product_id = p_product_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('workspace_id', NULL, 'error', 'unknown_product');
  END IF;
  IF NOT EXISTS (SELECT 1 FROM core.apps WHERE key = v_product.app AND p_bundle_id = ANY (bundle_ids)) THEN
    RETURN jsonb_build_object('workspace_id', NULL, 'error', 'bundle_mismatch');
  END IF;

  SELECT s.workspace_id INTO v_ws FROM core.subscriptions s
  WHERE s.original_transaction_id = p_original_transaction_id FOR UPDATE;

  IF NOT FOUND THEN
    IF p_workspace_id IS NULL OR NOT EXISTS (SELECT 1 FROM core.workspaces WHERE id = p_workspace_id) THEN
      RETURN jsonb_build_object('workspace_id', NULL, 'error', 'unknown_workspace');
    END IF;
    v_ws := p_workspace_id;
    INSERT INTO core.subscriptions (original_transaction_id, app, workspace_id, purchased_by, bundle_id, product_id,
                                    tier, period, status, expires_at, last_transaction_id, last_notification_type, environment)
    VALUES (p_original_transaction_id, v_product.app, v_ws, p_purchased_by, p_bundle_id, p_product_id,
            v_product.tier, v_product.period, p_status, p_expires_at, p_transaction_id, p_notification_type,
            coalesce(p_environment, 'Production'));
  ELSE
    UPDATE core.subscriptions
    SET product_id = p_product_id, tier = v_product.tier, period = v_product.period, status = p_status,
        expires_at = p_expires_at, last_transaction_id = coalesce(p_transaction_id, last_transaction_id),
        last_notification_type = coalesce(p_notification_type, last_notification_type),
        purchased_by = coalesce(purchased_by, p_purchased_by)
    WHERE original_transaction_id = p_original_transaction_id;
  END IF;

  IF v_ws IS NULL THEN
    -- The workspace was deleted; the record stays for matching, nothing to grant.
    RETURN jsonb_build_object('workspace_id', NULL, 'app', v_product.app, 'status', p_status);
  END IF;

  INSERT INTO core.entitlements AS e (workspace_id, app, tier, source, billing_status, billing_expires_at,
                                      billing_product_id, billing_period)
  VALUES (v_ws, v_product.app, v_product.tier, 'app_store', p_status, p_expires_at, p_product_id, v_product.period)
  ON CONFLICT (workspace_id, app) DO UPDATE
    SET tier = CASE WHEN e.source IN ('admin', 'internal') THEN e.tier ELSE EXCLUDED.tier END,
        source = CASE WHEN e.source IN ('admin', 'internal') THEN e.source ELSE 'app_store' END,
        billing_status = EXCLUDED.billing_status,
        billing_expires_at = EXCLUDED.billing_expires_at,
        billing_product_id = EXCLUDED.billing_product_id,
        billing_period = EXCLUDED.billing_period;

  RETURN jsonb_build_object(
    'app', v_product.app,
    'workspace_id', v_ws,
    'tier', core.workspace_tier(v_ws, v_product.app),
    'status', p_status
  );
END;
$$;

-- ---------------------------------------------------------------------------
-- 7. Limits
-- ---------------------------------------------------------------------------

-- What the workspace's tier allows for a meter and how much is left. Read-only.
-- { allowed, tier, limit, used, remaining, period, per, resets_at }; limit null is unlimited.
CREATE FUNCTION core.check_limit(p_workspace_id uuid, p_user_id uuid, p_app text, p_meter text, p_quantity integer DEFAULT 1)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_tier text;
  v_limit core.plan_limits%ROWTYPE;
  v_used integer := 0;
  v_subject uuid;
BEGIN
  IF NOT core.is_service_role() AND NOT (core.has_role(p_workspace_id, 'viewer') AND p_user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501';
  END IF;
  v_tier := core.workspace_tier(p_workspace_id, p_app);
  IF v_tier IS NULL THEN
    RETURN jsonb_build_object('allowed', false, 'reason', 'not_entitled', 'tier', NULL, 'meter', p_meter);
  END IF;
  SELECT * INTO v_limit FROM core.plan_limits WHERE app = p_app AND tier = v_tier AND meter = p_meter;
  IF NOT FOUND OR v_limit.limit_value IS NULL THEN
    RETURN jsonb_build_object('allowed', true, 'tier', v_tier, 'meter', p_meter, 'limit', NULL,
                              'used', NULL, 'remaining', NULL, 'period', v_limit.period);
  END IF;

  v_subject := CASE v_limit.per WHEN 'user' THEN p_user_id ELSE p_workspace_id END;
  SELECT c.quantity INTO v_used FROM core.usage_counters c
  WHERE c.app = p_app AND c.meter = p_meter AND c.per = v_limit.per AND c.subject_id = v_subject
    AND c.period = v_limit.period AND c.period_start = core.period_start(v_limit.period);
  v_used := coalesce(v_used, 0);

  RETURN jsonb_build_object(
    'allowed', v_used + greatest(p_quantity, 0) <= v_limit.limit_value,
    'reason', CASE WHEN v_used + greatest(p_quantity, 0) <= v_limit.limit_value THEN NULL ELSE 'limit_reached' END,
    'tier', v_tier,
    'meter', p_meter,
    'limit', v_limit.limit_value,
    'used', v_used,
    'remaining', greatest(v_limit.limit_value - v_used, 0),
    'period', v_limit.period,
    'per', v_limit.per,
    'resets_at', CASE v_limit.period
      WHEN 'month' THEN (core.period_start('month') + interval '1 month')::timestamptz
      WHEN 'day' THEN (core.period_start('day') + interval '1 day')::timestamptz
      ELSE NULL END
  );
END;
$$;

-- Records one paid action, server only. Idempotent on (app, idempotency_key): a retry
-- returns the first result and counts nothing. With p_enforce, a call that would go over
-- the limit records nothing and returns allowed = false (two phones cannot both take the
-- last free session: the counter row is locked).
CREATE FUNCTION core.record_usage(
  p_workspace_id uuid,
  p_user_id uuid,
  p_app text,
  p_meter text,
  p_idempotency_key text,
  p_quantity integer DEFAULT 1,
  p_metadata jsonb DEFAULT '{}'::jsonb,
  p_enforce boolean DEFAULT true
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_check jsonb;
  v_tier text;
  v_limit core.plan_limits%ROWTYPE;
  v_has_limit boolean;
  v_event_id bigint;
  r record;
BEGIN
  IF NOT core.is_service_role() THEN
    RAISE EXCEPTION 'Only forvex-apps-api records usage.' USING ERRCODE = '42501';
  END IF;
  IF coalesce(length(p_idempotency_key), 0) = 0 THEN
    RAISE EXCEPTION 'An idempotency key is required' USING ERRCODE = '22023';
  END IF;

  IF EXISTS (SELECT 1 FROM core.usage_events WHERE app = p_app AND idempotency_key = p_idempotency_key) THEN
    v_check := core.check_limit(p_workspace_id, p_user_id, p_app, p_meter, 0);
    RETURN v_check || jsonb_build_object('recorded', false, 'duplicate', true, 'usage_event_id',
      (SELECT id FROM core.usage_events WHERE app = p_app AND idempotency_key = p_idempotency_key));
  END IF;

  v_tier := core.workspace_tier(p_workspace_id, p_app);
  SELECT * INTO v_limit FROM core.plan_limits WHERE app = p_app AND tier = v_tier AND meter = p_meter;
  v_has_limit := FOUND;

  -- Lock the counter that decides, then check.
  IF v_has_limit THEN
    INSERT INTO core.usage_counters (app, meter, per, subject_id, period, period_start, quantity)
    VALUES (p_app, p_meter, v_limit.per, CASE v_limit.per WHEN 'user' THEN p_user_id ELSE p_workspace_id END,
            v_limit.period, core.period_start(v_limit.period), 0)
    ON CONFLICT DO NOTHING;
    PERFORM 1 FROM core.usage_counters
    WHERE app = p_app AND meter = p_meter AND per = v_limit.per
      AND subject_id = CASE v_limit.per WHEN 'user' THEN p_user_id ELSE p_workspace_id END
      AND period = v_limit.period AND period_start = core.period_start(v_limit.period)
    FOR UPDATE;
  END IF;

  v_check := core.check_limit(p_workspace_id, p_user_id, p_app, p_meter, p_quantity);
  IF p_enforce AND NOT (v_check ->> 'allowed')::boolean THEN
    RETURN v_check || jsonb_build_object('recorded', false);
  END IF;

  INSERT INTO core.usage_events (app, meter, workspace_id, user_id, quantity, idempotency_key, metadata)
  VALUES (p_app, p_meter, p_workspace_id, p_user_id, p_quantity, p_idempotency_key, coalesce(p_metadata, '{}'::jsonb))
  RETURNING id INTO v_event_id;

  -- Keep every total a report might ask for: workspace month and lifetime, person lifetime.
  FOR r IN
    SELECT * FROM (VALUES ('workspace', p_workspace_id, 'month'), ('workspace', p_workspace_id, 'lifetime'),
                          ('user', p_user_id, 'month'), ('user', p_user_id, 'lifetime')) AS t(per, subject, period)
    UNION
    SELECT v_limit.per, CASE v_limit.per WHEN 'user' THEN p_user_id ELSE p_workspace_id END, v_limit.period
    WHERE v_has_limit
  LOOP
    CONTINUE WHEN r.subject IS NULL;
    INSERT INTO core.usage_counters AS c (app, meter, per, subject_id, period, period_start, quantity)
    VALUES (p_app, p_meter, r.per, r.subject, r.period, core.period_start(r.period), p_quantity)
    ON CONFLICT (app, meter, per, subject_id, period, period_start)
    DO UPDATE SET quantity = c.quantity + EXCLUDED.quantity, updated_at = now();
  END LOOP;

  v_check := core.check_limit(p_workspace_id, p_user_id, p_app, p_meter, 0);
  RETURN v_check || jsonb_build_object('recorded', true, 'allowed', true, 'usage_event_id', v_event_id);
END;
$$;

-- ---------------------------------------------------------------------------
-- 8. Row-level security and grants
-- ---------------------------------------------------------------------------

ALTER TABLE core.entitlements ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.app_products ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.subscriptions ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.plan_limits ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.usage_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.usage_counters ENABLE ROW LEVEL SECURITY;

CREATE POLICY entitlements_read ON core.entitlements FOR SELECT TO authenticated USING (core.has_role(workspace_id, 'viewer'));
CREATE POLICY app_products_read ON core.app_products FOR SELECT TO authenticated USING (true);
CREATE POLICY subscriptions_read ON core.subscriptions FOR SELECT TO authenticated USING (core.has_role(workspace_id, 'admin'));
CREATE POLICY plan_limits_read ON core.plan_limits FOR SELECT TO authenticated USING (true);
CREATE POLICY usage_events_read ON core.usage_events FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR core.has_role(workspace_id, 'admin'));
CREATE POLICY usage_counters_read ON core.usage_counters FOR SELECT TO authenticated
  USING ((per = 'user' AND subject_id = auth.uid()) OR (per = 'workspace' AND core.has_role(subject_id, 'viewer')));

GRANT SELECT ON core.entitlements, core.app_products, core.subscriptions, core.plan_limits,
                core.usage_events, core.usage_counters TO authenticated;
GRANT ALL ON core.entitlements, core.app_products, core.subscriptions, core.plan_limits,
             core.usage_events, core.usage_counters TO service_role;

REVOKE ALL ON FUNCTION core.period_start(text, timestamptz) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.effective_tier(core.entitlements, timestamptz) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.workspace_tier(uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.rpc_workspace_plan(uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.start_workspace(text, uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.apply_app_store_subscription(text, uuid, uuid, text, text, text, timestamptz, text, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.check_limit(uuid, uuid, text, text, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.record_usage(uuid, uuid, text, text, text, integer, jsonb, boolean) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION core.period_start(text, timestamptz) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.effective_tier(core.entitlements, timestamptz) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.workspace_tier(uuid, text) TO service_role;
GRANT EXECUTE ON FUNCTION core.rpc_workspace_plan(uuid, text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.start_workspace(text, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION core.apply_app_store_subscription(text, uuid, uuid, text, text, text, timestamptz, text, text, text) TO service_role;
GRANT EXECUTE ON FUNCTION core.check_limit(uuid, uuid, text, text, integer) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.record_usage(uuid, uuid, text, text, text, integer, jsonb, boolean) TO service_role;

COMMIT;
