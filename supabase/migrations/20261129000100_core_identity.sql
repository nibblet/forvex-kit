-- forvex-apps core, part 1: identity and workspaces.
--
-- forvex-apps is the Supabase project for the public forVEX apps (Scan, Train, Build, Deal
-- and the ones after them). It holds no business or HomeVestors data. Core is small on
-- purpose: identity, workspaces, entitlements and billing, property, events, files and
-- account deletion. Everything else lives in an app schema (scan, train, build, deal) or in
-- ref. Apps never alter core; every core change is a migration in nibblet/forvex-kit.
--
-- Lessons carried over from reecosystem (see docs/CORE_SCHEMA.md):
--   * core.users.id IS auth.users.id. No id map, ever.
--   * Workspaces only. No teams layer, no team_id.
--   * No sign-up trigger. Every app calls core.start_workspace(app) after sign-in (part 2).
--   * Roles are the same in every app: owner, admin, member, viewer. Lower case.
--   * Workspace-wide settings are typed columns on core.workspaces. App settings live in
--     <app>.workspace_settings and <app>.user_settings, never in core.
--   * Every foreign key to auth.users, core.users or core.workspaces says ON DELETE CASCADE
--     or ON DELETE SET NULL (account deletion depends on it).

BEGIN;

CREATE SCHEMA IF NOT EXISTS core;
CREATE SCHEMA IF NOT EXISTS ref;

GRANT USAGE ON SCHEMA core TO authenticated, service_role;
GRANT USAGE ON SCHEMA ref TO authenticated, service_role;
REVOKE ALL ON SCHEMA core FROM anon;
REVOKE ALL ON SCHEMA ref FROM anon;

-- Nothing new in core or ref is reachable until a migration grants it.
ALTER DEFAULT PRIVILEGES IN SCHEMA core REVOKE ALL ON TABLES FROM PUBLIC, anon, authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA core REVOKE ALL ON FUNCTIONS FROM PUBLIC, anon, authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA ref REVOKE ALL ON TABLES FROM PUBLIC, anon, authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA ref REVOKE ALL ON FUNCTIONS FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 1. The apps registry
-- ---------------------------------------------------------------------------

-- One row per app. Entitlements, subscriptions, usage, AI calls and account deletion all
-- point here by foreign key, so adding an app is an INSERT, not a CHECK constraint edit.
CREATE TABLE core.apps (
  key text PRIMARY KEY CHECK (key ~ '^[a-z][a-z0-9_]{1,30}$'),
  name text NOT NULL,
  -- App Store bundle ids. The notifications route finds the app by bundle id.
  bundle_ids text[] NOT NULL DEFAULT '{}',
  -- People can create an account from this app (and so delete it there).
  self_serve boolean NOT NULL DEFAULT true,
  -- Private apps (Sense, REcontrol, REadvise later) are internal: never sold, opened only by
  -- an admin-granted entitlement.
  internal boolean NOT NULL DEFAULT false,
  -- A new workspace's first entitlement for this app starts a trial of this tier, once per
  -- person (core.app_accounts.trial_started_at).
  trial_tier text,
  trial_days integer NOT NULL DEFAULT 0 CHECK (trial_days >= 0),
  -- Daily AI spend cap per workspace, in dollars, whatever the plan says. Null is no cap.
  ai_daily_cap_usd numeric(10, 2),
  -- Account deletion (part 5). Schemas whose tables belong to the app, user-id columns the
  -- catalog cannot attribute, workspace-keyed core tables, buckets keyed by workspace.
  schemas text[] NOT NULL DEFAULT '{}',
  user_columns jsonb NOT NULL DEFAULT '[]'::jsonb,
  workspace_columns jsonb NOT NULL DEFAULT '[]'::jsonb,
  workspace_buckets text[] NOT NULL DEFAULT '{}',
  plan_fn text,
  purge_fn text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((trial_tier IS NULL) = (trial_days = 0))
);

-- ---------------------------------------------------------------------------
-- 2. People
-- ---------------------------------------------------------------------------

