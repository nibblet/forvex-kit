-- forvex-apps core, part 5: account deletion (App Review 5.1.1(v)).
--
-- Copied from reecosystem's recontrol migration 20261128150000_core_account_deletion.sql
-- (the standard in docs/ACCOUNT_DELETION.md) and fitted to the forvex-apps core:
--   * core.entitlements (real columns) instead of workspace_entitlements.features,
--   * lower-case roles and workspaces.kind instead of 'OWNER' and workspaces.type,
--   * no teams, so no team-owner blocker,
--   * connector links are deleted with the login (they hold a reecosystem token),
--   * core.is_platform_admin() instead of is_super_admin(), users.email instead of primary_email.
-- The rules are unchanged:
--
--   core.rpc_account_deletion_plan(app, scope)        read-only preview
--   core.rpc_delete_account(app, scope, 'DELETE')     the delete, one transaction
--
-- scope 'app'        closes the calling app's account. The login is deleted only when no
--                    other app uses it; otherwise it stays.
-- scope 'everything' closes every app and deletes the login.
--
--   * An app's rows are purged only in workspaces the person is ALONE in.
--   * A workspace follows the login, and only a 'personal' one the person is alone in.
--   * When unsure, the login stays (core.account_app_evidence).
--   * Platform admins and sole owners of a workspace other people use are stopped.
--   * Files are queued in core.file_purge_queue in the transaction and removed by
--     forvex-apps-api's file purge job afterwards.
--
-- Each app registers in core.apps and ships, in its own schema:
--   <schema>.account_plan(p_user_id uuid, p_workspace_ids uuid[]) RETURNS jsonb
--   <schema>.account_purge(p_user_id uuid, p_workspace_ids uuid[]) RETURNS jsonb
-- An app with no tables (Scan without sync) registers core.account_plan_none and
-- core.account_purge_none.

BEGIN;

CREATE TABLE core.file_purge_queue (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  bucket text NOT NULL,
  path text NOT NULL,
  app text,
  queued_at timestamptz NOT NULL DEFAULT now(),
  attempts integer NOT NULL DEFAULT 0,
  last_error text,
  UNIQUE (bucket, path)
);

-- No name or email. user_id is kept only while the login still exists.
CREATE TABLE core.account_deletions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  occurred_at timestamptz NOT NULL DEFAULT now(),
  app text NOT NULL,
  scope text NOT NULL,
  initiated_by text NOT NULL DEFAULT 'self',
  login_deleted boolean NOT NULL,
  kept_because text[] NOT NULL DEFAULT '{}',
  closed_apps text[] NOT NULL DEFAULT '{}',
  deleted_workspaces integer NOT NULL DEFAULT 0,
  left_workspaces integer NOT NULL DEFAULT 0,
  files_queued integer NOT NULL DEFAULT 0,
  details jsonb NOT NULL DEFAULT '{}'::jsonb,
  user_id uuid REFERENCES auth.users (id) ON DELETE SET NULL
);
CREATE INDEX account_deletions_occurred_idx ON core.account_deletions (occurred_at DESC);

ALTER TABLE core.file_purge_queue ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.account_deletions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON core.file_purge_queue, core.account_deletions FROM PUBLIC, anon, authenticated;
GRANT ALL ON core.file_purge_queue, core.account_deletions TO service_role;

-- For apps with nothing of their own to remove.
CREATE FUNCTION core.account_plan_none(p_user_id uuid, p_workspace_ids uuid[])
RETURNS jsonb LANGUAGE sql STABLE SET search_path = core, public AS $$ SELECT '{}'::jsonb; $$;
CREATE FUNCTION core.account_purge_none(p_user_id uuid, p_workspace_ids uuid[])
RETURNS jsonb LANGUAGE sql SET search_path = core, public AS $$ SELECT '{}'::jsonb; $$;

-- ---------------------------------------------------------------------------
-- Evidence: which apps use this login. Errs toward reporting use.
-- ---------------------------------------------------------------------------

