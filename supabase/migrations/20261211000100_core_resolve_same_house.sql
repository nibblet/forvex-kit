-- forvex-apps core: one house, one property id, even when the city or a stray character differs
-- (Run's connector audit, Dec 3 2026).
--
-- core.resolve_property matched on the full address hash (street, city, state, ZIP), then a
-- merged-away hash, then the parcel (APN + county). On forvex-apps that left two pairs of
-- duplicates in Paul's workspace, each from Deal or Build address entry next to Run's import:
--   347 E Fleming Ln, "New Pekin" vs "Pekin", same ZIP (the import had no parcel);
--   1535 Wurtele Ave, typed "1535 Wurtele Ave40, Louiisville" (Deal had the parcel, the import didn't).
-- A Deal deal then started a second Run record on a house already in rehab, and Build's rehab did
-- not show on the contract record.
--
-- Two more steps before a new row is made, in this order:
--   street  the same street line (normalized, unit included) in the same five-digit ZIP, whatever
--           the city says. Exactly one such house, or none is chosen.
--   place   the same house number within about 30 m (the caller's latitude and longitude), when
--           neither address has a unit. Exactly one such house, or none is chosen.
-- The result's matched_by names the step. Nothing else changes: same arguments, same rights.

BEGIN;

-- The street line alone, by the same rule as the full address (city, state and ZIP left out).
CREATE FUNCTION core.street_key(p_address_line1 text, p_unit text DEFAULT NULL)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = core, public
AS $$
  SELECT core.normalize_address(trim(coalesce(p_address_line1, ''))
    || CASE WHEN nullif(trim(p_unit), '') IS NOT NULL THEN ' ' || trim(p_unit) ELSE '' END, NULL, NULL, NULL);
$$;

-- A unit in the street line itself ("5100 US-42 APT 434"): such a house is never matched by place.
CREATE FUNCTION core.has_unit_word(p_line text)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
SET search_path = core, public
AS $$
  SELECT coalesce(upper(p_line) ~ '(\m(APT|APARTMENT|UNIT|STE|SUITE|LOT|BLDG|FL)\M|#)', false);
$$;

CREATE INDEX properties_street_zip_idx ON core.properties (workspace_id, zip5, core.street_key(address_line1, unit))
  WHERE zip5 IS NOT NULL;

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
  v_ids uuid[];
  v_how text := 'address';
  v_state text := nullif(upper(trim(p_state)), '');
  v_zip5 text := substring(coalesce(p_zip, '') FROM '^\s*([0-9]{5})');
  v_street text;
  v_number text;
BEGIN
  IF NOT (core.has_role(p_workspace_id, 'member') OR core.is_service_role()) THEN
    RAISE EXCEPTION 'Only workspace members can add a property.' USING ERRCODE = '42501';
  END IF;
  v_norm := core.normalize_address(v_line1, p_city, v_state, p_zip);
  IF v_norm IS NULL THEN
    RAISE EXCEPTION 'An address is required' USING ERRCODE = '22023';
  END IF;
  v_hash := core.address_hash(v_norm);
  v_street := core.street_key(p_address_line1, p_unit);
  v_number := substring(v_street FROM '^([0-9]+[A-Z]?)\M');

  -- One lock per street line and ZIP (else per hash), so two apps typing the same house a little
  -- differently at the same moment still make one row.
  PERFORM pg_advisory_xact_lock(hashtext('core.properties:' || p_workspace_id::text || ':' ||
    CASE WHEN v_zip5 IS NOT NULL AND v_street IS NOT NULL THEN v_zip5 || ':' || v_street ELSE v_hash END));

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
  IF v_id IS NULL AND v_zip5 IS NOT NULL AND v_street IS NOT NULL THEN
    SELECT array_agg(id) INTO v_ids FROM core.properties
    WHERE workspace_id = p_workspace_id AND zip5 = v_zip5 AND core.street_key(address_line1, unit) = v_street;
    IF cardinality(v_ids) = 1 THEN
      v_id := v_ids[1];
      v_how := 'street';
    END IF;
  END IF;
  IF v_id IS NULL AND p_latitude IS NOT NULL AND p_longitude IS NOT NULL AND v_number IS NOT NULL
     AND nullif(trim(p_unit), '') IS NULL AND NOT core.has_unit_word(p_address_line1) THEN
    SELECT array_agg(id) INTO v_ids FROM core.properties
    WHERE workspace_id = p_workspace_id
      AND latitude BETWEEN p_latitude - 0.0003 AND p_latitude + 0.0003
      AND longitude BETWEEN p_longitude - 0.0004 AND p_longitude + 0.0004
      AND unit IS NULL AND NOT core.has_unit_word(address_line1)
      AND substring(core.street_key(address_line1, NULL) FROM '^([0-9]+[A-Z]?)\M') = v_number;
    IF cardinality(v_ids) = 1 THEN
      v_id := v_ids[1];
      v_how := 'place';
    END IF;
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

REVOKE ALL ON FUNCTION core.street_key(text, text), core.has_unit_word(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.street_key(text, text), core.has_unit_word(text) TO authenticated, service_role;
REVOKE ALL ON FUNCTION core.resolve_property(uuid, text, text, text, text, text, text, text, double precision, double precision) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.resolve_property(uuid, text, text, text, text, text, text, text, double precision, double precision)
  TO authenticated, service_role;

COMMIT;
