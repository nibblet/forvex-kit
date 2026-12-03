-- One house, one property id: the same street in the same ZIP whatever the city, and the same
-- house number on the same spot despite a stray character (20261211000100). Runs after
-- 30_shared_foundation.sql (Fay owns a workspace there; Gus is a plain member).

\set ON_ERROR_STOP 1

CREATE OR REPLACE FUNCTION pg_temp.as_user(p_id uuid) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('request.jwt.claim.sub', p_id::text, false);
  PERFORM set_config('request.jwt.claim.role', 'authenticated', false);
  PERFORM set_config('request.jwt.claim.forvex_agent', '', false);
  EXECUTE 'SET ROLE authenticated';
END $$;
CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_what text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'FAILED: %', p_what; END IF;
  RAISE NOTICE 'ok  %', p_what;
END $$;
GRANT EXECUTE ON FUNCTION pg_temp.as_user(uuid), pg_temp.check(boolean, text) TO PUBLIC;

SELECT m.workspace_id AS ws FROM core.workspace_members m JOIN core.workspaces w ON w.id = m.workspace_id
WHERE m.user_id = '00000000-0000-0000-0000-0000000000f2' AND m.role = 'member'
  AND w.owner_user_id = '00000000-0000-0000-0000-0000000000f1' LIMIT 1 \gset
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f2');

-- 1. Same street and ZIP, another city name: one house.
SELECT core.resolve_property(:'ws', '347 E FLEMING LN', 'Pekin', 'IN', '47165', NULL, NULL, NULL, 38.49, -86.0) AS a \gset
SELECT core.resolve_property(:'ws', '347 E Fleming Lane', 'New Pekin', 'IN', '47165', NULL, 'Washington', '881425000026000014') AS b \gset
SELECT pg_temp.check((:'a'::jsonb ->> 'property_id') = (:'b'::jsonb ->> 'property_id') AND (:'b'::jsonb ->> 'matched_by') = 'street',
  'the same street in the same ZIP is one house, whatever the city');
SELECT pg_temp.check((SELECT apn = '881425000026000014' AND county = 'Washington' FROM core.properties WHERE id = (:'b'::jsonb ->> 'property_id')::uuid),
  'the match fills in the parcel it lacked');

-- 2. A stray character on the same spot: one house.
SELECT core.resolve_property(:'ws', '1535 WURTELE AVE', 'Louisville', 'KY', '40208', NULL, NULL, NULL, 38.22510, -85.76240) AS c \gset
SELECT core.resolve_property(:'ws', '1535 Wurtele Ave40', 'Louiisville', 'KY', '40208', NULL, NULL, NULL, 38.22512, -85.76243) AS d \gset
SELECT pg_temp.check((:'c'::jsonb ->> 'property_id') = (:'d'::jsonb ->> 'property_id') AND (:'d'::jsonb ->> 'matched_by') = 'place',
  'the same house number on the same spot is one house');

-- 3. Not one house: a unit, the next house, another ZIP.
SELECT core.resolve_property(:'ws', '5100 US-42', 'Louisville', 'KY', '40241', NULL, NULL, NULL, 38.30, -85.58) AS e \gset
SELECT core.resolve_property(:'ws', '5100 US-42 APT 434', 'Louisville', 'KY', '40241', NULL, NULL, NULL, 38.30, -85.58) AS f \gset
SELECT pg_temp.check((:'f'::jsonb ->> 'created')::boolean, 'an apartment is not its building');
SELECT core.resolve_property(:'ws', '5100 US-42', 'Louisville', 'KY', '40241', '12') AS g \gset
SELECT pg_temp.check((:'g'::jsonb ->> 'created')::boolean, 'a unit is not its building');
SELECT core.resolve_property(:'ws', '1537 Wurtele Ave', 'Louisville', 'KY', '40208', NULL, NULL, NULL, 38.22515, -85.76250) AS h \gset
SELECT pg_temp.check((:'h'::jsonb ->> 'created')::boolean, 'the house next door is its own house');
SELECT core.resolve_property(:'ws', '347 E Fleming Ln', 'Salem', 'IN', '47167') AS i \gset
SELECT pg_temp.check((:'i'::jsonb ->> 'created')::boolean, 'the same street in another ZIP is another house');

-- 4. Two candidates: none is chosen.
SELECT core.resolve_property(:'ws', '9 Twin Ct', 'Louisville', 'KY', '40205', NULL, NULL, NULL, 38.20, -85.70);
SELECT core.resolve_property(:'ws', '9 Twin Ct', 'Louisville', 'KY', '40206', NULL, NULL, NULL, 38.20050, -85.70000);
SELECT core.resolve_property(:'ws', '9 Twin Ctt', 'Louisvile', 'KY', '40207', NULL, NULL, NULL, 38.20025, -85.70000) AS j \gset
SELECT pg_temp.check((:'j'::jsonb ->> 'created')::boolean, 'with two look-alikes nearby, none is guessed');

-- 5. An exact address still matches first.
SELECT core.resolve_property(:'ws', '1535 Wurtele Ave', 'Louisville', 'KY', '40208') AS k \gset
SELECT pg_temp.check((:'k'::jsonb ->> 'matched_by') = 'address' AND (:'k'::jsonb ->> 'property_id') = (:'c'::jsonb ->> 'property_id'),
  'the exact address matches first');
RESET ROLE;
