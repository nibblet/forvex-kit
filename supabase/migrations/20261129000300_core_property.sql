-- forvex-apps core, part 3: the house.
--
-- core.properties is identity and location plus the current physical facts. Each fact's
-- history, with its source and date, lives in core.property_facts, so Build and Deal never
-- overwrite each other. App state (pipeline stage, rehab scope, comps settings) lives on each
-- app's own record, keyed by property_id. Build and Deal share only this row.
--
-- core.resolve_property is the ONLY way to create a property: one property per workspace per
-- address hash, with parcel id (APN plus county) as the second key. Apps never insert into
-- core.properties, so no link or merge tables are needed.
--
-- The address rule matches reecosystem's rebuild.normalize_address, so Paul's data can move
-- over later as a plain copy. address_hash is md5 of the normalized address. Check that
-- against reecosystem's core.properties.address_hash before the cutover copy.
--
-- Public-record data (Realie, county) is cached once, globally, in ref.public_record_cache.
-- Only a person's own edits are workspace facts.

BEGIN;

-- trim, upper case, drop . , #, collapse whitespace. Same as rebuild.normalize_address.
CREATE FUNCTION core.normalize_address(address_line1 text, city text DEFAULT NULL, state text DEFAULT NULL, zip text DEFAULT NULL)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = core, public
AS $$
  SELECT nullif(upper(trim(regexp_replace(regexp_replace(
    coalesce(trim(address_line1), '') ||
    CASE WHEN city IS NOT NULL AND trim(city) <> '' THEN ' ' || trim(city) ELSE '' END ||
    CASE WHEN state IS NOT NULL AND trim(state) <> '' THEN ' ' || trim(state) ELSE '' END ||
    CASE WHEN zip IS NOT NULL AND trim(zip) <> '' THEN ' ' || trim(zip) ELSE '' END,
    '[.,#]', '', 'g'), '\s+', ' ', 'g'))), '');
$$;

CREATE FUNCTION core.address_hash(p_normalized text)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = core, public
AS $$
  SELECT CASE WHEN p_normalized IS NULL THEN NULL ELSE md5(p_normalized) END;
$$;

CREATE TABLE core.properties (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_id uuid NOT NULL REFERENCES core.workspaces (id) ON DELETE CASCADE,
  -- Identity and location
  address_line1 text NOT NULL,
  unit text,
  city text,
  state text CHECK (state IS NULL OR state ~ '^[A-Z]{2}$'),
  zip text,
  county text,
  normalized_address text NOT NULL,
  address_hash text NOT NULL,
  apn text,
  latitude double precision,
  longitude double precision,
  -- Current physical facts (the winning core.property_facts row for each)
  beds numeric(4, 1),
  baths numeric(4, 1),
  sqft integer,
  year_built integer,
  lot_sqft integer,
  property_type text,
  created_by uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (workspace_id, address_hash)
);
CREATE UNIQUE INDEX properties_parcel_key ON core.properties (workspace_id, apn, upper(county))
  WHERE apn IS NOT NULL AND county IS NOT NULL;
CREATE TRIGGER properties_touch BEFORE UPDATE ON core.properties FOR EACH ROW EXECUTE FUNCTION core.touch_updated_at();

