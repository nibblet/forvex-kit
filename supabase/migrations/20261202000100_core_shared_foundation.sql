-- forvex-apps core, part 8: the shared foundation Run, Deal and Build build on.
--
-- 1. One address rule for the whole ecosystem. core.normalize_address now follows reecosystem's
--    core.normalize_address_canonical (strip commas and USA, drop a city/state/ZIP already
--    embedded in the street line, fold USPS suffixes: STREET to ST, DRIVE to DR, ...), after
--    first dropping periods and '#' as forvex-kit always has. core.address_hash is sha256 hex,
--    the same as reecosystem's core.canonical_address_hash. For an address with no period or
--    '#', both projects give the same hash. Directionals are NOT folded ("1464 SOUTH ST"
--    stays), as in reecosystem since 2026-06-11.
-- 2. Existing properties are re-hashed by core.rehash_properties(). Two rows of one workspace
--    that now share a hash ("Main Street" and "Main St") are merged into the older one.
-- 3. Merging two properties is safe: core.merge_properties repoints every foreign key that
--    points at core.properties (core.files, core.events, core.property_facts, build.projects,
--    Run's records, Deal's analyses: found from the catalog, so a new app table is covered
--    without changing core), keeps the dropped row in core.property_merges and leaves an alias,
--    so the old id and the old address still lead to the kept house. Every moved row is logged
--    by primary key, so core.unmerge_properties can undo a wrong merge.
-- 4. Stable property ids: core.current_property_id(id) follows an alias to the kept house.
-- 5. ZIP and tract: core.properties.zip5, and the HUD USPS ZIP-tract crosswalk in
--    ref.zip_tracts, read through core.zip_tracts(zip) and core.tract_zips(tract).
-- 6. The shared event and actor shape: core.events gains actor_agent (the named agent
--    connection that acted for the person, such as 'vex.coo') and subject_revision, and the
--    payload is kept small (8 KB). Emit in SQL, in the same transaction as the write.
--
-- Nothing here changes how an app calls core.resolve_property or core.emit_event.

BEGIN;

-- ---------------------------------------------------------------------------
-- 1. The address rule
-- ---------------------------------------------------------------------------

-- reecosystem's core.normalize_address_canonical (REadvise migration 20260310000000), as is.
-- Output: "STREET CITY STATE ZIP", upper case, single spaces, no commas, no USA.
CREATE FUNCTION core.normalize_address_canonical(
  p_address_line1 text,
  p_city text,
  p_state text,
  p_zip text
)
RETURNS text
LANGUAGE plpgsql
IMMUTABLE
SET search_path = core, public
AS $$
DECLARE
  v_a1 text;
  v_city text;
  v_st text;
  v_zip text;
  v_line1 text;
  v_suffix text;
  v_result text;
BEGIN
  v_a1   := trim(regexp_replace(replace(upper(coalesce(p_address_line1, '')), ',', ''), '\s+', ' ', 'g'));
  v_city := trim(regexp_replace(replace(upper(coalesce(p_city, '')), ',', ''), '\s+', ' ', 'g'));
  v_st   := trim(regexp_replace(replace(upper(coalesce(p_state, '')), ',', ''), '\s+', ' ', 'g'));
  v_zip  := trim(regexp_replace(replace(upper(coalesce(p_zip, '')), ',', ''), '\s+', ' ', 'g'));

  v_line1 := trim(regexp_replace(v_a1, '\s+USA\s*$', '', 'i'));
  v_line1 := trim(regexp_replace(v_line1, '^\s*USA\s+', '', 'i'));

  IF v_city <> '' AND v_st <> '' AND v_zip <> '' THEN
    v_suffix := v_city || ' ' || v_st || ' ' || v_zip;
    v_line1 := trim(regexp_replace(v_line1, '\s+' || regexp_replace(v_suffix, '([.+?^${}()|[\]\\])', '\\\1', 'g') || '\s*$', '', 'i'));
    v_line1 := trim(regexp_replace(v_line1, '\s+', ' ', 'g'));
  END IF;

  v_result := '';
  IF v_line1 <> '' THEN v_result := v_line1; END IF;
  IF v_city <> '' THEN v_result := trim(v_result || ' ' || v_city); END IF;
  IF v_st <> '' THEN v_result := trim(v_result || ' ' || v_st); END IF;
  IF v_zip <> '' THEN v_result := trim(v_result || ' ' || v_zip); END IF;

  v_result := trim(regexp_replace(v_result, '\s+USA\s*$', '', 'i'));
  v_result := trim(regexp_replace(v_result, '^\s*USA\s+', '', 'i'));
  v_result := trim(regexp_replace(v_result, '\s+', ' ', 'g'));

  v_result := regexp_replace(v_result, '\mROAD\M', 'RD', 'g');
  v_result := regexp_replace(v_result, '\mSTREET\M', 'ST', 'g');
  v_result := regexp_replace(v_result, '\mSTR\M', 'ST', 'g');
  v_result := regexp_replace(v_result, '\mAVENUE\M', 'AVE', 'g');
  v_result := regexp_replace(v_result, '\mDRIVE\M', 'DR', 'g');
  v_result := regexp_replace(v_result, '\mLANE\M', 'LN', 'g');
  v_result := regexp_replace(v_result, '\mBOULEVARD\M', 'BLVD', 'g');
  v_result := regexp_replace(v_result, '\mCOURT\M', 'CT', 'g');
  v_result := regexp_replace(v_result, '\mPLACE\M', 'PL', 'g');
  v_result := regexp_replace(v_result, '\mCIRCLE\M', 'CIR', 'g');
  v_result := regexp_replace(v_result, '\mHIGHWAY\M', 'HWY', 'g');
  v_result := regexp_replace(v_result, '\mTRAIL\M', 'TRL', 'g');
  v_result := regexp_replace(v_result, '\mPARKWAY\M', 'PKWY', 'g');

  RETURN nullif(trim(v_result), '');
