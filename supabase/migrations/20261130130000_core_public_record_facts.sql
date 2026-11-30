-- forvex-apps core: public-record facts that every app can use (Build now, Deal and Run later).
--
-- 1. core.property_facts.source is a kind, not a vendor: user > county > public_record >
--    import > ai. The vendor goes in the new provider column (rentcast, realie, ...). Existing
--    'realie' rows become public_record / realie.
-- 2. More fields: stories (also a column on core.properties), roof_type, foundation_type,
--    exterior_type, architecture_style, heating and cooling ({"has": bool, "type": text}),
--    subdivision, zoning, legal_description and owner_occupied. Fields that aren't columns on
--    core.properties live only as facts; core.property_current_facts gives the winning value
--    of every field.
-- 3. Sale history and tax records, global and server-written: ref.property_sales and
--    ref.property_taxes, keyed by parcel (APN and county), else by address hash.
-- 4. Lookups are counted centrally: ref.public_record_calls, one row per provider per UTC month,
--    so every app shares one monthly allowance. The server reaches the cache, the counter and
--    the history through core.public_record_* (ref is not served by the API).
-- 5. A RentCast answer is kept for 12 months; other providers keep the 180-day default.
--
-- Owner names and mailing addresses stay only in ref.public_record_cache: no field, column or
-- table here holds them.

BEGIN;

-- ---------------------------------------------------------------------------
-- 1 and 2. Fact sources, providers and fields
-- ---------------------------------------------------------------------------

ALTER TABLE core.property_facts DROP CONSTRAINT property_facts_source_check;
ALTER TABLE core.property_facts DROP CONSTRAINT property_facts_field_check;
ALTER TABLE core.property_facts ADD COLUMN provider text;

UPDATE core.property_facts SET source = 'public_record', provider = 'realie' WHERE source = 'realie';

ALTER TABLE core.property_facts
  ADD CONSTRAINT property_facts_source_check
    CHECK (source IN ('user', 'county', 'public_record', 'import', 'ai')),
  ADD CONSTRAINT property_facts_provider_check
    CHECK (provider IS NULL OR provider ~ '^[a-z][a-z0-9_]*$'),
  ADD CONSTRAINT property_facts_public_record_provider
    CHECK (source <> 'public_record' OR provider IS NOT NULL),
  ADD CONSTRAINT property_facts_field_check CHECK (field IN (
    'beds', 'baths', 'sqft', 'year_built', 'lot_sqft', 'property_type', 'county', 'apn', 'latitude', 'longitude',
    'stories', 'roof_type', 'foundation_type', 'exterior_type', 'architecture_style', 'heating', 'cooling',
    'subdivision', 'zoning', 'legal_description', 'owner_occupied')),
  -- heating and cooling are {"has": true|false|null, "type": "..."|null}.
  ADD CONSTRAINT property_facts_hvac_shape CHECK (
    field NOT IN ('heating', 'cooling') OR (jsonb_typeof(value) = 'object' AND value ?| ARRAY['has', 'type']));

ALTER TABLE core.properties ADD COLUMN stories numeric(4, 1);

CREATE OR REPLACE FUNCTION core.fact_source_rank(p_source text)
RETURNS integer
LANGUAGE sql
IMMUTABLE
SET search_path = core, public
AS $$
  SELECT CASE p_source
    WHEN 'user' THEN 5 WHEN 'county' THEN 4 WHEN 'public_record' THEN 3 WHEN 'import' THEN 2 WHEN 'ai' THEN 1
    ELSE 0 END;
$$;

-- The fields that are also columns on core.properties, and their types.
CREATE FUNCTION core.property_fact_column_type(p_field text)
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
    ELSE NULL END;
$$;

DROP FUNCTION core.set_property_fact(uuid, text, jsonb, text, text, text, timestamptz);