-- One row per observed value. The current value on core.properties is the highest-ranked
-- source, newest first: user, county, realie, import, ai.
CREATE TABLE core.property_facts (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  property_id uuid NOT NULL REFERENCES core.properties (id) ON DELETE CASCADE,
  field text NOT NULL CHECK (field IN ('beds', 'baths', 'sqft', 'year_built', 'lot_sqft', 'property_type', 'county', 'apn', 'latitude', 'longitude')),
  value jsonb NOT NULL,
  source text NOT NULL CHECK (source IN ('user', 'county', 'realie', 'import', 'ai')),
  source_ref text,
  app text REFERENCES core.apps (key) ON DELETE SET NULL,
  observed_at timestamptz NOT NULL DEFAULT now(),
  recorded_by uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX property_facts_property_idx ON core.property_facts (property_id, field, observed_at DESC);

CREATE FUNCTION core.fact_source_rank(p_source text)
RETURNS integer
LANGUAGE sql
IMMUTABLE
SET search_path = core, public
AS $$
  SELECT CASE p_source WHEN 'user' THEN 5 WHEN 'county' THEN 4 WHEN 'realie' THEN 3 WHEN 'import' THEN 2 WHEN 'ai' THEN 1 ELSE 0 END;
$$;

-- Global cache of public-record lookups, so the same lookup is paid for once. Server only.
CREATE TABLE ref.public_record_cache (
  provider text NOT NULL,
  lookup_key text NOT NULL,
  address_hash text,
  apn text,
  county text,
  payload jsonb NOT NULL,
  fetched_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL DEFAULT now() + interval '180 days',
  PRIMARY KEY (provider, lookup_key)
);
CREATE INDEX public_record_cache_hash_idx ON ref.public_record_cache (address_hash);

-- Finds or creates the workspace's property for an address. Members and up.
-- Returns { property_id, created }.
CREATE FUNCTION core.resolve_property(
  p_workspace_id uuid,
  p_address_line1 text,
  p_city text DEFAULT NULL,
  p_state text DEFAULT NULL,
  p_zip text DEFAULT NULL,
  p_unit text DEFAULT NULL,
  p_county text DEFAULT NULL,
  p_apn text DEFAULT NULL,
  p_latitude double precision DEFAULT NULL,
  p_longitude double precision DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_line1 text := trim(p_address_line1) || CASE WHEN nullif(trim(p_unit), '') IS NOT NULL THEN ' ' || trim(p_unit) ELSE '' END;
  v_norm text;
  v_hash text;
  v_id uuid;
  v_state text := nullif(upper(trim(p_state)), '');
BEGIN
  IF NOT (core.has_role(p_workspace_id, 'member') OR core.is_service_role()) THEN
    RAISE EXCEPTION 'Only workspace members can add a property.' USING ERRCODE = '42501';
  END IF;
  v_norm := core.normalize_address(v_line1, p_city, v_state, p_zip);
  IF v_norm IS NULL THEN
    RAISE EXCEPTION 'An address is required' USING ERRCODE = '22023';
  END IF;
  v_hash := core.address_hash(v_norm);

  PERFORM pg_advisory_xact_lock(hashtext('core.properties:' || p_workspace_id::text || ':' || v_hash));

  SELECT id INTO v_id FROM core.properties WHERE workspace_id = p_workspace_id AND address_hash = v_hash;
  IF v_id IS NULL AND nullif(trim(p_apn), '') IS NOT NULL AND nullif(trim(p_county), '') IS NOT NULL THEN
    SELECT id INTO v_id FROM core.properties
    WHERE workspace_id = p_workspace_id AND apn = trim(p_apn) AND upper(county) = upper(trim(p_county));
  END IF;
  IF v_id IS NOT NULL THEN
    -- Fill gaps, never overwrite.
    UPDATE core.properties
    SET county = coalesce(county, nullif(trim(p_county), '')),
        apn = coalesce(apn, nullif(trim(p_apn), '')),
        latitude = coalesce(latitude, p_latitude),
        longitude = coalesce(longitude, p_longitude)
    WHERE id = v_id AND (county IS NULL OR apn IS NULL OR latitude IS NULL);
    RETURN jsonb_build_object('property_id', v_id, 'created', false);
  END IF;

  INSERT INTO core.properties (workspace_id, address_line1, unit, city, state, zip, county, normalized_address,
                               address_hash, apn, latitude, longitude, created_by)
  VALUES (p_workspace_id, trim(p_address_line1), nullif(trim(p_unit), ''), nullif(trim(p_city), ''), v_state,
          nullif(trim(p_zip), ''), nullif(trim(p_county), ''), v_norm, v_hash, nullif(trim(p_apn), ''),
          p_latitude, p_longitude, auth.uid())
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('property_id', v_id, 'created', true);
END;
$$;

-- Records a fact and refreshes the property's current value for that field.
CREATE FUNCTION core.set_property_fact(
  p_property_id uuid,
  p_field text,
  p_value jsonb,
  p_source text DEFAULT 'user',
  p_app text DEFAULT NULL,
  p_source_ref text DEFAULT NULL,
  p_observed_at timestamptz DEFAULT now()
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_ws uuid;
  v_best jsonb;
BEGIN
  SELECT workspace_id INTO v_ws FROM core.properties WHERE id = p_property_id;
  IF v_ws IS NULL THEN
    RAISE EXCEPTION 'Property not found' USING ERRCODE = 'P0002';
  END IF;
  IF NOT core.is_service_role() THEN
    IF NOT core.has_role(v_ws, 'member') THEN
      RAISE EXCEPTION 'Only workspace members can edit a property.' USING ERRCODE = '42501';
    END IF;
    -- People record their own edits; other sources come from the server.
    IF p_source <> 'user' THEN
      RAISE EXCEPTION 'Only the server records % facts.', p_source USING ERRCODE = '42501';
    END IF;
  END IF;

  INSERT INTO core.property_facts (property_id, field, value, source, source_ref, app, observed_at, recorded_by)
  VALUES (p_property_id, p_field, p_value, p_source, p_source_ref, p_app, coalesce(p_observed_at, now()), auth.uid());

  SELECT f.value INTO v_best FROM core.property_facts f
  WHERE f.property_id = p_property_id AND f.field = p_field
  ORDER BY core.fact_source_rank(f.source) DESC, f.observed_at DESC, f.id DESC
  LIMIT 1;

  EXECUTE format('UPDATE core.properties SET %I = ($1 #>> ''{}'')::%s WHERE id = $2', p_field,
    CASE p_field
      WHEN 'beds' THEN 'numeric' WHEN 'baths' THEN 'numeric'
      WHEN 'sqft' THEN 'integer' WHEN 'year_built' THEN 'integer' WHEN 'lot_sqft' THEN 'integer'
      WHEN 'latitude' THEN 'double precision' WHEN 'longitude' THEN 'double precision'
      ELSE 'text' END)
    USING v_best, p_property_id;

  RETURN jsonb_build_object('property_id', p_property_id, 'field', p_field, 'current', v_best);
END;
$$;

ALTER TABLE core.properties ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.property_facts ENABLE ROW LEVEL SECURITY;
ALTER TABLE ref.public_record_cache ENABLE ROW LEVEL SECURITY;

CREATE POLICY properties_read ON core.properties FOR SELECT TO authenticated USING (core.has_role(workspace_id, 'viewer'));
CREATE POLICY property_facts_read ON core.property_facts FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM core.properties p WHERE p.id = property_id AND core.has_role(p.workspace_id, 'viewer')));

GRANT SELECT ON core.properties, core.property_facts TO authenticated;
GRANT ALL ON core.properties, core.property_facts TO service_role;
GRANT ALL ON ref.public_record_cache TO service_role;

REVOKE ALL ON FUNCTION core.normalize_address(text, text, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.address_hash(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.fact_source_rank(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.resolve_property(uuid, text, text, text, text, text, text, text, double precision, double precision) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.set_property_fact(uuid, text, jsonb, text, text, text, timestamptz) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.normalize_address(text, text, text, text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.address_hash(text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.fact_source_rank(text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.resolve_property(uuid, text, text, text, text, text, text, text, double precision, double precision) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.set_property_fact(uuid, text, jsonb, text, text, text, timestamptz) TO authenticated, service_role;

COMMIT;
