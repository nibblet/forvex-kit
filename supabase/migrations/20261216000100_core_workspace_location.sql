-- forvex-apps core: the workspace's home market, asked once at setup and shared by every app.
--
-- Build asked for a ZIP (to price its starter book), Train for a city (for its practice sellers),
-- Deal for nothing. Each app now asks for the same thing, once per workspace, with the shared
-- ForvexCore location step, and every app reads it back:
--
--   zip            five-digit ZIP, the key the server uses to place the market
--   market_id      the market the ZIP sits in: a CBSA code for a metro, 'nonmetro-XX' per state
--                  (forvex-apps-api's cost-factor table, the one Build prices from)
--   market         the market's label, e.g. 'Charlotte-Concord-Gastonia, NC-SC' (column existed)
--   city, state    what the person picked (columns existed)
--   time_zone      IANA name from the phone's lookup (column existed)
--   latitude, longitude   the picked place's centre, for apps that search nearby
--   location_set_at, location_set_by   when and by whom; null means "not asked yet"
--
-- core.set_workspace_location writes all of them together. It is for the server only:
-- forvex-apps-api checks the caller is an owner or admin, places the ZIP in a market, then calls
-- it with the service role, so the market always matches the ZIP. Members read the columns
-- through the existing workspaces_read policy.

BEGIN;

ALTER TABLE core.workspaces
  ADD COLUMN zip text CHECK (zip IS NULL OR zip ~ '^[0-9]{5}$'),
  ADD COLUMN market_id text CHECK (market_id IS NULL OR market_id ~ '^([0-9]{5}|nonmetro-[A-Z]{2})$'),
  ADD COLUMN latitude double precision CHECK (latitude IS NULL OR latitude BETWEEN -90 AND 90),
  ADD COLUMN longitude double precision CHECK (longitude IS NULL OR longitude BETWEEN -180 AND 180),
  ADD COLUMN location_set_at timestamptz,
  ADD COLUMN location_set_by uuid REFERENCES auth.users (id) ON DELETE SET NULL;

COMMENT ON COLUMN core.workspaces.zip IS 'Home market ZIP (five digits), set by core.set_workspace_location.';
COMMENT ON COLUMN core.workspaces.market_id IS 'Market the ZIP sits in: CBSA code or nonmetro-XX (forvex-apps-api cost-factor table).';
COMMENT ON COLUMN core.workspaces.location_set_at IS 'When the home market was set. Null: no app has asked yet.';

CREATE FUNCTION core.set_workspace_location(
  p_workspace_id uuid,
  p_zip text,
  p_city text,
  p_state text,
  p_market_id text,
  p_market_label text,
  p_time_zone text DEFAULT NULL,
  p_latitude double precision DEFAULT NULL,
  p_longitude double precision DEFAULT NULL,
  p_actor_user_id uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_zip text := substring(coalesce(p_zip, '') FROM '^\s*([0-9]{5})(?:-[0-9]{4})?\s*$');
  v_state text := nullif(upper(trim(p_state)), '');
  v_tz text := nullif(trim(p_time_zone), '');
  w core.workspaces%ROWTYPE;
BEGIN
  IF NOT core.is_service_role() THEN
    RAISE EXCEPTION 'The home market is set through forvex-apps-api' USING ERRCODE = '42501';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM core.workspaces WHERE id = p_workspace_id) THEN
    RAISE EXCEPTION 'Workspace not found' USING ERRCODE = 'P0002';
  END IF;
  IF v_zip IS NULL THEN
    RAISE EXCEPTION 'A ZIP is five digits' USING ERRCODE = '22023';
  END IF;
  IF v_state IS NOT NULL AND v_state !~ '^[A-Z]{2}$' THEN
    RAISE EXCEPTION 'A state is two letters' USING ERRCODE = '22023';
  END IF;
  IF v_tz IS NOT NULL AND NOT EXISTS (SELECT 1 FROM pg_timezone_names WHERE name = v_tz) THEN
    RAISE EXCEPTION 'Unknown time zone' USING ERRCODE = '22023';
  END IF;
  IF (p_latitude IS NULL) <> (p_longitude IS NULL) THEN
    RAISE EXCEPTION 'Latitude and longitude come together' USING ERRCODE = '22023';
  END IF;
  IF p_actor_user_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM core.workspace_members
    WHERE workspace_id = p_workspace_id AND user_id = p_actor_user_id AND role IN ('owner', 'admin')
  ) THEN
    RAISE EXCEPTION 'Only an owner or admin sets the home market' USING ERRCODE = '42501';
  END IF;

  UPDATE core.workspaces SET
    zip = v_zip,
    market_id = nullif(trim(p_market_id), ''),
    market = nullif(trim(p_market_label), ''),
    city = nullif(trim(p_city), ''),
    state = v_state,
    time_zone = coalesce(v_tz, time_zone),
    latitude = p_latitude,
    longitude = p_longitude,
    location_set_at = now(),
    location_set_by = p_actor_user_id
  WHERE id = p_workspace_id
  RETURNING * INTO w;

  RETURN core.workspace_location_json(w);
END;
$$;

-- The location block every reader returns, so the API and the function agree on its shape.
-- Null when the home market has not been set.
CREATE FUNCTION core.workspace_location_json(w core.workspaces)
RETURNS jsonb
LANGUAGE sql
STABLE
SET search_path = core, public
AS $$
  SELECT CASE WHEN w.location_set_at IS NULL THEN NULL ELSE jsonb_build_object(
    'zip', w.zip,
    'city', w.city,
    'state', w.state,
    'market_id', w.market_id,
    'market_label', w.market,
    'time_zone', w.time_zone,
    'latitude', w.latitude,
    'longitude', w.longitude,
    'set_at', w.location_set_at
  ) END;
$$;

REVOKE ALL ON FUNCTION core.set_workspace_location(uuid, text, text, text, text, text, text, double precision, double precision, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.set_workspace_location(uuid, text, text, text, text, text, text, double precision, double precision, uuid) TO service_role;
REVOKE ALL ON FUNCTION core.workspace_location_json(core.workspaces) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.workspace_location_json(core.workspaces) TO authenticated, service_role;

COMMIT;
