-- forvex-apps core: correct a house's address in place (same id), for houses made from typed text
-- that kept the city in the street line ("538 wainwright ave louisville louisville", no city).
-- Run's historical lead import made about a thousand such houses on Dec 4 2026; a later entry of
-- the same house typed properly matched none of them.
--
-- core.correct_property_address(property, street line, city, state, zip, unit) re-keys the house
-- under the address rule. It changes nothing when another house in the workspace already has
-- that address, or the same street line in the same five-digit ZIP: it answers 'twin' with that
-- house, to be merged instead. Each change is logged in core.property_address_changes with the
-- address as it was, so it can be put back (the same function, with the old values).
-- Workspace admins and the server.

BEGIN;

CREATE TABLE core.property_address_changes (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  workspace_id uuid NOT NULL REFERENCES core.workspaces (id) ON DELETE CASCADE,
  property_id uuid NOT NULL REFERENCES core.properties (id) ON DELETE CASCADE,
  old_address jsonb NOT NULL,
  new_address jsonb NOT NULL,
  reason text NOT NULL,
  actor_user_id uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX property_address_changes_property_idx ON core.property_address_changes (property_id);
CREATE INDEX property_address_changes_ws_idx ON core.property_address_changes (workspace_id, created_at);
ALTER TABLE core.property_address_changes ENABLE ROW LEVEL SECURITY;
CREATE POLICY property_address_changes_read ON core.property_address_changes FOR SELECT TO authenticated
  USING (core.has_role(workspace_id, 'admin'));
GRANT SELECT ON core.property_address_changes TO authenticated;
GRANT ALL ON core.property_address_changes TO service_role;

CREATE FUNCTION core.correct_property_address(
  p_property_id uuid,
  p_address_line1 text,
  p_city text,
  p_state text,
  p_zip text,
  p_unit text DEFAULT NULL,
  p_reason text DEFAULT 'address corrected'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  p core.properties%ROWTYPE;
  v_line1 text := trim(coalesce(p_address_line1, ''));
  v_unit text := nullif(trim(p_unit), '');
  v_city text := nullif(trim(p_city), '');
  v_state text := nullif(upper(trim(p_state)), '');
  v_zip text := nullif(trim(p_zip), '');
  v_zip5 text := substring(coalesce(p_zip, '') FROM '^\s*([0-9]{5})');
  v_norm text;
  v_hash text;
  v_street text;
  v_twin uuid;
BEGIN
  SELECT * INTO p FROM core.properties WHERE id = p_property_id FOR UPDATE;
  IF p.id IS NULL THEN
    RAISE EXCEPTION 'Property not found' USING ERRCODE = 'P0002';
  END IF;
  IF NOT (core.is_service_role() OR core.has_role(p.workspace_id, 'admin')) THEN
    RAISE EXCEPTION 'Only workspace admins can correct an address' USING ERRCODE = '42501';
  END IF;
  IF v_line1 !~ '^[0-9]' THEN
    RAISE EXCEPTION 'A street line starts with the house number' USING ERRCODE = '22023';
  END IF;
  IF v_state IS NOT NULL AND v_state !~ '^[A-Z]{2}$' THEN
    RAISE EXCEPTION 'A state is two letters' USING ERRCODE = '22023';
  END IF;

  v_norm := core.normalize_address(v_line1 || CASE WHEN v_unit IS NOT NULL THEN ' ' || v_unit ELSE '' END, v_city, v_state, v_zip);
  v_hash := core.address_hash(v_norm);
  IF v_hash = p.address_hash AND v_line1 = p.address_line1 AND v_city IS NOT DISTINCT FROM p.city
     AND v_state IS NOT DISTINCT FROM p.state AND v_zip IS NOT DISTINCT FROM p.zip AND v_unit IS NOT DISTINCT FROM p.unit THEN
    RETURN jsonb_build_object('status', 'unchanged', 'property_id', p.id);
  END IF;

  -- Another house already at that address, or on that street line in that ZIP: merge, don't rename.
  SELECT id INTO v_twin FROM core.properties
  WHERE workspace_id = p.workspace_id AND id <> p.id AND address_hash = v_hash;
  IF v_twin IS NULL AND v_zip5 IS NOT NULL THEN
    v_street := core.street_key(v_line1, v_unit);
    SELECT id INTO v_twin FROM core.properties
    WHERE workspace_id = p.workspace_id AND id <> p.id AND zip5 = v_zip5 AND core.street_key(address_line1, unit) = v_street
    ORDER BY created_at LIMIT 1;
  END IF;
  IF v_twin IS NOT NULL THEN
    RETURN jsonb_build_object('status', 'twin', 'property_id', p.id, 'twin_id', v_twin);
  END IF;

  INSERT INTO core.property_address_changes (workspace_id, property_id, old_address, new_address, reason, actor_user_id)
  VALUES (p.workspace_id, p.id,
          jsonb_build_object('address_line1', p.address_line1, 'unit', p.unit, 'city', p.city, 'state', p.state, 'zip', p.zip),
          jsonb_build_object('address_line1', v_line1, 'unit', v_unit, 'city', v_city, 'state', v_state, 'zip', v_zip),
          coalesce(nullif(trim(p_reason), ''), 'address corrected'), auth.uid());

  UPDATE core.properties
  SET address_line1 = v_line1, unit = v_unit, city = v_city, state = v_state, zip = v_zip,
      normalized_address = v_norm, address_hash = v_hash
  WHERE id = p.id;
  RETURN jsonb_build_object('status', 'corrected', 'property_id', p.id);
END;
$$;

REVOKE ALL ON FUNCTION core.correct_property_address(uuid, text, text, text, text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.correct_property_address(uuid, text, text, text, text, text, text) TO authenticated, service_role;

COMMIT;