CREATE TABLE core.users (
  id uuid PRIMARY KEY REFERENCES auth.users (id) ON DELETE CASCADE,
  email text,
  display_name text,
  time_zone text,
  -- 'push', 'email'. Per-app choices live in <app>.user_settings.
  notification_channels text[] NOT NULL DEFAULT '{push}',
  default_workspace_id uuid,
  platform_role text NOT NULL DEFAULT 'user' CHECK (platform_role IN ('user', 'admin', 'super_admin')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- Which apps a person has opened. Written by core.start_workspace; read by account deletion.
CREATE TABLE core.app_accounts (
  user_id uuid NOT NULL REFERENCES auth.users (id) ON DELETE CASCADE,
  app text NOT NULL REFERENCES core.apps (key) ON DELETE CASCADE,
  opened_at timestamptz NOT NULL DEFAULT now(),
  closed_at timestamptz,
  -- Set the first time this person's workspace got the app's trial. Never cleared, so
  -- a new workspace or a deleted-and-reopened account does not get a second trial.
  trial_started_at timestamptz,
  -- The workspace the person used last in this app.
  last_workspace_id uuid,
  source text NOT NULL DEFAULT 'sign-in',
  PRIMARY KEY (user_id, app)
);
CREATE INDEX app_accounts_app_open_idx ON core.app_accounts (app) WHERE closed_at IS NULL;

-- ---------------------------------------------------------------------------
-- 3. Workspaces
-- ---------------------------------------------------------------------------

CREATE TABLE core.workspaces (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL CHECK (length(trim(name)) > 0),
  -- 'personal' until a second member joins, then 'team'. Same row, nothing moves.
  kind text NOT NULL DEFAULT 'personal' CHECK (kind IN ('personal', 'team')),
  owner_user_id uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  -- Workspace settings shared by every app (typed, not jsonb). Market and location live
  -- here once, never on a person.
  market text,
  city text,
  state text CHECK (state IS NULL OR state ~ '^[A-Z]{2}$'),
  time_zone text,
  logo_path text,
  brand_color text CHECK (brand_color IS NULL OR brand_color ~ '^#[0-9A-Fa-f]{6}$'),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE core.users
  ADD CONSTRAINT users_default_workspace_id_fkey
  FOREIGN KEY (default_workspace_id) REFERENCES core.workspaces (id) ON DELETE SET NULL;
ALTER TABLE core.app_accounts
  ADD CONSTRAINT app_accounts_last_workspace_id_fkey
  FOREIGN KEY (last_workspace_id) REFERENCES core.workspaces (id) ON DELETE SET NULL;

CREATE TABLE core.workspace_members (
  workspace_id uuid NOT NULL REFERENCES core.workspaces (id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users (id) ON DELETE CASCADE,
  role text NOT NULL CHECK (role IN ('owner', 'admin', 'member', 'viewer')),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (workspace_id, user_id)
);
CREATE INDEX workspace_members_user_idx ON core.workspace_members (user_id);

CREATE TABLE core.workspace_invites (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_id uuid NOT NULL REFERENCES core.workspaces (id) ON DELETE CASCADE,
  email text NOT NULL,
  role text NOT NULL CHECK (role IN ('admin', 'member', 'viewer')),
  -- sha256 of the token sent in the invite link. The token itself is never stored.
  token_hash text NOT NULL UNIQUE,
  created_by uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL DEFAULT now() + interval '14 days',
  accepted_at timestamptz,
  accepted_by uuid REFERENCES auth.users (id) ON DELETE SET NULL
);
CREATE INDEX workspace_invites_workspace_idx ON core.workspace_invites (workspace_id) WHERE accepted_at IS NULL;

-- ---------------------------------------------------------------------------
-- 4. Helpers used by every policy
-- ---------------------------------------------------------------------------

CREATE FUNCTION core.role_rank(p_role text)
RETURNS integer
LANGUAGE sql
IMMUTABLE
SET search_path = core, public
AS $$
  SELECT CASE p_role WHEN 'owner' THEN 4 WHEN 'admin' THEN 3 WHEN 'member' THEN 2 WHEN 'viewer' THEN 1 ELSE 0 END;
$$;

-- The caller's role in a workspace, or null.
CREATE FUNCTION core.member_role(p_workspace_id uuid)
RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = core, public
AS $$
  SELECT m.role FROM core.workspace_members m
  WHERE m.workspace_id = p_workspace_id AND m.user_id = auth.uid();
$$;

-- True when the caller is in the workspace with at least p_min_role.
CREATE FUNCTION core.has_role(p_workspace_id uuid, p_min_role text DEFAULT 'viewer')
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = core, public
AS $$
  SELECT coalesce(core.role_rank(core.member_role(p_workspace_id)) >= core.role_rank(p_min_role), false);
$$;

CREATE FUNCTION core.is_platform_admin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = core, public
AS $$
  SELECT EXISTS (SELECT 1 FROM core.users u WHERE u.id = auth.uid() AND u.platform_role IN ('admin', 'super_admin'));
$$;

CREATE FUNCTION core.is_service_role()
RETURNS boolean
LANGUAGE sql
STABLE
SET search_path = core, public
AS $$
  SELECT coalesce(auth.role(), '') = 'service_role';
$$;

CREATE FUNCTION core.touch_updated_at()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = core, public
AS $$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

CREATE TRIGGER users_touch BEFORE UPDATE ON core.users FOR EACH ROW EXECUTE FUNCTION core.touch_updated_at();
CREATE TRIGGER workspaces_touch BEFORE UPDATE ON core.workspaces FOR EACH ROW EXECUTE FUNCTION core.touch_updated_at();

-- ---------------------------------------------------------------------------
-- 5. Members and invites (the only way memberships change)
-- ---------------------------------------------------------------------------

-- Owner or admin invites by email. Returns the invite id; the caller (forvex-apps-api)
-- generates the token, sends the link, and passes only its sha256 here.
CREATE FUNCTION core.rpc_create_invite(p_workspace_id uuid, p_email text, p_role text, p_token_hash text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_id uuid;
BEGIN
  IF NOT core.has_role(p_workspace_id, 'admin') THEN
    RAISE EXCEPTION 'Only an owner or admin can invite people.' USING ERRCODE = '42501';
  END IF;
  IF p_role NOT IN ('admin', 'member', 'viewer') THEN
    RAISE EXCEPTION 'Unknown role' USING ERRCODE = '22023';
  END IF;
  IF p_role = 'admin' AND NOT core.has_role(p_workspace_id, 'owner') THEN
    RAISE EXCEPTION 'Only an owner can invite an admin.' USING ERRCODE = '42501';
  END IF;
  IF coalesce(length(p_token_hash), 0) < 32 THEN
    RAISE EXCEPTION 'Invalid invite token' USING ERRCODE = '22023';
  END IF;
  INSERT INTO core.workspace_invites (workspace_id, email, role, token_hash, created_by)
  VALUES (p_workspace_id, lower(trim(p_email)), p_role, p_token_hash, auth.uid())
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

-- The invited person accepts with the token's hash. A personal workspace becomes a team.
CREATE FUNCTION core.rpc_accept_invite(p_token_hash text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_invite core.workspace_invites%ROWTYPE;
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_invite FROM core.workspace_invites
  WHERE token_hash = p_token_hash AND accepted_at IS NULL AND expires_at > now()
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'This invite has expired or was already used.' USING ERRCODE = 'P0002';
  END IF;

  INSERT INTO core.workspace_members (workspace_id, user_id, role)
  VALUES (v_invite.workspace_id, v_uid, v_invite.role)
  ON CONFLICT (workspace_id, user_id) DO NOTHING;

  UPDATE core.workspace_invites SET accepted_at = now(), accepted_by = v_uid WHERE id = v_invite.id;
  UPDATE core.workspaces SET kind = 'team' WHERE id = v_invite.workspace_id AND kind = 'personal';

  RETURN jsonb_build_object('workspace_id', v_invite.workspace_id, 'role', v_invite.role);
END;
$$;

-- Owners change any role; admins change members and viewers. A workspace keeps an owner.
CREATE FUNCTION core.rpc_set_member_role(p_workspace_id uuid, p_user_id uuid, p_role text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_current text;
BEGIN
  IF p_role NOT IN ('owner', 'admin', 'member', 'viewer') THEN
    RAISE EXCEPTION 'Unknown role' USING ERRCODE = '22023';
  END IF;
  SELECT role INTO v_current FROM core.workspace_members
  WHERE workspace_id = p_workspace_id AND user_id = p_user_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Not a member' USING ERRCODE = 'P0002';
  END IF;
  IF core.role_rank(v_current) >= 3 OR core.role_rank(p_role) >= 3 THEN
    IF NOT core.has_role(p_workspace_id, 'owner') THEN
      RAISE EXCEPTION 'Only an owner can change owners and admins.' USING ERRCODE = '42501';
    END IF;
  ELSIF NOT core.has_role(p_workspace_id, 'admin') THEN
    RAISE EXCEPTION 'Only an owner or admin can change roles.' USING ERRCODE = '42501';
  END IF;
  IF v_current = 'owner' AND p_role <> 'owner' AND NOT EXISTS (
    SELECT 1 FROM core.workspace_members
    WHERE workspace_id = p_workspace_id AND role = 'owner' AND user_id <> p_user_id
  ) THEN
    RAISE EXCEPTION 'Make someone else an owner first.' USING ERRCODE = 'P0001';
  END IF;
  UPDATE core.workspace_members SET role = p_role WHERE workspace_id = p_workspace_id AND user_id = p_user_id;
END;
$$;

-- Remove a member, or leave (p_user_id = yourself). Their work stays with the workspace.
CREATE FUNCTION core.rpc_remove_member(p_workspace_id uuid, p_user_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_role text;
BEGIN
  SELECT role INTO v_role FROM core.workspace_members
  WHERE workspace_id = p_workspace_id AND user_id = p_user_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN;
  END IF;
  IF p_user_id <> auth.uid() THEN
    IF core.role_rank(v_role) >= 3 AND NOT core.has_role(p_workspace_id, 'owner') THEN
      RAISE EXCEPTION 'Only an owner can remove an owner or admin.' USING ERRCODE = '42501';
    ELSIF NOT core.has_role(p_workspace_id, 'admin') THEN
      RAISE EXCEPTION 'Only an owner or admin can remove people.' USING ERRCODE = '42501';
    END IF;
  END IF;
  IF v_role = 'owner' AND NOT EXISTS (
    SELECT 1 FROM core.workspace_members
    WHERE workspace_id = p_workspace_id AND role = 'owner' AND user_id <> p_user_id
  ) THEN
    RAISE EXCEPTION 'A workspace needs an owner. Make someone else an owner first.' USING ERRCODE = 'P0001';
  END IF;
  DELETE FROM core.workspace_members WHERE workspace_id = p_workspace_id AND user_id = p_user_id;
  UPDATE core.workspaces SET owner_user_id = (
    SELECT m.user_id FROM core.workspace_members m
    WHERE m.workspace_id = p_workspace_id AND m.role = 'owner' ORDER BY m.created_at, m.user_id LIMIT 1)
  WHERE id = p_workspace_id AND owner_user_id = p_user_id;
END;
$$;

-- ---------------------------------------------------------------------------
-- 6. Row-level security and grants
-- ---------------------------------------------------------------------------

ALTER TABLE core.apps ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.users ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.app_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.workspaces ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.workspace_members ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.workspace_invites ENABLE ROW LEVEL SECURITY;

CREATE POLICY apps_read ON core.apps FOR SELECT TO authenticated USING (NOT internal OR core.is_platform_admin());

CREATE POLICY users_read_self ON core.users FOR SELECT TO authenticated
  USING (id = auth.uid() OR EXISTS (
    SELECT 1 FROM core.workspace_members mine
    JOIN core.workspace_members theirs ON theirs.workspace_id = mine.workspace_id
    WHERE mine.user_id = auth.uid() AND theirs.user_id = core.users.id));
CREATE POLICY users_update_self ON core.users FOR UPDATE TO authenticated
  USING (id = auth.uid()) WITH CHECK (id = auth.uid());

CREATE POLICY app_accounts_read_self ON core.app_accounts FOR SELECT TO authenticated USING (user_id = auth.uid());

CREATE POLICY workspaces_read ON core.workspaces FOR SELECT TO authenticated USING (core.has_role(id, 'viewer'));
CREATE POLICY workspaces_update ON core.workspaces FOR UPDATE TO authenticated
  USING (core.has_role(id, 'admin')) WITH CHECK (core.has_role(id, 'admin'));

CREATE POLICY members_read ON core.workspace_members FOR SELECT TO authenticated USING (core.has_role(workspace_id, 'viewer'));

CREATE POLICY invites_read ON core.workspace_invites FOR SELECT TO authenticated USING (core.has_role(workspace_id, 'admin'));

GRANT SELECT ON core.apps TO authenticated;
GRANT SELECT ON core.users TO authenticated;
-- A person edits only their own name, time zone, channels and default workspace.
GRANT UPDATE (display_name, time_zone, notification_channels, default_workspace_id) ON core.users TO authenticated;
GRANT SELECT ON core.app_accounts TO authenticated;
GRANT SELECT ON core.workspaces TO authenticated;
-- Owners and admins edit the shared settings. kind and owner change only through functions.
GRANT UPDATE (name, market, city, state, time_zone, logo_path, brand_color) ON core.workspaces TO authenticated;
GRANT SELECT ON core.workspace_members TO authenticated;
GRANT SELECT (id, workspace_id, email, role, created_by, created_at, expires_at, accepted_at, accepted_by)
  ON core.workspace_invites TO authenticated;

GRANT ALL ON ALL TABLES IN SCHEMA core TO service_role;

REVOKE ALL ON FUNCTION core.role_rank(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.member_role(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.has_role(uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.is_platform_admin() FROM PUBLIC;
REVOKE ALL ON FUNCTION core.is_service_role() FROM PUBLIC;
REVOKE ALL ON FUNCTION core.touch_updated_at() FROM PUBLIC;
REVOKE ALL ON FUNCTION core.rpc_create_invite(uuid, text, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.rpc_accept_invite(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.rpc_set_member_role(uuid, uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.rpc_remove_member(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION core.role_rank(text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.member_role(uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.has_role(uuid, text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.is_platform_admin() TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.is_service_role() TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.rpc_create_invite(uuid, text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION core.rpc_accept_invite(text) TO authenticated;
GRANT EXECUTE ON FUNCTION core.rpc_set_member_role(uuid, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION core.rpc_remove_member(uuid, uuid) TO authenticated;

COMMIT;