CREATE FUNCTION core.account_app_evidence(p_user_id uuid)
RETURNS TABLE (app text, reason text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  r record;
  v_found boolean;
  v_sole uuid[];
BEGIN
  RETURN QUERY
    SELECT a.app, 'account'::text FROM core.app_accounts a
    WHERE a.user_id = p_user_id AND a.closed_at IS NULL;

  RETURN QUERY
    SELECT DISTINCT e.app, 'entitlement'::text
    FROM core.workspace_members m
    JOIN core.entitlements e ON e.workspace_id = m.workspace_id
    WHERE m.user_id = p_user_id AND e.enabled AND e.closed_at IS NULL;

  -- Any row outside core whose foreign key points at this login.
  FOR r IN
    SELECT n.nspname AS sch, cl.relname AS tbl, att.attname AS col,
           coalesce((SELECT ap.key FROM core.apps ap WHERE n.nspname = ANY (ap.schemas) LIMIT 1), n.nspname::text) AS owner
    FROM pg_constraint c
    JOIN pg_class cl ON cl.oid = c.conrelid
    JOIN pg_namespace n ON n.oid = cl.relnamespace
    JOIN pg_attribute att ON att.attrelid = c.conrelid AND att.attnum = c.conkey[1]
    WHERE c.contype = 'f' AND array_length(c.conkey, 1) = 1
      AND c.confrelid IN ('auth.users'::regclass, 'core.users'::regclass)
      AND c.confdeltype <> 'n'
      AND n.nspname NOT IN ('auth', 'core', 'ref', 'storage', 'realtime', 'vault')
  LOOP
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM %I.%I WHERE %I = $1)', r.sch, r.tbl, r.col) INTO v_found USING p_user_id;
    IF v_found THEN app := r.owner; reason := r.sch || '.' || r.tbl; RETURN NEXT; END IF;
  END LOOP;

  FOR r IN SELECT ap.key AS owner, c ->> 'table' AS tbl, c ->> 'column' AS col
           FROM core.apps ap, jsonb_array_elements(ap.user_columns) c
  LOOP
    IF to_regclass(r.tbl) IS NULL THEN CONTINUE; END IF;
    BEGIN
      EXECUTE format('SELECT EXISTS (SELECT 1 FROM %s WHERE %I = $1)', to_regclass(r.tbl), r.col) INTO v_found USING p_user_id;
    EXCEPTION WHEN undefined_column THEN v_found := false;
    END;
    IF v_found THEN app := r.owner; reason := r.tbl; RETURN NEXT; END IF;
  END LOOP;

  SELECT coalesce(array_agg(wm.workspace_id), '{}') INTO v_sole
  FROM core.workspace_members wm
  WHERE wm.user_id = p_user_id
    AND NOT EXISTS (SELECT 1 FROM core.workspace_members o WHERE o.workspace_id = wm.workspace_id AND o.user_id <> p_user_id);
  IF array_length(v_sole, 1) IS NULL THEN RETURN; END IF;

  FOR r IN
    SELECT n.nspname AS sch, cl.relname AS tbl, att.attname AS col,
           coalesce((SELECT ap.key FROM core.apps ap WHERE n.nspname = ANY (ap.schemas) LIMIT 1), n.nspname::text) AS owner
    FROM pg_constraint c
    JOIN pg_class cl ON cl.oid = c.conrelid
    JOIN pg_namespace n ON n.oid = cl.relnamespace
    JOIN pg_attribute att ON att.attrelid = c.conrelid AND att.attnum = c.conkey[1]
    WHERE c.contype = 'f' AND array_length(c.conkey, 1) = 1
      AND c.confrelid = 'core.workspaces'::regclass
      AND n.nspname NOT IN ('auth', 'core', 'ref', 'storage', 'realtime', 'vault')
  LOOP
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM %I.%I WHERE %I = ANY ($1))', r.sch, r.tbl, r.col) INTO v_found USING v_sole;
    IF v_found THEN app := r.owner; reason := r.sch || '.' || r.tbl; RETURN NEXT; END IF;
  END LOOP;

  FOR r IN SELECT ap.key AS owner, c ->> 'table' AS tbl, c ->> 'column' AS col
           FROM core.apps ap, jsonb_array_elements(ap.workspace_columns) c
  LOOP
    IF to_regclass(r.tbl) IS NULL THEN CONTINUE; END IF;
    BEGIN
      EXECUTE format('SELECT EXISTS (SELECT 1 FROM %s WHERE %I = ANY ($1))', to_regclass(r.tbl), r.col) INTO v_found USING v_sole;
    EXCEPTION WHEN undefined_column THEN v_found := false;
    END;
    IF v_found THEN app := r.owner; reason := r.tbl; RETURN NEXT; END IF;
  END LOOP;
END;
$$;

-- ---------------------------------------------------------------------------
-- The plan
-- ---------------------------------------------------------------------------

