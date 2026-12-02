-- Read-only preview of what migration 20261202000100 will merge. Paste into the SQL editor and
-- run before applying. It copies the new address rule into temporary functions, lists every pair
-- of houses in a workspace that the new rule makes one (the newer is merged into the older), and
-- rolls back, so nothing is kept. Generated from the migration; supabase/tests/31_rehash_preview.sql
-- checks it lists the same pairs the migration's re-hash merges.

BEGIN;

CREATE FUNCTION pg_temp.normalize_address_canonical(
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

CREATE FUNCTION pg_temp.normalize_address(address_line1 text, city text DEFAULT NULL, state text DEFAULT NULL, zip text DEFAULT NULL)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = core, public
AS $$
  SELECT pg_temp.normalize_address_canonical(
    regexp_replace(coalesce(address_line1, ''), '[.#]', '', 'g'),
    regexp_replace(coalesce(city, ''), '[.#]', '', 'g'),
    regexp_replace(coalesce(state, ''), '[.#]', '', 'g'),
    regexp_replace(coalesce(zip, ''), '[.#]', '', 'g'));
$$;

CREATE FUNCTION pg_temp.address_hash(p_normalized text)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = core, public
AS $$
  SELECT CASE WHEN p_normalized IS NULL THEN NULL ELSE encode(sha256(convert_to(p_normalized, 'UTF8')), 'hex') END;
$$;


WITH n AS (
  SELECT p.id, p.workspace_id, p.created_at, p.address_line1, p.city, p.zip,
         pg_temp.address_hash(coalesce(pg_temp.normalize_address(
           p.address_line1 || CASE WHEN p.unit IS NOT NULL THEN ' ' || p.unit ELSE '' END, p.city, p.state, p.zip),
           p.normalized_address)) AS new_hash
  FROM core.properties p
), ranked AS (
  SELECT n.*, first_value(n.id) OVER w AS keep_id
  FROM n WINDOW w AS (PARTITION BY n.workspace_id, n.new_hash ORDER BY n.created_at, n.id)
)
SELECT r.workspace_id, r.keep_id, k.address_line1 || coalesce(', ' || k.city, '') AS keep_address,
       r.id AS drop_id, r.address_line1 || coalesce(', ' || r.city, '') AS drop_address
FROM ranked r JOIN core.properties k ON k.id = r.keep_id
WHERE r.id <> r.keep_id
ORDER BY r.workspace_id, keep_address;

ROLLBACK;