END;
$$;

-- forvex-kit's rule: periods and '#' dropped first (so "12 Main St." and "12 Main St" are one
-- house, as before), then reecosystem's canonical rule.
CREATE OR REPLACE FUNCTION core.normalize_address(address_line1 text, city text DEFAULT NULL, state text DEFAULT NULL, zip text DEFAULT NULL)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = core, public
AS $$
  SELECT core.normalize_address_canonical(
    regexp_replace(coalesce(address_line1, ''), '[.#]', '', 'g'),
    regexp_replace(coalesce(city, ''), '[.#]', '', 'g'),
    regexp_replace(coalesce(state, ''), '[.#]', '', 'g'),
    regexp_replace(coalesce(zip, ''), '[.#]', '', 'g'));
$$;

-- sha256 hex of the normalized address, like reecosystem's core.canonical_address_hash.
CREATE OR REPLACE FUNCTION core.address_hash(p_normalized text)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = core, public
AS $$
  SELECT CASE WHEN p_normalized IS NULL THEN NULL ELSE encode(sha256(convert_to(p_normalized, 'UTF8')), 'hex') END;
$$;

-- ---------------------------------------------------------------------------
-- 2. Merges and aliases
-- ---------------------------------------------------------------------------

-- An old property id (and its old address hash) that now leads to another property.
CREATE TABLE core.property_aliases (
  old_property_id uuid PRIMARY KEY,
  property_id uuid NOT NULL REFERENCES core.properties (id) ON DELETE CASCADE,
  workspace_id uuid NOT NULL REFERENCES core.workspaces (id) ON DELETE CASCADE,
  old_address_hash text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX property_aliases_property_idx ON core.property_aliases (property_id);
CREATE INDEX property_aliases_hash_idx ON core.property_aliases (workspace_id, old_address_hash)
  WHERE old_address_hash IS NOT NULL;

-- One row per merge: both rows as they were, and every row that moved (by primary key), so a
-- wrong merge can be undone with core.unmerge_properties.
-- moved: [{ "table": "build.projects", "column": "property_id", "count": 2, "keys": [<pk>, ...] }]
-- A key is the row's primary key as JSON (a bare value, or an object for a composite key). A
-- table with no primary key gets a count only and can't be undone.
CREATE TABLE core.property_merges (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  workspace_id uuid NOT NULL REFERENCES core.workspaces (id) ON DELETE CASCADE,
  kept_property_id uuid NOT NULL,
  dropped_property_id uuid NOT NULL,
  kept_row jsonb NOT NULL,
  dropped_row jsonb NOT NULL,
  moved jsonb NOT NULL DEFAULT '[]'::jsonb,
  reason text NOT NULL,
  actor_user_id uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  undone_at timestamptz,
  undone_by uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  undo_reason text
);
CREATE INDEX property_merges_workspace_idx ON core.property_merges (workspace_id, created_at DESC);

-- The property an id leads to today: itself, or the house it was merged into.
CREATE FUNCTION core.current_property_id(p_property_id uuid)
RETURNS uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = core, public
AS $$
  SELECT coalesce(
    (SELECT p.id FROM core.properties p WHERE p.id = p_property_id AND core.has_role(p.workspace_id, 'viewer')),
    (SELECT a.property_id FROM core.property_aliases a
     WHERE a.old_property_id = p_property_id AND (core.is_service_role() OR core.has_role(a.workspace_id, 'viewer'))),
    CASE WHEN core.is_service_role() AND EXISTS (SELECT 1 FROM core.properties WHERE id = p_property_id) THEN p_property_id END);
$$;

-- The JSON expression for a table's primary key (to_jsonb(id), or jsonb_build_object for a
-- composite key), or NULL when the table has none.
CREATE FUNCTION core.pk_json_expr(p_table regclass)
RETURNS text
LANGUAGE sql
STABLE
SET search_path = core, public
AS $$
  SELECT CASE WHEN count(*) = 0 THEN NULL
              WHEN count(*) = 1 THEN format('to_jsonb(%I)', min(a.attname))
              ELSE 'jsonb_build_object(' || string_agg(format('%L, %I', a.attname, a.attname), ', ' ORDER BY a.attnum) || ')' END
  FROM pg_index i
  JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = ANY (i.indkey)
  WHERE i.indrelid = p_table AND i.indisprimary;