CREATE FUNCTION core.account_deletion_plan_for(p_user_id uuid, p_app text, p_scope text, p_self_serve boolean DEFAULT true)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_app core.apps%ROWTYPE;
  v_other core.apps%ROWTYPE;
  v_role text;
  v_evidence text[];
  v_closing text[];
  v_kept jsonb := '[]'::jsonb;
  v_blockers jsonb := '[]'::jsonb;
  v_login_goes boolean;
  v_sole uuid[];
  v_sole_json jsonb;
  v_delete jsonb := '[]'::jsonb;
  v_keep jsonb := '[]'::jsonb;
  v_leave jsonb := '[]'::jsonb;
  v_apps jsonb := '[]'::jsonb;
  v_subs jsonb := '[]'::jsonb;
  v_part jsonb;
  v_key text;
  r record;
BEGIN
  IF p_scope IS NULL OR p_scope NOT IN ('app', 'everything') THEN
    RAISE EXCEPTION 'Unknown scope' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_app FROM core.apps WHERE key = p_app;
  IF NOT FOUND OR (p_self_serve AND NOT v_app.self_serve) THEN
    RAISE EXCEPTION 'Unknown app' USING ERRCODE = '22023';
  END IF;
  SELECT u.platform_role INTO v_role FROM core.users u WHERE u.id = p_user_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Account not found' USING ERRCODE = 'P0002';
  END IF;

  SELECT coalesce(array_agg(DISTINCT e.app), '{}') INTO v_evidence FROM core.account_app_evidence(p_user_id) e;

  IF p_scope = 'app' THEN
    v_closing := ARRAY[p_app];
    SELECT coalesce(jsonb_agg(jsonb_build_object('app', k, 'name', coalesce(ap.name, 'another forVEX service')) ORDER BY k), '[]'::jsonb)
      INTO v_kept
    FROM unnest(v_evidence) k LEFT JOIN core.apps ap ON ap.key = k
    WHERE k <> p_app;
    v_login_goes := jsonb_array_length(v_kept) = 0;
  ELSE
    v_closing := ARRAY(SELECT DISTINCT k FROM unnest(v_evidence || p_app) k WHERE EXISTS (SELECT 1 FROM core.apps ap WHERE ap.key = k) ORDER BY 1);
    v_login_goes := true;
    FOR v_key IN SELECT k FROM unnest(v_evidence) k WHERE NOT EXISTS (SELECT 1 FROM core.apps ap WHERE ap.key = k) LOOP
      v_blockers := v_blockers || jsonb_build_object('code', 'other_service', 'app', v_key,
        'message', 'This login is also used by another forVEX service. Email admin@forvex.app and we will delete it for you.');
    END LOOP;
    FOR v_other IN SELECT * FROM core.apps ap WHERE ap.key = ANY (v_closing) AND ap.key <> p_app LOOP
      IF v_other.purge_fn IS NULL OR to_regprocedure(v_other.purge_fn || '(uuid, uuid[])') IS NULL THEN
        v_blockers := v_blockers || jsonb_build_object('code', 'app_not_ready', 'app', v_other.key, 'name', v_other.name,
          'message', format('Your login is also used by %s. Ask your workspace owner to remove you, or email admin@forvex.app.', v_other.name));
      END IF;
    END LOOP;
  END IF;

  IF v_app.purge_fn IS NULL OR to_regprocedure(v_app.purge_fn || '(uuid, uuid[])') IS NULL THEN
    v_blockers := v_blockers || jsonb_build_object('code', 'app_not_ready', 'app', v_app.key, 'name', v_app.name,
      'message', 'Account deletion is not available yet. Email admin@forvex.app and we will delete it for you.');
  END IF;

  SELECT coalesce(array_agg(w.id), '{}'),
         coalesce(jsonb_agg(jsonb_build_object('id', w.id, 'name', w.name, 'kind', w.kind) ORDER BY w.name), '[]'::jsonb)
    INTO v_sole, v_sole_json
  FROM core.workspace_members wm
  JOIN core.workspaces w ON w.id = wm.workspace_id
  WHERE wm.user_id = p_user_id
    AND NOT EXISTS (SELECT 1 FROM core.workspace_members o WHERE o.workspace_id = wm.workspace_id AND o.user_id <> p_user_id);

  IF v_login_goes THEN
    IF coalesce(v_role, 'user') <> 'user' THEN
      v_blockers := v_blockers || jsonb_build_object('code', 'platform_admin',
        'message', 'A platform admin account cannot be deleted from an app.');
    END IF;

    FOR r IN
      SELECT w.id, w.name,
             (SELECT count(*) FROM core.workspace_members o WHERE o.workspace_id = w.id AND o.user_id <> p_user_id) AS others
      FROM core.workspace_members wm
      JOIN core.workspaces w ON w.id = wm.workspace_id
      WHERE wm.user_id = p_user_id AND wm.role = 'owner'
        AND EXISTS (SELECT 1 FROM core.workspace_members o WHERE o.workspace_id = w.id AND o.user_id <> p_user_id)
        AND NOT EXISTS (SELECT 1 FROM core.workspace_members o WHERE o.workspace_id = w.id AND o.user_id <> p_user_id AND o.role = 'owner')
      ORDER BY w.name
    LOOP
      v_blockers := v_blockers || jsonb_build_object('code', 'sole_owner', 'id', r.id, 'name', r.name, 'members', r.others,
        'message', format('Make another member an owner of %s, or remove them, before deleting your account.', r.name));
    END LOOP;

    SELECT coalesce(jsonb_agg(x) FILTER (WHERE x ->> 'kind' = 'personal'), '[]'::jsonb),
           coalesce(jsonb_agg(x) FILTER (WHERE x ->> 'kind' <> 'personal'), '[]'::jsonb)
      INTO v_delete, v_keep
    FROM jsonb_array_elements(v_sole_json) x;

    SELECT coalesce(jsonb_agg(jsonb_build_object('id', w.id, 'name', w.name) ORDER BY w.name), '[]'::jsonb) INTO v_leave
    FROM core.workspace_members wm JOIN core.workspaces w ON w.id = wm.workspace_id
    WHERE wm.user_id = p_user_id AND NOT (w.id = ANY (v_sole));
  ELSE
    v_keep := v_sole_json;
  END IF;

  FOR v_other IN SELECT * FROM core.apps ap WHERE ap.key = ANY (v_closing) ORDER BY ap.key LOOP
    v_part := NULL;
    IF v_other.plan_fn IS NOT NULL AND to_regprocedure(v_other.plan_fn || '(uuid, uuid[])') IS NOT NULL THEN
      EXECUTE format('SELECT %s($1, $2)', to_regprocedure(v_other.plan_fn || '(uuid, uuid[])')::regproc) INTO v_part USING p_user_id, v_sole;
    END IF;
    v_apps := v_apps || jsonb_build_object('app', v_other.key, 'name', v_other.name, 'plan', coalesce(v_part, '{}'::jsonb));
  END LOOP;

  -- Deleting does not cancel an App Store subscription. Say so.
  SELECT coalesce(jsonb_agg(jsonb_build_object('app', s.app, 'product_id', s.product_id, 'status', s.status, 'expires_at', s.expires_at)), '[]'::jsonb)
    INTO v_subs
  FROM core.subscriptions s
  WHERE s.workspace_id = ANY (v_sole) AND s.app = ANY (v_closing)
    AND s.status IN ('active', 'grace_period', 'billing_retry');

  RETURN jsonb_build_object(
    'app', p_app,
    'scope', p_scope,
    'login', CASE WHEN v_login_goes THEN 'delete' ELSE 'keep' END,
    'kept_because', v_kept,
    'closing', v_apps,
    'delete_workspaces', v_delete,
    'keep_workspaces', v_keep,
    'leave_workspaces', v_leave,
    'active_subscriptions', v_subs,
    'blockers', v_blockers
  );
