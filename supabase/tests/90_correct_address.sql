-- Correcting a house's address in place (20261215000100): the city out of the street line, a
-- twin refused, admins only, and a log row to put it back. Runs after 30_shared_foundation.sql
-- (Fay owns a workspace there; Gus is a plain member).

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

-- A house made from typed text, the city stuck in the street line, and a proper house nearby.
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f2');
SELECT core.resolve_property(:'ws', '538 wainwright ave louisville louisville', NULL, 'KY', '40217') ->> 'property_id' AS bad \gset
SELECT core.resolve_property(:'ws', '1330 weller ave louisville louisville', NULL, 'KY', '40208') ->> 'property_id' AS bad2 \gset
SELECT core.resolve_property(:'ws', '1330 Weller Ave', 'Louisville', 'KY', '40208') ->> 'property_id' AS good2 \gset
SELECT set_config('t.bad', :'bad', false);
SELECT pg_temp.check(:'bad2' <> :'good2', 'the typed-text house and the proper one start as two houses');

-- 1. A member can't.
DO $$ BEGIN
  PERFORM core.correct_property_address(current_setting('t.bad')::uuid, '538 Wainwright Ave', 'Louisville', 'KY', '40217');
  RAISE EXCEPTION 'FAILED: a member corrected an address';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok  a member cannot correct an address';
END $$ LANGUAGE plpgsql;

-- 2. The owner corrects it: same id, new key, logged; the proper address now finds it.
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f1');
SELECT core.correct_property_address(:'bad', '538 Wainwright Ave', 'Louisville', 'KY', '40217', NULL, 'city out of the street line') AS fix \gset
SELECT pg_temp.check((:'fix'::jsonb ->> 'status') = 'corrected', 'the owner corrects the address');
SELECT pg_temp.check((SELECT address_line1 = '538 Wainwright Ave' AND city = 'Louisville' FROM core.properties WHERE id = :'bad'), 'the house keeps its id with the new address');
SELECT pg_temp.check((SELECT old_address ->> 'address_line1' FROM core.property_address_changes WHERE property_id = :'bad') = '538 wainwright ave louisville louisville',
  'the old address is logged');
SELECT core.resolve_property(:'ws', '538 Wainwright Avenue', 'Louisville', 'KY', '40217') AS again \gset
SELECT pg_temp.check((:'again'::jsonb ->> 'property_id') = :'bad' AND NOT (:'again'::jsonb ->> 'created')::boolean, 'the address typed properly finds the house');
SELECT pg_temp.check((core.correct_property_address(:'bad', '538 Wainwright Ave', 'Louisville', 'KY', '40217') ->> 'status') = 'unchanged',
  'the same address again changes nothing');

-- 3. A twin is refused, not renamed into a duplicate.
SELECT core.correct_property_address(:'bad2', '1330 weller ave', 'Louisville', 'KY', '40208') AS twin \gset
SELECT pg_temp.check((:'twin'::jsonb ->> 'status') = 'twin' AND (:'twin'::jsonb ->> 'twin_id') = :'good2', 'a house that already exists is named as the twin');
SELECT pg_temp.check((SELECT address_line1 FROM core.properties WHERE id = :'bad2') = '1330 weller ave louisville louisville', 'the twin is left as it was');

-- 4. Put back from the log.
SELECT core.correct_property_address(:'bad', '538 wainwright ave louisville louisville', NULL, 'KY', '40217', NULL, 'undo') AS undo \gset
SELECT pg_temp.check((:'undo'::jsonb ->> 'status') = 'corrected' AND (SELECT city IS NULL FROM core.properties WHERE id = :'bad'), 'the old address can be put back');
SELECT pg_temp.check((SELECT count(*) FROM core.property_address_changes WHERE property_id = :'bad') = 2, 'each change is logged');

-- 5. Not a street line.
DO $$ BEGIN
  PERFORM core.correct_property_address(current_setting('t.bad')::uuid, 'Wainwright Ave', 'Louisville', 'KY', '40217');
  RAISE EXCEPTION 'FAILED: a street line with no number';
EXCEPTION WHEN invalid_parameter_value THEN RAISE NOTICE 'ok  a street line needs its house number';
END $$ LANGUAGE plpgsql;

-- 6. One city in the street line and none in the city field already keys like the proper address;
--    correcting it keeps the key and fills the city.
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f2');
SELECT core.resolve_property(:'ws', '77 Elm St shepherdsville', NULL, 'KY', '40165') ->> 'property_id' AS one \gset
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f1');
SELECT core.correct_property_address(:'one', '77 Elm St', 'Shepherdsville', 'KY', '40165') AS same \gset
SELECT pg_temp.check((:'same'::jsonb ->> 'status') = 'corrected' AND (SELECT city FROM core.properties WHERE id = :'one') = 'Shepherdsville',
  'a house keyed the same is corrected in place, not called its own twin');