-- Records a fact and refreshes the property's current value for that field (when the field is
-- a column). A value equal to the newest one from the same source and provider is not stored
-- again, so re-reading the same public record is safe.
CREATE FUNCTION core.set_property_fact(
  p_property_id uuid,
  p_field text,
  p_value jsonb,
  p_source text DEFAULT 'user',
  p_app text DEFAULT NULL,
  p_source_ref text DEFAULT NULL,
  p_observed_at timestamptz DEFAULT now(),
  p_provider text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_ws uuid;
  v_best jsonb;
  v_last jsonb;
  v_type text := core.property_fact_column_type(p_field);
  v_recorded boolean := false;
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

  SELECT f.value INTO v_last FROM core.property_facts f
  WHERE f.property_id = p_property_id AND f.field = p_field AND f.source = p_source
    AND f.provider IS NOT DISTINCT FROM p_provider
  ORDER BY f.observed_at DESC, f.id DESC
  LIMIT 1;

  IF v_last IS DISTINCT FROM p_value THEN
    INSERT INTO core.property_facts (property_id, field, value, source, provider, source_ref, app, observed_at, recorded_by)
    VALUES (p_property_id, p_field, p_value, p_source, p_provider, p_source_ref, p_app, coalesce(p_observed_at, now()), auth.uid());
    v_recorded := true;
  END IF;

  SELECT f.value INTO v_best FROM core.property_facts f
  WHERE f.property_id = p_property_id AND f.field = p_field
  ORDER BY core.fact_source_rank(f.source) DESC, f.observed_at DESC, f.id DESC
  LIMIT 1;

  IF v_type IS NOT NULL THEN
    EXECUTE format('UPDATE core.properties SET %I = ($1 #>> ''{}'')::%s WHERE id = $2', p_field, v_type)
      USING v_best, p_property_id;
  END IF;

  RETURN jsonb_build_object('property_id', p_property_id, 'field', p_field, 'current', v_best, 'recorded', v_recorded);
END;
$$;

-- The winning value of every field for each property, with where it came from. Row-level
-- security on core.property_facts applies (security_invoker).
CREATE VIEW core.property_current_facts WITH (security_invoker = true) AS
SELECT DISTINCT ON (f.property_id, f.field)
  f.property_id, f.field, f.value, f.source, f.provider, f.app, f.observed_at
FROM core.property_facts f
ORDER BY f.property_id, f.field, core.fact_source_rank(f.source) DESC, f.observed_at DESC, f.id DESC;

-- ---------------------------------------------------------------------------
-- 3. Sale history and tax records (global, server-written)
-- ---------------------------------------------------------------------------

-- 'APN|COUNTY' when both are known, else 'hash:<address hash>'.
CREATE FUNCTION core.parcel_key(p_apn text, p_county text, p_address_hash text)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = core, public
AS $$
  SELECT CASE
    WHEN nullif(trim(p_apn), '') IS NOT NULL AND nullif(trim(p_county), '') IS NOT NULL
      THEN upper(trim(p_apn)) || '|' || upper(trim(p_county))
    WHEN nullif(trim(p_address_hash), '') IS NOT NULL THEN 'hash:' || trim(p_address_hash)
    ELSE NULL END;
$$;

CREATE TABLE ref.property_sales (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  parcel_key text NOT NULL,
  apn text,
  county text,
  address_hash text,
  sale_date date NOT NULL,
  price numeric(14, 2) CHECK (price IS NULL OR price >= 0),
  source text NOT NULL DEFAULT 'public_record' CHECK (source IN ('county', 'public_record', 'import')),
  provider text CHECK (provider IS NULL OR provider ~ '^[a-z][a-z0-9_]*$'),
  recorded_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE NULLS NOT DISTINCT (parcel_key, sale_date, source, provider)
);
CREATE INDEX property_sales_hash_idx ON ref.property_sales (address_hash);

CREATE TABLE ref.property_taxes (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  parcel_key text NOT NULL,
  apn text,
  county text,
  address_hash text,
  tax_year integer NOT NULL CHECK (tax_year BETWEEN 1900 AND 2200),
  assessed_value numeric(14, 2) CHECK (assessed_value IS NULL OR assessed_value >= 0),
  land_value numeric(14, 2) CHECK (land_value IS NULL OR land_value >= 0),
  improvement_value numeric(14, 2) CHECK (improvement_value IS NULL OR improvement_value >= 0),
  tax_amount numeric(14, 2) CHECK (tax_amount IS NULL OR tax_amount >= 0),
  source text NOT NULL DEFAULT 'public_record' CHECK (source IN ('county', 'public_record', 'import')),
  provider text CHECK (provider IS NULL OR provider ~ '^[a-z][a-z0-9_]*$'),
  recorded_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE NULLS NOT DISTINCT (parcel_key, tax_year, source, provider)
);
CREATE INDEX property_taxes_hash_idx ON ref.property_taxes (address_hash);

ALTER TABLE ref.property_sales ENABLE ROW LEVEL SECURITY;
ALTER TABLE ref.property_taxes ENABLE ROW LEVEL SECURITY;
GRANT ALL ON ref.property_sales, ref.property_taxes TO service_role;

-- ---------------------------------------------------------------------------
-- 4 and 5. Central lookup count, cache access and history (server only)
-- ---------------------------------------------------------------------------

CREATE TABLE ref.public_record_calls (
  provider text NOT NULL,
  month date NOT NULL,
  calls integer NOT NULL DEFAULT 0 CHECK (calls >= 0),
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (provider, month)
);
ALTER TABLE ref.public_record_calls ENABLE ROW LEVEL SECURITY;
GRANT ALL ON ref.public_record_calls TO service_role;

-- How long a provider's answer is kept.
CREATE FUNCTION core.public_record_ttl(p_provider text)
RETURNS interval
LANGUAGE sql
IMMUTABLE
SET search_path = core, public
AS $$
  SELECT CASE p_provider WHEN 'rentcast' THEN interval '12 months' ELSE interval '180 days' END;
$$;

UPDATE ref.public_record_cache SET expires_at = fetched_at + core.public_record_ttl(provider) WHERE provider = 'rentcast';

-- The cached answer for one provider and lookup key, or null.
CREATE FUNCTION core.public_record_get(p_provider text, p_lookup_key text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = core, ref, public
AS $$
DECLARE
  v_row ref.public_record_cache%ROWTYPE;
BEGIN
  IF NOT core.is_service_role() THEN
    RAISE EXCEPTION 'Only the server reads public records.' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_row FROM ref.public_record_cache WHERE provider = p_provider AND lookup_key = p_lookup_key;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;
  RETURN jsonb_build_object('payload', v_row.payload, 'fetched_at', v_row.fetched_at, 'expires_at', v_row.expires_at,
                            'apn', v_row.apn, 'county', v_row.county, 'address_hash', v_row.address_hash);
END;
$$;

-- Saves (or replaces) an answer. Without an expiry it is kept for the provider's TTL.
CREATE FUNCTION core.public_record_save(
  p_provider text,
  p_lookup_key text,
  p_payload jsonb,
  p_address_hash text DEFAULT NULL,
  p_apn text DEFAULT NULL,
  p_county text DEFAULT NULL,
  p_expires_at timestamptz DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, ref, public
AS $$
BEGIN
  IF NOT core.is_service_role() THEN
    RAISE EXCEPTION 'Only the server saves public records.' USING ERRCODE = '42501';
  END IF;
  INSERT INTO ref.public_record_cache (provider, lookup_key, address_hash, apn, county, payload, fetched_at, expires_at)
  VALUES (p_provider, p_lookup_key, p_address_hash, nullif(trim(p_apn), ''), nullif(trim(p_county), ''), p_payload, now(),
          coalesce(p_expires_at, now() + core.public_record_ttl(p_provider)))
  ON CONFLICT (provider, lookup_key) DO UPDATE
    SET address_hash = coalesce(excluded.address_hash, ref.public_record_cache.address_hash),
        apn = coalesce(excluded.apn, ref.public_record_cache.apn),
        county = coalesce(excluded.county, ref.public_record_cache.county),
        payload = excluded.payload,
        fetched_at = excluded.fetched_at,
        expires_at = excluded.expires_at;
END;
$$;

-- Takes one lookup from this month's allowance (shared by every app). False at the limit.
CREATE FUNCTION core.public_record_reserve(p_provider text, p_limit integer)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, ref, public
AS $$
DECLARE
  v_month date := date_trunc('month', now() AT TIME ZONE 'UTC')::date;
  v_calls integer;
BEGIN
  IF NOT core.is_service_role() THEN
    RAISE EXCEPTION 'Only the server counts public-record lookups.' USING ERRCODE = '42501';
  END IF;
  INSERT INTO ref.public_record_calls (provider, month) VALUES (p_provider, v_month)
  ON CONFLICT (provider, month) DO NOTHING;
  UPDATE ref.public_record_calls
  SET calls = calls + 1, updated_at = now()
  WHERE provider = p_provider AND month = v_month AND calls < greatest(p_limit, 0)
  RETURNING calls INTO v_calls;
  RETURN v_calls IS NOT NULL;
END;
$$;

-- Gives back a lookup the provider didn't bill (no match, or an error).
CREATE FUNCTION core.public_record_release(p_provider text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, ref, public
AS $$
BEGIN
  IF NOT core.is_service_role() THEN
    RAISE EXCEPTION 'Only the server counts public-record lookups.' USING ERRCODE = '42501';
  END IF;
  UPDATE ref.public_record_calls
  SET calls = calls - 1, updated_at = now()
  WHERE provider = p_provider AND month = date_trunc('month', now() AT TIME ZONE 'UTC')::date AND calls > 0;
END;
$$;

-- This month's count for a provider.
CREATE FUNCTION core.public_record_usage(p_provider text)
RETURNS integer
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = core, ref, public
AS $$
BEGIN
  IF NOT core.is_service_role() THEN
    RAISE EXCEPTION 'Only the server reads public-record usage.' USING ERRCODE = '42501';
  END IF;
  RETURN coalesce((SELECT calls FROM ref.public_record_calls
    WHERE provider = p_provider AND month = date_trunc('month', now() AT TIME ZONE 'UTC')::date), 0);
END;
$$;

-- Saves sales and tax years read from a public record. p_sales: [{"date","price"}],
-- p_taxes: [{"year","assessed_value","land_value","improvement_value","tax_amount"}].
-- A row that already exists is updated, so re-reading a record is safe.
CREATE FUNCTION core.public_record_save_history(
  p_apn text,
  p_county text,
  p_address_hash text,
  p_provider text,
  p_sales jsonb DEFAULT '[]',
  p_taxes jsonb DEFAULT '[]',
  p_source text DEFAULT 'public_record'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = core, ref, public
AS $$
DECLARE
  v_key text := core.parcel_key(p_apn, p_county, p_address_hash);
  v_sales integer := 0;
  v_taxes integer := 0;
BEGIN
  IF NOT core.is_service_role() THEN
    RAISE EXCEPTION 'Only the server records sales and taxes.' USING ERRCODE = '42501';
  END IF;
  IF v_key IS NULL THEN
    RAISE EXCEPTION 'A parcel number and county, or an address hash, is required.' USING ERRCODE = '22023';
  END IF;

  INSERT INTO ref.property_sales (parcel_key, apn, county, address_hash, sale_date, price, source, provider)
  SELECT v_key, nullif(trim(p_apn), ''), nullif(trim(p_county), ''), p_address_hash,
         (s ->> 'date')::date, nullif(s ->> 'price', '')::numeric, p_source, p_provider
  FROM jsonb_array_elements(coalesce(p_sales, '[]')) s
  WHERE nullif(s ->> 'date', '') IS NOT NULL
  ON CONFLICT (parcel_key, sale_date, source, provider) DO UPDATE
    SET price = coalesce(excluded.price, ref.property_sales.price),
        address_hash = coalesce(ref.property_sales.address_hash, excluded.address_hash),
        recorded_at = now();
  GET DIAGNOSTICS v_sales = ROW_COUNT;

  INSERT INTO ref.property_taxes (parcel_key, apn, county, address_hash, tax_year, assessed_value, land_value,
                                  improvement_value, tax_amount, source, provider)
  SELECT v_key, nullif(trim(p_apn), ''), nullif(trim(p_county), ''), p_address_hash, (t ->> 'year')::integer,
         nullif(t ->> 'assessed_value', '')::numeric, nullif(t ->> 'land_value', '')::numeric,
         nullif(t ->> 'improvement_value', '')::numeric, nullif(t ->> 'tax_amount', '')::numeric, p_source, p_provider
  FROM jsonb_array_elements(coalesce(p_taxes, '[]')) t
  WHERE nullif(t ->> 'year', '') IS NOT NULL
  ON CONFLICT (parcel_key, tax_year, source, provider) DO UPDATE
    SET assessed_value = coalesce(excluded.assessed_value, ref.property_taxes.assessed_value),
        land_value = coalesce(excluded.land_value, ref.property_taxes.land_value),
        improvement_value = coalesce(excluded.improvement_value, ref.property_taxes.improvement_value),
        tax_amount = coalesce(excluded.tax_amount, ref.property_taxes.tax_amount),
        address_hash = coalesce(ref.property_taxes.address_hash, excluded.address_hash),
        recorded_at = now();
  GET DIAGNOSTICS v_taxes = ROW_COUNT;

  RETURN jsonb_build_object('parcel_key', v_key, 'sales', v_sales, 'taxes', v_taxes);
END;
$$;

-- Sales and tax years for a workspace's property, newest first. Viewers and up.
CREATE FUNCTION core.property_history(p_property_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = core, ref, public
AS $$
DECLARE
  v_p core.properties%ROWTYPE;
  v_parcel text;
  v_hash text;
BEGIN
  SELECT * INTO v_p FROM core.properties WHERE id = p_property_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Property not found' USING ERRCODE = 'P0002';
  END IF;
  IF NOT (core.is_service_role() OR core.has_role(v_p.workspace_id, 'viewer')) THEN
    RAISE EXCEPTION 'Only workspace members can read a property.' USING ERRCODE = '42501';
  END IF;
  v_parcel := core.parcel_key(v_p.apn, v_p.county, NULL);
  v_hash := 'hash:' || v_p.address_hash;
  RETURN jsonb_build_object(
    'sales', coalesce((SELECT jsonb_agg(jsonb_build_object('date', s.sale_date, 'price', s.price, 'source', s.source,
                                                           'provider', s.provider) ORDER BY s.sale_date DESC)
                       FROM ref.property_sales s
                       WHERE s.parcel_key = v_parcel OR s.parcel_key = v_hash OR s.address_hash = v_p.address_hash), '[]'),
    'taxes', coalesce((SELECT jsonb_agg(jsonb_build_object('year', t.tax_year, 'assessed_value', t.assessed_value,
                                                           'land_value', t.land_value, 'improvement_value', t.improvement_value,
                                                           'tax_amount', t.tax_amount, 'source', t.source,
                                                           'provider', t.provider) ORDER BY t.tax_year DESC)
                       FROM ref.property_taxes t
                       WHERE t.parcel_key = v_parcel OR t.parcel_key = v_hash OR t.address_hash = v_p.address_hash), '[]'));
END;
$$;

GRANT SELECT ON core.property_current_facts TO authenticated, service_role;

REVOKE ALL ON FUNCTION core.property_fact_column_type(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.set_property_fact(uuid, text, jsonb, text, text, text, timestamptz, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.parcel_key(text, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.public_record_ttl(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.public_record_get(text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.public_record_save(text, text, jsonb, text, text, text, timestamptz) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.public_record_reserve(text, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.public_record_release(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.public_record_usage(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.public_record_save_history(text, text, text, text, jsonb, jsonb, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.property_history(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION core.property_fact_column_type(text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.set_property_fact(uuid, text, jsonb, text, text, text, timestamptz, text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.parcel_key(text, text, text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.public_record_ttl(text) TO service_role;
GRANT EXECUTE ON FUNCTION core.public_record_get(text, text) TO service_role;
GRANT EXECUTE ON FUNCTION core.public_record_save(text, text, jsonb, text, text, text, timestamptz) TO service_role;
GRANT EXECUTE ON FUNCTION core.public_record_reserve(text, integer) TO service_role;
GRANT EXECUTE ON FUNCTION core.public_record_release(text) TO service_role;
GRANT EXECUTE ON FUNCTION core.public_record_usage(text) TO service_role;
GRANT EXECUTE ON FUNCTION core.public_record_save_history(text, text, text, text, jsonb, jsonb, text) TO service_role;
GRANT EXECUTE ON FUNCTION core.property_history(uuid) TO authenticated, service_role;

COMMIT;