END;
$$;

-- ---------------------------------------------------------------------------
-- The delete
-- ---------------------------------------------------------------------------

CREATE FUNCTION core.queue_workspace_files(p_bucket text, p_workspace_ids uuid[], p_app text)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_count integer;
BEGIN
  INSERT INTO core.file_purge_queue (bucket, path, app)
  SELECT o.bucket_id, o.name, p_app FROM storage.objects o
  WHERE o.bucket_id = p_bucket AND split_part(o.name, '/', 1) IN (SELECT w::text FROM unnest(p_workspace_ids) w)
  ON CONFLICT (bucket, path) DO NOTHING;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;

CREATE FUNCTION core.queue_files(p_bucket text, p_paths text[], p_app text)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_count integer;
BEGIN
  INSERT INTO core.file_purge_queue (bucket, path, app)
  SELECT o.bucket_id, o.name, p_app FROM storage.objects o
  WHERE o.bucket_id = p_bucket AND o.name = ANY (coalesce(p_paths, '{}'))
  ON CONFLICT (bucket, path) DO NOTHING;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;

CREATE FUNCTION core.account_delete_for(p_user_id uuid, p_app text, p_scope text, p_initiated_by text DEFAULT 'self', p_self_serve boolean DEFAULT true)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_plan jsonb;
  v_login_goes boolean;
  v_closing text[];
  v_sole uuid[];
  v_delete uuid[];
  v_app core.apps%ROWTYPE;
  v_part jsonb;
  v_purged jsonb := '{}'::jsonb;
  v_entitlements jsonb;
  v_files integer := 0;
  v_n integer;
  v_queue_before bigint;