$$;

-- Moves everything from p_drop to p_keep and deletes p_drop. No permission check: callers
-- check. Every single-column foreign key to core.properties is repointed, whichever schema
-- it lives in. A unique conflict in an app table stops the whole merge, with the table named.
CREATE FUNCTION core.merge_properties_unchecked(p_keep uuid, p_drop uuid, p_reason text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_keep core.properties%ROWTYPE;
  v_drop core.properties%ROWTYPE;
  v_fk record;
  v_n bigint;
  v_moved jsonb := '[]'::jsonb;
  v_pk text;
  v_keys jsonb;
  v_field text;
  v_type text;
  v_best jsonb;
BEGIN
  IF p_keep = p_drop THEN
    RAISE EXCEPTION 'A property cannot be merged into itself' USING ERRCODE = '22023';
  END IF;
  -- Lock both, in id order, so two merges of the same pair cannot cross.
  PERFORM 1 FROM core.properties WHERE id IN (p_keep, p_drop) ORDER BY id FOR UPDATE;
  SELECT * INTO v_keep FROM core.properties WHERE id = p_keep;
  SELECT * INTO v_drop FROM core.properties WHERE id = p_drop;
  IF v_keep.id IS NULL OR v_drop.id IS NULL THEN
    RAISE EXCEPTION 'Property not found' USING ERRCODE = 'P0002';
  END IF;
  IF v_keep.workspace_id <> v_drop.workspace_id THEN
    RAISE EXCEPTION 'Only properties of one workspace can be merged' USING ERRCODE = '22023';
  END IF;

  IF EXISTS (SELECT 1 FROM pg_constraint c
             WHERE c.contype = 'f' AND c.confrelid = 'core.properties'::regclass AND array_length(c.conkey, 1) > 1) THEN
    RAISE EXCEPTION 'A multi-column foreign key to core.properties exists; merge it by hand' USING ERRCODE = '0A000';
  END IF;

  FOR v_fk IN
    SELECT c.conrelid::regclass AS tbl, format('%I.%I', n.nspname, r.relname) AS tbl_name, a.attname AS col
    FROM pg_constraint c
    JOIN pg_class r ON r.oid = c.conrelid
    JOIN pg_namespace n ON n.oid = r.relnamespace
    JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
    WHERE c.contype = 'f' AND c.confrelid = 'core.properties'::regclass
    ORDER BY 2, 3
  LOOP
    v_pk := core.pk_json_expr(v_fk.tbl);
    BEGIN
      EXECUTE format('WITH u AS (UPDATE %s SET %I = $1 WHERE %I = $2 RETURNING %s AS k) '
                     'SELECT count(*), coalesce(jsonb_agg(k) FILTER (WHERE k IS NOT NULL), ''[]'') FROM u',
                     v_fk.tbl, v_fk.col, v_fk.col, coalesce(v_pk, 'NULL::jsonb'))
        INTO v_n, v_keys USING p_keep, p_drop;
    EXCEPTION WHEN unique_violation THEN
      RAISE EXCEPTION 'Both properties have a row in % (%) that may exist only once per property; resolve it there first',
        v_fk.tbl_name, v_fk.col USING ERRCODE = '23505';
    END;
    IF v_n > 0 THEN
      v_moved := v_moved || jsonb_build_array(jsonb_build_object('table', v_fk.tbl_name, 'column', v_fk.col, 'count', v_n,
                                                                 'keys', CASE WHEN v_pk IS NULL THEN NULL ELSE v_keys END));
    END IF;
  END LOOP;

  DELETE FROM core.properties WHERE id = p_drop;

  -- Fill the kept row's gaps from the dropped one, then let facts decide the fact columns.
  UPDATE core.properties SET
    unit = coalesce(unit, v_drop.unit),
    county = coalesce(county, v_drop.county),
    apn = coalesce(apn, v_drop.apn),
    latitude = coalesce(latitude, v_drop.latitude),
    longitude = coalesce(longitude, v_drop.longitude),
    beds = coalesce(beds, v_drop.beds),
    baths = coalesce(baths, v_drop.baths),
    sqft = coalesce(sqft, v_drop.sqft),
    year_built = coalesce(year_built, v_drop.year_built),
    lot_sqft = coalesce(lot_sqft, v_drop.lot_sqft),
    property_type = coalesce(property_type, v_drop.property_type),
    stories = coalesce(stories, v_drop.stories),
    tract_geoid = coalesce(tract_geoid, v_drop.tract_geoid)
  WHERE id = p_keep;
  FOR v_field IN SELECT DISTINCT field FROM core.property_facts WHERE property_id = p_keep LOOP
    v_type := core.property_fact_column_type(v_field);
    CONTINUE WHEN v_type IS NULL;
    SELECT f.value INTO v_best FROM core.property_facts f
    WHERE f.property_id = p_keep AND f.field = v_field
    ORDER BY core.fact_source_rank(f.source) DESC, f.observed_at DESC, f.id DESC
    LIMIT 1;
    EXECUTE format('UPDATE core.properties SET %I = ($1 #>> ''{}'')::%s WHERE id = $2', v_field, v_type)
      USING v_best, p_keep;
  END LOOP;

  INSERT INTO core.property_aliases (old_property_id, property_id, workspace_id, old_address_hash)
  VALUES (p_drop, p_keep, v_keep.workspace_id, v_drop.address_hash)
  ON CONFLICT (old_property_id) DO UPDATE SET property_id = EXCLUDED.property_id;

  INSERT INTO core.property_merges (workspace_id, kept_property_id, dropped_property_id, kept_row, dropped_row, moved, reason, actor_user_id)
  VALUES (v_keep.workspace_id, p_keep, p_drop, to_jsonb(v_keep), to_jsonb(v_drop), v_moved, p_reason, auth.uid());

  RETURN jsonb_build_object('property_id', p_keep, 'merged', p_drop, 'moved', v_moved);
END;
$$;

-- Undoes a merge: the dropped house comes back with its own id, every row that moved goes back
-- to it, the kept house gets its columns as they were before the merge, and the alias goes.
-- Workspace admins and the server. Refused when a moved table had no primary key, when the
-- two houses now have the same address under the current rule (re-hash twins), or when the
-- merge was undone already.
CREATE FUNCTION core.unmerge_properties(p_merge_id bigint, p_reason text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  m core.property_merges%ROWTYPE;
  v_item jsonb;
  v_pk text;
  v_cols text;
  v_set text;
  v_n bigint;
  v_back integer := 0;
  v_field text;
  v_type text;
  v_best jsonb;
  v_row jsonb;
  v_norm text;
BEGIN
  SELECT * INTO m FROM core.property_merges WHERE id = p_merge_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Merge not found' USING ERRCODE = 'P0002';
  END IF;
  IF NOT (core.is_service_role() OR core.has_role(m.workspace_id, 'admin')) THEN
    RAISE EXCEPTION 'Only workspace admins can undo a merge' USING ERRCODE = '42501';
  END IF;
  IF m.undone_at IS NOT NULL THEN
    RAISE EXCEPTION 'This merge was undone already' USING ERRCODE = '22023';
  END IF;
  IF length(trim(coalesce(p_reason, ''))) < 3 THEN
    RAISE EXCEPTION 'Say why the two are different houses' USING ERRCODE = '22023';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(m.moved) e WHERE e -> 'keys' IS NULL OR jsonb_typeof(e -> 'keys') = 'null') THEN
    RAISE EXCEPTION 'A table without a primary key took rows in this merge; undo it by hand' USING ERRCODE = '0A000';
  END IF;
  PERFORM 1 FROM core.properties WHERE id = m.kept_property_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The kept house is gone (merged again or deleted); undo that first' USING ERRCODE = '22023';
  END IF;

  DELETE FROM core.property_aliases WHERE old_property_id = m.dropped_property_id;

  -- The dropped house, as it was, keyed under today's address rule. Generated columns compute.
  v_norm := core.normalize_address(
    (m.dropped_row ->> 'address_line1') || coalesce(' ' || (m.dropped_row ->> 'unit'), ''),
    m.dropped_row ->> 'city', m.dropped_row ->> 'state', m.dropped_row ->> 'zip');
  v_row := m.dropped_row || jsonb_build_object('normalized_address', v_norm, 'address_hash', core.address_hash(v_norm));
  SELECT string_agg(quote_ident(attname), ', ' ORDER BY attnum) INTO v_cols
  FROM pg_attribute WHERE attrelid = 'core.properties'::regclass AND attnum > 0 AND NOT attisdropped AND attgenerated = '';
  BEGIN
    EXECUTE format('INSERT INTO core.properties (%s) SELECT %s FROM jsonb_populate_record(NULL::core.properties, $1)', v_cols, v_cols)
      USING v_row;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'The two houses have the same address or parcel under today''s rule, so they can''t be two houses' USING ERRCODE = '23505';
  END;

  -- Every row that moved goes back, if it still points at the kept house.
  FOR v_item IN SELECT * FROM jsonb_array_elements(m.moved) LOOP
    v_pk := core.pk_json_expr(to_regclass(v_item ->> 'table'));
    IF v_pk IS NULL THEN
      RAISE EXCEPTION 'Table % has no primary key now; undo by hand', v_item ->> 'table' USING ERRCODE = '0A000';
    END IF;
    EXECUTE format('UPDATE %s SET %I = $1 WHERE %I = $2 AND %s IN (SELECT jsonb_array_elements($3))',
                   v_item ->> 'table', v_item ->> 'column', v_item ->> 'column', v_pk)
      USING m.dropped_property_id, m.kept_property_id, v_item -> 'keys';
    GET DIAGNOSTICS v_n = ROW_COUNT;
    v_back := v_back + v_n;
  END LOOP;

  -- The kept house's own columns as they were before the merge filled its gaps.
  SELECT string_agg(format('%I = r.%I', attname, attname), ', ' ORDER BY attnum) INTO v_set
  FROM pg_attribute
  WHERE attrelid = 'core.properties'::regclass AND attnum > 0 AND NOT attisdropped AND attgenerated = ''
    AND attname NOT IN ('id', 'workspace_id', 'normalized_address', 'address_hash', 'created_at', 'created_by', 'updated_at');
  EXECUTE format('UPDATE core.properties p SET %s FROM jsonb_populate_record(NULL::core.properties, $1) r WHERE p.id = $2', v_set)
    USING m.kept_row, m.kept_property_id;
  -- Then each house's fact columns follow its own facts again.
  FOR v_field, v_type IN
    SELECT DISTINCT f.field, core.property_fact_column_type(f.field) FROM core.property_facts f
    WHERE f.property_id IN (m.kept_property_id, m.dropped_property_id) AND core.property_fact_column_type(f.field) IS NOT NULL
  LOOP
    FOR v_best, v_n IN
      SELECT DISTINCT ON (f.property_id) f.value, 0 FROM core.property_facts f
      WHERE f.property_id = m.kept_property_id AND f.field = v_field
      ORDER BY f.property_id, core.fact_source_rank(f.source) DESC, f.observed_at DESC, f.id DESC
    LOOP
      EXECUTE format('UPDATE core.properties SET %I = ($1 #>> ''{}'')::%s WHERE id = $2', v_field, v_type) USING v_best, m.kept_property_id;
    END LOOP;
    FOR v_best, v_n IN
      SELECT DISTINCT ON (f.property_id) f.value, 0 FROM core.property_facts f
      WHERE f.property_id = m.dropped_property_id AND f.field = v_field
      ORDER BY f.property_id, core.fact_source_rank(f.source) DESC, f.observed_at DESC, f.id DESC
    LOOP
      EXECUTE format('UPDATE core.properties SET %I = ($1 #>> ''{}'')::%s WHERE id = $2', v_field, v_type) USING v_best, m.dropped_property_id;
    END LOOP;
  END LOOP;

  UPDATE core.property_merges SET undone_at = now(), undone_by = auth.uid(), undo_reason = trim(p_reason) WHERE id = m.id;
  RETURN jsonb_build_object('property_id', m.kept_property_id, 'restored', m.dropped_property_id, 'moved_back', v_back);
END;
$$;

-- Merges p_drop into p_keep. Workspace admins and the server. Returns { property_id, merged, moved }.
CREATE FUNCTION core.merge_properties(p_keep uuid, p_drop uuid, p_reason text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_ws uuid;
BEGIN
  SELECT workspace_id INTO v_ws FROM core.properties WHERE id = p_keep;
  IF v_ws IS NULL THEN
    RAISE EXCEPTION 'Property not found' USING ERRCODE = 'P0002';
  END IF;
  IF NOT (core.is_service_role() OR core.has_role(v_ws, 'admin')) THEN
    RAISE EXCEPTION 'Only workspace admins can merge properties' USING ERRCODE = '42501';
  END IF;
  IF length(trim(coalesce(p_reason, ''))) < 3 THEN
    RAISE EXCEPTION 'Say why the two are one house' USING ERRCODE = '22023';
  END IF;
  RETURN core.merge_properties_unchecked(p_keep, p_drop, trim(p_reason));
END;
$$;

-- core.resolve_property, as in part 7, plus: an address that was merged away leads to the
-- kept house, and the result says how it matched.
CREATE OR REPLACE FUNCTION core.resolve_property(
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
  v_how text := 'address';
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
  IF v_id IS NULL THEN
    SELECT a.property_id INTO v_id FROM core.property_aliases a
    WHERE a.workspace_id = p_workspace_id AND a.old_address_hash = v_hash
    ORDER BY a.created_at DESC LIMIT 1;
    v_how := 'alias';
  END IF;
  IF v_id IS NULL AND nullif(trim(p_apn), '') IS NOT NULL AND nullif(trim(p_county), '') IS NOT NULL THEN
    SELECT id INTO v_id FROM core.properties
    WHERE workspace_id = p_workspace_id AND apn = trim(p_apn) AND upper(county) = upper(trim(p_county));
    v_how := 'parcel';
  END IF;
  IF v_id IS NOT NULL THEN
    UPDATE core.properties
    SET county = coalesce(county, nullif(trim(p_county), '')),
        apn = coalesce(apn, nullif(trim(p_apn), '')),
        latitude = coalesce(latitude, p_latitude),
        longitude = coalesce(longitude, p_longitude)
    WHERE id = v_id AND (county IS NULL OR apn IS NULL OR latitude IS NULL);
    RETURN jsonb_build_object('property_id', v_id, 'created', false, 'matched_by', v_how);
  END IF;

  INSERT INTO core.properties (workspace_id, address_line1, unit, city, state, zip, county, normalized_address,
                               address_hash, apn, latitude, longitude, created_by)
  VALUES (p_workspace_id, trim(p_address_line1), nullif(trim(p_unit), ''), nullif(trim(p_city), ''), v_state,
          nullif(trim(p_zip), ''), nullif(trim(p_county), ''), v_norm, v_hash, nullif(trim(p_apn), ''),
          p_latitude, p_longitude, auth.uid())
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('property_id', v_id, 'created', true, 'matched_by', 'created');
END;
$$;

-- ---------------------------------------------------------------------------
-- 3. Re-hash every property under the new rule
-- ---------------------------------------------------------------------------

-- Recomputes normalized_address and address_hash for every property. Where two rows of one
-- workspace now share a hash, the newer is merged into the older. Re-keys the global
-- public-record cache and sale and tax history from each old hash to the new one, so lookups
-- already paid for are not paid again. Safe to run again: a second run changes nothing.
-- Server only. Returns { rehashed, merged, rekeyed_cache }.
CREATE FUNCTION core.rehash_properties()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_row record;
  v_rehashed integer := 0;
  v_merged integer := 0;
  v_cache integer := 0;
BEGIN
  CREATE TEMP TABLE IF NOT EXISTS rehash_map (
    id uuid PRIMARY KEY, workspace_id uuid, created_at timestamptz,
    old_hash text, new_norm text, new_hash text
  ) ON COMMIT DROP;
  TRUNCATE rehash_map;
  INSERT INTO rehash_map
  SELECT p.id, p.workspace_id, p.created_at, p.address_hash, n.norm, core.address_hash(n.norm)
  FROM core.properties p
  CROSS JOIN LATERAL (SELECT coalesce(core.normalize_address(
    p.address_line1 || CASE WHEN p.unit IS NOT NULL THEN ' ' || p.unit ELSE '' END, p.city, p.state, p.zip),
    p.normalized_address) AS norm) n;

  -- Merge the rows that collide, newest into oldest.
  FOR v_row IN
    SELECT m.id AS drop_id, first_value(m.id) OVER w AS keep_id
    FROM rehash_map m
    WINDOW w AS (PARTITION BY m.workspace_id, m.new_hash ORDER BY m.created_at, m.id)
  LOOP
    CONTINUE WHEN v_row.drop_id = v_row.keep_id;
    RAISE NOTICE 'merge % into % (%)', v_row.drop_id, v_row.keep_id,
      (SELECT address_line1 || coalesce(', ' || city, '') FROM core.properties WHERE id = v_row.drop_id);
    PERFORM core.merge_properties_unchecked(v_row.keep_id, v_row.drop_id, 'Same address under the shared address rule');
    v_merged := v_merged + 1;
  END LOOP;

  UPDATE core.properties p
  SET normalized_address = m.new_norm, address_hash = m.new_hash
  FROM rehash_map m
  WHERE m.id = p.id AND (p.address_hash IS DISTINCT FROM m.new_hash OR p.normalized_address IS DISTINCT FROM m.new_norm);
  GET DIAGNOSTICS v_rehashed = ROW_COUNT;

  -- Aliases left by those merges carry the old hash; give them the new one too.
  UPDATE core.property_aliases a SET old_address_hash = m.new_hash
  FROM rehash_map m WHERE m.id = a.old_property_id AND a.old_address_hash = m.old_hash;

  -- Re-key what was cached under an old hash. Where the new key is already there, the
  -- newer cache row wins and duplicate history rows are dropped.
  CREATE TEMP TABLE IF NOT EXISTS rehash_keys (old_hash text PRIMARY KEY, new_hash text) ON COMMIT DROP;
  TRUNCATE rehash_keys;
  INSERT INTO rehash_keys SELECT DISTINCT ON (old_hash) old_hash, new_hash FROM rehash_map
  WHERE old_hash IS DISTINCT FROM new_hash AND old_hash IS NOT NULL ORDER BY old_hash;

  DELETE FROM ref.public_record_cache WHERE ctid IN (
    SELECT ctid FROM (
      SELECT c.ctid, row_number() OVER (PARTITION BY c.provider, coalesce(k.new_hash, c.lookup_key)
                                        ORDER BY c.fetched_at DESC, c.lookup_key) AS rn
      FROM ref.public_record_cache c
      LEFT JOIN rehash_keys k ON k.old_hash = c.lookup_key
      WHERE k.old_hash IS NOT NULL OR c.lookup_key IN (SELECT new_hash FROM rehash_keys)) r
    WHERE r.rn > 1);
  UPDATE ref.public_record_cache c SET lookup_key = k.new_hash
  FROM rehash_keys k WHERE c.lookup_key = k.old_hash;
  GET DIAGNOSTICS v_cache = ROW_COUNT;
  UPDATE ref.public_record_cache c SET address_hash = k.new_hash
  FROM rehash_keys k WHERE c.address_hash = k.old_hash;

  DELETE FROM ref.property_sales WHERE id IN (
    SELECT id FROM (
      SELECT s.id, row_number() OVER (PARTITION BY coalesce('hash:' || k.new_hash, s.parcel_key), s.sale_date, s.source, s.provider
                                      ORDER BY s.recorded_at DESC, s.id DESC) AS rn
      FROM ref.property_sales s
      LEFT JOIN rehash_keys k ON s.parcel_key = 'hash:' || k.old_hash
      WHERE k.old_hash IS NOT NULL OR s.parcel_key IN (SELECT 'hash:' || new_hash FROM rehash_keys)) r
    WHERE r.rn > 1);
  UPDATE ref.property_sales s SET parcel_key = 'hash:' || k.new_hash FROM rehash_keys k WHERE s.parcel_key = 'hash:' || k.old_hash;
  UPDATE ref.property_sales s SET address_hash = k.new_hash FROM rehash_keys k WHERE s.address_hash = k.old_hash;

  DELETE FROM ref.property_taxes WHERE id IN (
    SELECT id FROM (
      SELECT t.id, row_number() OVER (PARTITION BY coalesce('hash:' || k.new_hash, t.parcel_key), t.tax_year, t.source, t.provider
                                      ORDER BY t.recorded_at DESC, t.id DESC) AS rn
      FROM ref.property_taxes t
      LEFT JOIN rehash_keys k ON t.parcel_key = 'hash:' || k.old_hash
      WHERE k.old_hash IS NOT NULL OR t.parcel_key IN (SELECT 'hash:' || new_hash FROM rehash_keys)) r
    WHERE r.rn > 1);
  UPDATE ref.property_taxes t SET parcel_key = 'hash:' || k.new_hash FROM rehash_keys k WHERE t.parcel_key = 'hash:' || k.old_hash;
  UPDATE ref.property_taxes t SET address_hash = k.new_hash FROM rehash_keys k WHERE t.address_hash = k.old_hash;

  RETURN jsonb_build_object('rehashed', v_rehashed, 'merged', v_merged, 'rekeyed_cache', v_cache);
END;
$$;

DO $$
DECLARE v jsonb;
BEGIN
  v := core.rehash_properties();
  RAISE NOTICE 'core.rehash_properties: %', v;
END $$;

-- ---------------------------------------------------------------------------
-- 4. ZIP and tract
-- ---------------------------------------------------------------------------

-- The five-digit ZIP, the market key beside the tract.
ALTER TABLE core.properties
  ADD COLUMN zip5 text GENERATED ALWAYS AS (substring(zip FROM '^\s*([0-9]{5})')) STORED;
CREATE INDEX properties_zip5_idx ON core.properties (zip5) WHERE zip5 IS NOT NULL;

-- HUD USPS ZIP-tract crosswalk, one vintage per quarter (such as '2025Q2'). Ratios are the
-- share of the ZIP's residential, business, other and total addresses in the tract. Loaded by
-- the server from HUD's file; public data, global, never per workspace.
CREATE TABLE ref.zip_tracts (
  vintage text NOT NULL CHECK (vintage ~ '^[0-9]{4}Q[1-4]$'),
  zip text NOT NULL CHECK (zip ~ '^[0-9]{5}$'),
  tract_geoid text NOT NULL CHECK (tract_geoid ~ '^[0-9]{11}$'),
  res_ratio numeric(9, 8) NOT NULL DEFAULT 0 CHECK (res_ratio BETWEEN 0 AND 1),
  bus_ratio numeric(9, 8) NOT NULL DEFAULT 0 CHECK (bus_ratio BETWEEN 0 AND 1),
  oth_ratio numeric(9, 8) NOT NULL DEFAULT 0 CHECK (oth_ratio BETWEEN 0 AND 1),
  tot_ratio numeric(9, 8) NOT NULL DEFAULT 0 CHECK (tot_ratio BETWEEN 0 AND 1),
  loaded_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (vintage, zip, tract_geoid)
);
CREATE INDEX zip_tracts_tract_idx ON ref.zip_tracts (tract_geoid, vintage);
ALTER TABLE ref.zip_tracts ENABLE ROW LEVEL SECURITY;
GRANT ALL ON ref.zip_tracts TO service_role;

-- The tracts a ZIP spans, in the newest vintage, by residential share.
CREATE FUNCTION core.zip_tracts(p_zip text)
RETURNS TABLE (tract_geoid text, res_ratio numeric, tot_ratio numeric, vintage text)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = core, public
AS $$
  SELECT z.tract_geoid, z.res_ratio, z.tot_ratio, z.vintage
  FROM ref.zip_tracts z
  WHERE z.zip = substring(p_zip FROM '^\s*([0-9]{5})')
    AND z.vintage = (SELECT max(vintage) FROM ref.zip_tracts)
  ORDER BY z.res_ratio DESC, z.tract_geoid;
$$;

-- The ZIPs a tract falls in, in the newest vintage.
CREATE FUNCTION core.tract_zips(p_tract_geoid text)
RETURNS TABLE (zip text, res_ratio numeric, tot_ratio numeric, vintage text)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = core, public
AS $$
  SELECT z.zip, z.res_ratio, z.tot_ratio, z.vintage
  FROM ref.zip_tracts z
  WHERE z.tract_geoid = p_tract_geoid
    AND z.vintage = (SELECT max(vintage) FROM ref.zip_tracts)
  ORDER BY z.res_ratio DESC, z.zip;
$$;

-- ---------------------------------------------------------------------------
-- 5. The shared event and actor shape
-- ---------------------------------------------------------------------------

-- actor_user_id is the person (or null for the server). actor_agent names the agent
-- connection that acted for them ('vex.coo', 'grokbot'); null when the person acted.
ALTER TABLE core.events
  ADD COLUMN actor_agent text CHECK (actor_agent IS NULL OR actor_agent ~ '^[a-z][a-z0-9_.-]{1,62}$'),
  ADD COLUMN subject_revision integer CHECK (subject_revision IS NULL OR subject_revision >= 0),
  ADD CONSTRAINT events_payload_small CHECK (octet_length(payload::text) <= 8192) NOT VALID;
CREATE INDEX events_agent_idx ON core.events (workspace_id, actor_agent, occurred_at DESC) WHERE actor_agent IS NOT NULL;

-- The agent named in the caller's token (claim forvex_agent), when there is one.
CREATE FUNCTION core.current_agent()
RETURNS text
LANGUAGE sql
STABLE
SET search_path = core, public
AS $$
  SELECT nullif(coalesce(
    nullif(current_setting('request.jwt.claim.forvex_agent', true), ''),
    (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'forvex_agent')), '');
$$;

DROP FUNCTION core.emit_event(uuid, text, text, text, uuid, uuid, jsonb);

-- Same call as before, plus two optional arguments. The agent in the caller's token wins over
-- p_actor_agent, so a token for one agent cannot write as another. Call it in SQL, in the same
-- transaction as the write it records, with a small payload (ids and a few numbers, never a
-- document, never a seller's contact details).
CREATE FUNCTION core.emit_event(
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
  INSERT INTO core.events (workspace_id, app, actor_user_id, actor_agent, kind, subject_type, subject_id,
                           subject_revision, property_id, payload)
  VALUES (p_workspace_id, p_app, auth.uid(), coalesce(core.current_agent(), nullif(trim(p_actor_agent), '')), p_kind,
          p_subject_type, p_subject_id, p_subject_revision, p_property_id, coalesce(p_payload, '{}'::jsonb))
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

-- ---------------------------------------------------------------------------
-- 6. Access
-- ---------------------------------------------------------------------------

ALTER TABLE core.property_aliases ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.property_merges ENABLE ROW LEVEL SECURITY;
CREATE POLICY property_aliases_read ON core.property_aliases FOR SELECT TO authenticated
  USING (core.has_role(workspace_id, 'viewer'));
CREATE POLICY property_merges_read ON core.property_merges FOR SELECT TO authenticated
  USING (core.has_role(workspace_id, 'admin'));
GRANT SELECT ON core.property_aliases, core.property_merges TO authenticated;
GRANT ALL ON core.property_aliases, core.property_merges TO service_role;

REVOKE ALL ON FUNCTION core.normalize_address_canonical(text, text, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.current_property_id(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.merge_properties_unchecked(uuid, uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.merge_properties(uuid, uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.unmerge_properties(bigint, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.pk_json_expr(regclass) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.rehash_properties() FROM PUBLIC;
REVOKE ALL ON FUNCTION core.zip_tracts(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.tract_zips(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.current_agent() FROM PUBLIC;
REVOKE ALL ON FUNCTION core.emit_event(uuid, text, text, text, uuid, uuid, jsonb, integer, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION core.normalize_address_canonical(text, text, text, text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.current_property_id(uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.merge_properties(uuid, uuid, text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.unmerge_properties(bigint, text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.rehash_properties() TO service_role;
GRANT EXECUTE ON FUNCTION core.zip_tracts(text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.tract_zips(text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.current_agent() TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.emit_event(uuid, text, text, text, uuid, uuid, jsonb, integer, text) TO authenticated, service_role;

COMMIT;