BEGIN
  PERFORM 1 FROM core.users u WHERE u.id = p_user_id FOR UPDATE;

  v_plan := core.account_deletion_plan_for(p_user_id, p_app, p_scope, p_self_serve);
  IF jsonb_array_length(v_plan -> 'blockers') > 0 THEN
    RAISE EXCEPTION '%', (v_plan -> 'blockers' -> 0 ->> 'message') USING ERRCODE = 'P0001';
  END IF;

  v_login_goes := (v_plan ->> 'login') = 'delete';
  v_closing := ARRAY(SELECT c ->> 'app' FROM jsonb_array_elements(v_plan -> 'closing') c);
  v_sole := ARRAY(SELECT (x ->> 'id')::uuid FROM jsonb_array_elements((v_plan -> 'delete_workspaces') || (v_plan -> 'keep_workspaces')) x);
  v_delete := ARRAY(SELECT (x ->> 'id')::uuid FROM jsonb_array_elements(v_plan -> 'delete_workspaces') x);

  SELECT count(*) INTO v_queue_before FROM core.file_purge_queue;

  SELECT coalesce(jsonb_agg(jsonb_build_object('app', e.app, 'tier', e.tier, 'source', e.source,
           'effective_tier', core.effective_tier(e), 'billing_status', e.billing_status)), '[]'::jsonb)
    INTO v_entitlements
  FROM core.entitlements e
  WHERE e.workspace_id = ANY (v_sole) AND e.app = ANY (v_closing);

  BEGIN
    FOR v_app IN SELECT * FROM core.apps ap WHERE ap.key = ANY (v_closing) ORDER BY ap.key LOOP
      EXECUTE format('SELECT %s($1, $2)', to_regprocedure(v_app.purge_fn || '(uuid, uuid[])')::regproc) INTO v_part USING p_user_id, v_sole;
      v_purged := v_purged || jsonb_build_object(v_app.key, coalesce(v_part, '{}'::jsonb));
    END LOOP;

    UPDATE core.app_accounts SET closed_at = now()
    WHERE user_id = p_user_id AND app = ANY (v_closing) AND closed_at IS NULL;

    -- The row stays, switched off, so a returning person is not handed a second trial.
    UPDATE core.entitlements e
    SET enabled = false, closed_at = now(), closed_reason = 'account_deleted'
    WHERE e.workspace_id = ANY (v_sole) AND e.app = ANY (v_closing);

    IF v_login_goes THEN
      FOR v_app IN SELECT * FROM core.apps ap WHERE array_length(ap.workspace_buckets, 1) > 0 LOOP
        FOR v_n IN 1 .. array_length(v_app.workspace_buckets, 1) LOOP
          PERFORM core.queue_workspace_files(v_app.workspace_buckets[v_n], v_delete, v_app.key);
        END LOOP;
      END LOOP;

      DELETE FROM core.workspace_invites WHERE created_by = p_user_id AND accepted_at IS NULL;
      -- A shared workspace the person leaves passes to its longest-standing other owner.
      UPDATE core.workspaces w
      SET owner_user_id = (
        SELECT o.user_id FROM core.workspace_members o
        WHERE o.workspace_id = w.id AND o.user_id <> p_user_id AND o.role = 'owner'
        ORDER BY o.created_at, o.user_id LIMIT 1)
      WHERE w.owner_user_id = p_user_id AND NOT (w.id = ANY (v_sole));
      DELETE FROM core.workspaces WHERE id = ANY (v_delete);
      -- Cascades to core.users, memberships, app accounts and connector links.
      DELETE FROM auth.users WHERE id = p_user_id;
    END IF;
  EXCEPTION
    WHEN foreign_key_violation OR restrict_violation THEN
      RAISE EXCEPTION 'Some of your data in another forVEX app has to be removed first. Email admin@forvex.app and we will finish it for you.'
        USING ERRCODE = 'P0001', DETAIL = SQLERRM;
  END;

  SELECT count(*) - v_queue_before INTO v_files FROM core.file_purge_queue;

  INSERT INTO core.account_deletions (app, scope, initiated_by, login_deleted, kept_because, closed_apps,
                                      deleted_workspaces, left_workspaces, files_queued, details, user_id)
  VALUES (p_app, p_scope, p_initiated_by, v_login_goes,
          ARRAY(SELECT k ->> 'app' FROM jsonb_array_elements(v_plan -> 'kept_because') k),
          v_closing,
          CASE WHEN v_login_goes THEN coalesce(array_length(v_delete, 1), 0) ELSE 0 END,
          CASE WHEN v_login_goes THEN jsonb_array_length(v_plan -> 'leave_workspaces') ELSE 0 END,
          v_files,
          jsonb_build_object('entitlements', v_entitlements, 'purged', v_purged,
            'kept_workspace_ids', CASE WHEN v_login_goes THEN v_plan -> 'keep_workspaces' ELSE '[]'::jsonb END),
          CASE WHEN v_login_goes THEN NULL ELSE p_user_id END);

  RETURN jsonb_build_object(
    'deleted', true,
    'app', p_app,
    'scope', p_scope,
    'login', CASE WHEN v_login_goes THEN 'deleted' ELSE 'kept' END,
    'kept_because', v_plan -> 'kept_because',
    'closed_apps', to_jsonb(v_closing),
    'deleted_workspaces', CASE WHEN v_login_goes THEN v_plan -> 'delete_workspaces' ELSE '[]'::jsonb END,
    'left_workspaces', CASE WHEN v_login_goes THEN v_plan -> 'leave_workspaces' ELSE '[]'::jsonb END,
    'files_queued', v_files
  );
END;
$$;

-- ---------------------------------------------------------------------------
-- What apps and admins call
-- ---------------------------------------------------------------------------

CREATE FUNCTION core.rpc_account_deletion_plan(p_app text, p_scope text DEFAULT 'app')
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501';
  END IF;
  RETURN core.account_deletion_plan_for(auth.uid(), p_app, p_scope, true);
END;
$$;

CREATE FUNCTION core.rpc_delete_account(p_app text, p_scope text, p_confirm text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501';
  END IF;
  IF p_confirm IS DISTINCT FROM 'DELETE' THEN
    RAISE EXCEPTION 'Type DELETE to confirm' USING ERRCODE = '22023';
  END IF;
  RETURN core.account_delete_for(auth.uid(), p_app, p_scope, 'self', true);
END;
$$;

CREATE FUNCTION core.admin_delete_account(p_user_id uuid, p_app text, p_scope text, p_reason text,
                                          p_actor_ip inet DEFAULT NULL, p_actor_user_agent text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_plan jsonb;
  v_result jsonb;
BEGIN
  IF NOT core.is_platform_admin() THEN
    RAISE EXCEPTION 'Unauthorized: platform admin required' USING ERRCODE = '42501';
  END IF;
  IF p_user_id = auth.uid() THEN
    RAISE EXCEPTION 'You cannot delete your own admin account';
  END IF;
  IF length(trim(coalesce(p_reason, ''))) < 10 THEN
    RAISE EXCEPTION 'Reason must be at least 10 characters';
  END IF;
  v_plan := core.account_deletion_plan_for(p_user_id, p_app, p_scope, false);
  v_result := core.account_delete_for(p_user_id, p_app, p_scope, 'admin', false);
  INSERT INTO core.admin_audit_log (actor_user_id, workspace_id, action, resource_type, resource_id,
                                    before_state, after_state, reason, ip_address, user_agent)
  VALUES (auth.uid(), NULL, 'delete_account', 'user', p_user_id::text, v_plan - 'closing', v_result, p_reason,
          p_actor_ip, p_actor_user_agent);
  RETURN v_result;
END;
$$;

REVOKE ALL ON FUNCTION core.account_plan_none(uuid, uuid[]) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.account_purge_none(uuid, uuid[]) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.account_app_evidence(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.account_deletion_plan_for(uuid, text, text, boolean) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.account_delete_for(uuid, text, text, text, boolean) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.queue_workspace_files(text, uuid[], text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.queue_files(text, text[], text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.rpc_account_deletion_plan(text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.rpc_delete_account(text, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.admin_delete_account(uuid, text, text, text, inet, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.rpc_account_deletion_plan(text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION core.rpc_delete_account(text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION core.admin_delete_account(uuid, text, text, text, inet, text) TO authenticated;

COMMIT;
