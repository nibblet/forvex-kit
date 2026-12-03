-- The shared foundation: address rule, re-hash, merges and aliases, ZIP and tract, the event
-- actor shape. Run by scripts/test-migrations.sh after 20_internal_apps.sql. Fay owns a
-- workspace; Gus is a plain member of it; Hal is an outsider.

\set ON_ERROR_STOP 1

CREATE OR REPLACE FUNCTION pg_temp.as_user(p_id uuid) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('request.jwt.claim.sub', p_id::text, false);
  PERFORM set_config('request.jwt.claim.role', 'authenticated', false);
  PERFORM set_config('request.jwt.claim.forvex_agent', '', false);
  EXECUTE 'SET ROLE authenticated';
END $$;
CREATE OR REPLACE FUNCTION pg_temp.as_server() RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('request.jwt.claim.sub', '', false);
  PERFORM set_config('request.jwt.claim.role', 'service_role', false);
  EXECUTE 'SET ROLE service_role';
END $$;
CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_what text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'FAILED: %', p_what; END IF;
  RAISE NOTICE 'ok  %', p_what;
END $$;
GRANT EXECUTE ON FUNCTION pg_temp.as_user(uuid), pg_temp.as_server(), pg_temp.check(boolean, text) TO PUBLIC;

-- Two stand-in app tables, like build.projects: one with many rows per house, one with a
-- single row per house.
CREATE SCHEMA app_test;
CREATE TABLE app_test.projects (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_id uuid NOT NULL REFERENCES core.workspaces (id) ON DELETE CASCADE,
  property_id uuid NOT NULL REFERENCES core.properties (id) ON DELETE CASCADE,
  name text
);
CREATE TABLE app_test.one_per_house (
  property_id uuid PRIMARY KEY REFERENCES core.properties (id) ON DELETE CASCADE,
  note text
);

INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
  ('00000000-0000-0000-0000-0000000000f1', 'fay@example.com', '{"full_name":"Fay"}'),
  ('00000000-0000-0000-0000-0000000000f2', 'gus@example.com', '{"full_name":"Gus"}'),
  ('00000000-0000-0000-0000-0000000000f3', 'hal@example.com', '{"full_name":"Hal"}');

SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f3');
SELECT core.start_workspace('build') AS sh \gset
SELECT (:'sh'::jsonb ->> 'workspace_id') AS ws_h \gset
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f2');
SELECT core.start_workspace('build') AS sg \gset
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f1');
SELECT core.start_workspace('build') AS sf \gset
SELECT (:'sf'::jsonb ->> 'workspace_id') AS ws_f \gset
SELECT set_config('t.ws_f', :'ws_f', false);
RESET ROLE;
INSERT INTO core.workspace_members (workspace_id, user_id, role) VALUES (:'ws_f', '00000000-0000-0000-0000-0000000000f2', 'member');

-- 1. The address rule is reecosystem's: same text, same sha256.
SELECT pg_temp.check(core.normalize_address('210 Chippewa Drive, Jeffersonville, IN 47130, USA', 'Jeffersonville', 'IN', '47130')
  = '210 CHIPPEWA DR JEFFERSONVILLE IN 47130', 'a Google Places line folds to the street, and DRIVE to DR');
SELECT pg_temp.check(core.address_hash(core.normalize_address('210 Chippewa Drive', 'Jeffersonville', 'IN', '47130'))
  = 'd3bc6e57fee274835f0722caae12226ffb657890b924c25f48c0ca2aeba306fa', 'the hash is sha256 hex of the normalized text');
SELECT pg_temp.check(core.address_hash(core.normalize_address('210 Chippewa Drive', 'Jeffersonville', 'IN', '47130'))
  = core.address_hash(core.normalize_address_canonical('210 Chippewa Drive', 'Jeffersonville', 'IN', '47130')),
  'with no period or #, the hash equals reecosystem''s canonical_address_hash');
SELECT pg_temp.check(core.normalize_address('1464 South Street', 'Louisville', 'KY', '40208') = '1464 SOUTH ST LOUISVILLE KY 40208',
  'a directional that is the street name stays');
SELECT pg_temp.check(core.normalize_address('12 Main St.', 'Louisville', 'KY', '40202') = core.normalize_address('12 MAIN ST', 'louisville', 'ky', '40202'),
  'periods still do not make a second house');

SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f1');
SELECT core.resolve_property(:'ws_f', '500 Oak Street', 'Louisville', 'KY', '40205') AS r1 \gset
SELECT core.resolve_property(:'ws_f', '500 Oak St', 'Louisville', 'KY', '40205-1234') AS r2 \gset
-- A ZIP+4 is a different address text (as in reecosystem), but the same street in the same
-- five-digit ZIP is one house (20261211000100).
SELECT pg_temp.check(core.normalize_address('500 Oak St', 'Louisville', 'KY', '40205-1234') <> core.normalize_address('500 Oak St', 'Louisville', 'KY', '40205'),
  'a ZIP+4 is a different address text (as in reecosystem)');
SELECT pg_temp.check((:'r1'::jsonb ->> 'property_id') = (:'r2'::jsonb ->> 'property_id') AND (:'r2'::jsonb ->> 'matched_by') = 'street',
  'but the same house: same street, same five-digit ZIP');
SELECT core.resolve_property(:'ws_f', '500 Oak St', 'Louisville', 'KY', '40205') AS r3 \gset
SELECT pg_temp.check((:'r1'::jsonb ->> 'property_id') = (:'r3'::jsonb ->> 'property_id') AND (:'r3'::jsonb ->> 'matched_by') = 'address',
  'Oak Street and Oak St are one house');
SELECT (:'r1'::jsonb ->> 'property_id') AS oak \gset
SELECT (:'r2'::jsonb ->> 'property_id') AS oak4 \gset
SELECT pg_temp.check((SELECT zip5 FROM core.properties WHERE id = :'oak4') = '40205', 'zip5 is the five-digit ZIP');

-- 2. Re-hash: rows saved under the old md5 rule are re-keyed, and old twins are merged.
RESET ROLE;
INSERT INTO core.properties (id, workspace_id, address_line1, city, state, zip, normalized_address, address_hash, created_at, beds)
VALUES ('00000000-0000-0000-0000-0000000a0001', :'ws_f', '9 Elm Street', 'Louisville', 'KY', '40204', '9 ELM STREET LOUISVILLE KY 40204', md5('9 ELM STREET LOUISVILLE KY 40204'), now() - interval '2 days', NULL),
       ('00000000-0000-0000-0000-0000000a0002', :'ws_f', '9 Elm St', 'Louisville', 'KY', '40204', '9 ELM ST LOUISVILLE KY 40204', md5('9 ELM ST LOUISVILLE KY 40204'), now() - interval '1 day', 3);
INSERT INTO app_test.projects (workspace_id, property_id, name) VALUES (:'ws_f', '00000000-0000-0000-0000-0000000a0002', 'Elm rehab');
INSERT INTO ref.public_record_cache (provider, lookup_key, address_hash, payload, fetched_at)
VALUES ('rentcast', md5('9 ELM ST LOUISVILLE KY 40204'), md5('9 ELM ST LOUISVILLE KY 40204'), '{"sqft": 1200}', now() - interval '1 day'),
       ('rentcast', md5('9 ELM STREET LOUISVILLE KY 40204'), md5('9 ELM STREET LOUISVILLE KY 40204'), '{"sqft": 1100}', now() - interval '3 days');
INSERT INTO ref.property_sales (parcel_key, address_hash, sale_date, price, provider)
VALUES ('hash:' || md5('9 ELM ST LOUISVILLE KY 40204'), md5('9 ELM ST LOUISVILLE KY 40204'), '2019-05-01', 90000, 'rentcast'),
       ('hash:' || md5('9 ELM STREET LOUISVILLE KY 40204'), md5('9 ELM STREET LOUISVILLE KY 40204'), '2019-05-01', 90000, 'rentcast');

SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f1');
DO $$ BEGIN
  PERFORM core.rehash_properties();
  RAISE EXCEPTION 'FAILED: a person ran the re-hash';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok  only the server re-hashes'; END $$;
SELECT pg_temp.as_server();
SELECT core.rehash_properties() AS rh \gset
SELECT pg_temp.check((:'rh'::jsonb ->> 'merged')::int = 1, 'the two Elm rows were merged');
RESET ROLE;
SELECT pg_temp.check(NOT EXISTS (SELECT 1 FROM core.properties WHERE id = '00000000-0000-0000-0000-0000000a0002'), 'the newer twin is gone');
SELECT pg_temp.check((SELECT address_hash FROM core.properties WHERE id = '00000000-0000-0000-0000-0000000a0001')
  = core.address_hash('9 ELM ST LOUISVILLE KY 40204'), 'the kept row carries the new hash');
SELECT pg_temp.check((SELECT beds FROM core.properties WHERE id = '00000000-0000-0000-0000-0000000a0001') = 3, 'a gap in the kept row is filled from the twin');
SELECT pg_temp.check((SELECT property_id FROM app_test.projects WHERE name = 'Elm rehab') = '00000000-0000-0000-0000-0000000a0001',
  'an app row on the twin now points at the kept house, not deleted by its cascade');
SELECT pg_temp.check((SELECT count(*) FROM ref.public_record_cache WHERE lookup_key = core.address_hash('9 ELM ST LOUISVILLE KY 40204')) = 1
  AND (SELECT payload ->> 'sqft' FROM ref.public_record_cache WHERE lookup_key = core.address_hash('9 ELM ST LOUISVILLE KY 40204')) = '1200',
  'the cache is re-keyed, newest answer kept');
SELECT pg_temp.check((SELECT count(*) FROM ref.property_sales WHERE parcel_key = 'hash:' || core.address_hash('9 ELM ST LOUISVILLE KY 40204')) = 1,
  'sale history is re-keyed without a duplicate');
SELECT pg_temp.check((SELECT count(*) FROM core.properties WHERE length(address_hash) <> 64) = 0, 'every property has a sha256 hash');
SELECT pg_temp.as_server();
SELECT core.rehash_properties() AS rh2 \gset
SELECT pg_temp.check((:'rh2'::jsonb ->> 'rehashed')::int = 0 AND (:'rh2'::jsonb ->> 'merged')::int = 0, 'a second re-hash changes nothing');

-- 3. Merges: admins only, one workspace, everything repointed, old id and address still lead home.
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f1');
SELECT core.resolve_property(:'ws_f', '77 Bardstwon Rd', 'Louisville', 'KY', '40204') AS typo \gset
SELECT core.resolve_property(:'ws_f', '77 Bardstown Road', 'Louisville', 'KY', '40204') AS good \gset
SELECT (:'typo'::jsonb ->> 'property_id') AS p_typo \gset
SELECT (:'good'::jsonb ->> 'property_id') AS p_good \gset
SELECT core.set_property_fact(:'p_typo', 'sqft', '1450', 'user', 'build') IS NOT NULL AS f1 \gset
SELECT core.emit_event(:'ws_f', 'build', 'build.estimate.saved', 'estimate', gen_random_uuid(), :'p_typo', '{"total": 1}') AS ev \gset
RESET ROLE;
INSERT INTO core.files (workspace_id, app, property_id, bucket, path)
VALUES (:'ws_f', 'build', :'p_typo', 'build-media', :'ws_f' || '/build/typo.jpg');
INSERT INTO app_test.projects (workspace_id, property_id, name) VALUES (:'ws_f', :'p_typo', 'Bardstown'), (:'ws_f', :'p_good', 'Bardstown 2');

SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f2');
DO $$ BEGIN
  PERFORM core.merge_properties(
    (SELECT id FROM core.properties WHERE address_line1 = '77 Bardstown Road'),
    (SELECT id FROM core.properties WHERE address_line1 = '77 Bardstwon Rd'), 'typo');
  RAISE EXCEPTION 'FAILED: a member merged';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok  a plain member cannot merge'; END $$;
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f3');
DO $$ BEGIN
  PERFORM core.merge_properties('00000000-0000-0000-0000-0000000a0001', '00000000-0000-0000-0000-0000000a0001', 'x');
  RAISE EXCEPTION 'FAILED: an outsider merged';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok  an outsider cannot merge'; END $$;

SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f1');
DO $$ BEGIN
  PERFORM core.merge_properties('00000000-0000-0000-0000-0000000a0001', (SELECT id FROM core.properties WHERE address_line1 = '77 Bardstwon Rd' AND false), 'x');
EXCEPTION WHEN no_data_found OR invalid_parameter_value THEN RAISE NOTICE 'ok  a missing property is refused'; END $$;
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f3');
SELECT core.resolve_property(:'ws_h', '1 Hal Way', 'Louisville', 'KY', '40202') AS hp \gset
SELECT pg_temp.as_server();
DO $$ BEGIN
  PERFORM core.merge_properties('00000000-0000-0000-0000-0000000a0001',
    (SELECT id FROM core.properties WHERE address_line1 = '1 Hal Way'), 'cross');
  RAISE EXCEPTION 'FAILED: merged across workspaces';
EXCEPTION WHEN invalid_parameter_value THEN RAISE NOTICE 'ok  houses of two workspaces are never merged'; END $$;

-- A one-per-house row on both sides stops the merge, and nothing moves.
RESET ROLE;
INSERT INTO app_test.one_per_house VALUES (:'p_typo', 'a'), (:'p_good', 'b');
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f1');
DO $$ BEGIN
  PERFORM core.merge_properties(
    (SELECT id FROM core.properties WHERE address_line1 = '77 Bardstown Road'),
    (SELECT id FROM core.properties WHERE address_line1 = '77 Bardstwon Rd'), 'typo');
  RAISE EXCEPTION 'FAILED: merged over a one-per-house conflict';
EXCEPTION WHEN unique_violation THEN RAISE NOTICE 'ok  a one-per-house conflict stops the merge'; END $$;
RESET ROLE;
SELECT pg_temp.check((SELECT count(*) FROM app_test.projects WHERE property_id = :'p_typo') = 1, 'the stopped merge moved nothing');
DELETE FROM app_test.one_per_house WHERE property_id = :'p_typo';

SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f1');
SELECT core.merge_properties(:'p_good', :'p_typo', 'Typo in the street name') AS m \gset
RESET ROLE;
SELECT pg_temp.check(NOT EXISTS (SELECT 1 FROM core.properties WHERE id = :'p_typo'), 'the typo house is gone');
SELECT pg_temp.check((SELECT count(*) FROM app_test.projects WHERE property_id = :'p_good') = 2, 'app rows moved to the kept house');
SELECT pg_temp.check((SELECT property_id FROM core.files WHERE path = :'ws_f' || '/build/typo.jpg') = :'p_good', 'files moved');
SELECT pg_temp.check((SELECT property_id FROM core.events WHERE id = :ev) = :'p_good', 'events moved');
SELECT pg_temp.check((SELECT sqft FROM core.properties WHERE id = :'p_good') = 1450, 'facts moved and the current value follows them');
SELECT pg_temp.check((SELECT (e ->> 'count')::int FROM core.property_merges m, jsonb_array_elements(m.moved) e
  WHERE m.dropped_property_id = :'p_typo' AND e ->> 'table' = 'app_test.projects') = 1
  AND (SELECT jsonb_array_length(e -> 'keys') FROM core.property_merges m, jsonb_array_elements(m.moved) e
  WHERE m.dropped_property_id = :'p_typo' AND e ->> 'table' = 'core.files') = 1,
  'the merge log lists every moved row by its key');
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f1');
SELECT pg_temp.check(core.current_property_id(:'p_typo') = :'p_good', 'the old id leads to the kept house');
SELECT core.resolve_property(:'ws_f', '77 Bardstwon Rd', 'Louisville', 'KY', '40204') AS again \gset
SELECT pg_temp.check((:'again'::jsonb ->> 'property_id') = :'p_good' AND (:'again'::jsonb ->> 'matched_by') = 'alias',
  'the merged-away address resolves to the kept house');
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f3');
SELECT pg_temp.check(core.current_property_id(:'p_typo') IS NULL, 'an outsider learns nothing from an old id');
SELECT pg_temp.check((SELECT count(*) FROM core.property_aliases) = 0, 'an outsider sees no aliases');

-- 3b. Undo a wrong merge: the dropped house returns with its id and its own rows.
RESET ROLE;
SELECT set_config('t.mid', (SELECT id::text FROM core.property_merges WHERE dropped_property_id = :'p_typo'), false);
SELECT set_config('t.twin_mid', (SELECT id::text FROM core.property_merges WHERE dropped_property_id = '00000000-0000-0000-0000-0000000a0002'), false);
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f2');
DO $$ BEGIN
  PERFORM core.unmerge_properties(current_setting('t.mid')::bigint, 'not the same house');
  RAISE EXCEPTION 'FAILED: a member undid a merge';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok  a plain member cannot undo a merge'; END $$;
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f1');
SELECT core.unmerge_properties(current_setting('t.mid')::bigint, 'Two different houses after all') AS um \gset
RESET ROLE;
SELECT pg_temp.check(EXISTS (SELECT 1 FROM core.properties WHERE id = :'p_typo' AND address_line1 = '77 Bardstwon Rd'), 'the dropped house is back with its own id');
SELECT pg_temp.check((SELECT count(*) FROM app_test.projects WHERE property_id = :'p_typo') = 1
  AND (SELECT count(*) FROM app_test.projects WHERE property_id = :'p_good') = 1, 'each house has its own project again');
SELECT pg_temp.check((SELECT property_id FROM core.files WHERE path = :'ws_f' || '/build/typo.jpg') = :'p_typo'
  AND (SELECT property_id FROM core.events WHERE id = :ev) = :'p_typo', 'files and events went back');
SELECT pg_temp.check((SELECT sqft FROM core.properties WHERE id = :'p_typo') = 1450 AND (SELECT sqft FROM core.properties WHERE id = :'p_good') IS NULL,
  'facts went back, and the kept house lost the value it borrowed');
SELECT pg_temp.check(NOT EXISTS (SELECT 1 FROM core.property_aliases WHERE old_property_id = :'p_typo'), 'the alias is gone');
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f1');
DO $$ BEGIN
  PERFORM core.unmerge_properties(current_setting('t.mid')::bigint, 'again');
  RAISE EXCEPTION 'FAILED: undid twice';
EXCEPTION WHEN invalid_parameter_value THEN RAISE NOTICE 'ok  a merge is undone once'; END $$;
DO $$ BEGIN
  PERFORM core.unmerge_properties(current_setting('t.twin_mid')::bigint, 'twins');
  RAISE EXCEPTION 'FAILED: re-hash twins were split';
EXCEPTION WHEN unique_violation THEN RAISE NOTICE 'ok  houses with the same address cannot be split'; END $$;
RESET ROLE;

-- 4. How an app's foreign key to core.properties should be declared: RESTRICT (Build's
--    proposal for build.projects) or NO ACTION, never CASCADE. Both keep a property while an
--    app row points at it, so only a merge can move the row, and both still let a workspace
--    delete (account deletion) cascade through properties and app rows in one statement.
RESET ROLE;
CREATE TABLE app_test.restrict_child (
  workspace_id uuid NOT NULL REFERENCES core.workspaces (id) ON DELETE CASCADE,
  property_id uuid NOT NULL REFERENCES core.properties (id) ON DELETE RESTRICT);
CREATE TABLE app_test.noaction_child (
  workspace_id uuid NOT NULL REFERENCES core.workspaces (id) ON DELETE CASCADE,
  property_id uuid NOT NULL REFERENCES core.properties (id));
INSERT INTO core.workspaces (id, name, kind) VALUES ('00000000-0000-0000-0000-00000000aaa1', 'R', 'team'), ('00000000-0000-0000-0000-00000000aaa2', 'N', 'team');
INSERT INTO core.properties (id, workspace_id, address_line1, normalized_address, address_hash) VALUES
  ('00000000-0000-0000-0000-00000000bbb1', '00000000-0000-0000-0000-00000000aaa1', '1 R St', '1 R ST', core.address_hash('1 R ST')),
  ('00000000-0000-0000-0000-00000000bbb2', '00000000-0000-0000-0000-00000000aaa2', '1 N St', '1 N ST', core.address_hash('1 N ST'));
INSERT INTO app_test.restrict_child VALUES ('00000000-0000-0000-0000-00000000aaa1', '00000000-0000-0000-0000-00000000bbb1');
INSERT INTO app_test.noaction_child VALUES ('00000000-0000-0000-0000-00000000aaa2', '00000000-0000-0000-0000-00000000bbb2');
DO $$ BEGIN
  DELETE FROM core.properties WHERE id = '00000000-0000-0000-0000-00000000bbb1';
  RAISE EXCEPTION 'FAILED: RESTRICT let a property go';
EXCEPTION WHEN foreign_key_violation OR restrict_violation THEN RAISE NOTICE 'ok  RESTRICT keeps a property with app rows'; END $$;
DO $$ BEGIN
  DELETE FROM core.properties WHERE id = '00000000-0000-0000-0000-00000000bbb2';
  RAISE EXCEPTION 'FAILED: NO ACTION let a property go';
EXCEPTION WHEN foreign_key_violation THEN RAISE NOTICE 'ok  NO ACTION keeps a property with app rows'; END $$;
DELETE FROM core.workspaces WHERE id IN ('00000000-0000-0000-0000-00000000aaa1', '00000000-0000-0000-0000-00000000aaa2');
SELECT pg_temp.check(NOT EXISTS (SELECT 1 FROM core.workspaces WHERE id IN ('00000000-0000-0000-0000-00000000aaa1', '00000000-0000-0000-0000-00000000aaa2'))
  AND NOT EXISTS (SELECT 1 FROM app_test.restrict_child) AND NOT EXISTS (SELECT 1 FROM app_test.noaction_child),
  'a workspace delete still cascades through both');

-- 5. ZIP and tract.
SELECT pg_temp.as_server();
INSERT INTO ref.zip_tracts (vintage, zip, tract_geoid, res_ratio, tot_ratio) VALUES
  ('2025Q1', '40205', '21111006800', 1, 1),
  ('2025Q2', '40205', '21111006800', 0.7, 0.68), ('2025Q2', '40205', '21111007000', 0.3, 0.32),
  ('2025Q2', '40204', '21111006800', 0.1, 0.1);
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f3');
SELECT pg_temp.check((SELECT count(*) FROM core.zip_tracts('40205-1234')) = 2, 'a ZIP lists its tracts in the newest vintage');
SELECT pg_temp.check((SELECT tract_geoid FROM core.zip_tracts('40205') LIMIT 1) = '21111006800', 'largest residential share first');
SELECT pg_temp.check((SELECT count(*) FROM core.tract_zips('21111006800')) = 2, 'a tract lists its ZIPs');
DO $$ BEGIN
  INSERT INTO ref.zip_tracts (vintage, zip, tract_geoid) VALUES ('2025Q2', '40299', '21111000100');
  RAISE EXCEPTION 'FAILED: a person wrote the crosswalk';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok  only the server loads the crosswalk'; END $$;

-- 6. Events: the actor shape.
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f1');
SELECT core.emit_event(:'ws_f', 'build', 'build.estimate.saved', 'estimate', gen_random_uuid(), :'oak', '{"total": 5}', 3) AS e1 \gset
SELECT core.emit_event(:'ws_f', 'build', 'build.estimate.saved', 'estimate', gen_random_uuid(), :'oak', '{}', 4, 'vex.coo') AS e2 \gset
SELECT set_config('request.jwt.claim.forvex_agent', 'vex.cfo', false) IS NOT NULL AS x \gset
SELECT core.emit_event(:'ws_f', 'build', 'build.estimate.saved', NULL, NULL, NULL, '{}', NULL, 'vex.coo') AS e3 \gset
SELECT set_config('request.jwt.claim.forvex_agent', '', false) IS NOT NULL AS x \gset
RESET ROLE;
SELECT pg_temp.check((SELECT actor_agent IS NULL AND subject_revision = 3 AND actor_user_id = '00000000-0000-0000-0000-0000000000f1' FROM core.events WHERE id = :e1),
  'a person''s own write has no agent, and carries the revision');
SELECT pg_temp.check((SELECT actor_agent FROM core.events WHERE id = :e2) = 'vex.coo', 'an agent acting for the person is named');
SELECT pg_temp.check((SELECT actor_agent FROM core.events WHERE id = :e3) = 'vex.cfo', 'the agent in the token wins over the argument');
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000f1');
DO $$ BEGIN
  PERFORM core.emit_event(current_setting('t.ws_f')::uuid, 'build', 'build.estimate.saved', NULL, NULL, NULL,
    jsonb_build_object('doc', repeat('x', 9000)));
  RAISE EXCEPTION 'FAILED: a large payload was kept';
EXCEPTION WHEN invalid_parameter_value THEN RAISE NOTICE 'ok  payloads stay small'; END $$;
DO $$ BEGIN
  PERFORM core.emit_event(current_setting('t.ws_f')::uuid, 'build', 'build.estimate.saved', NULL, NULL, NULL, '{}', NULL, 'Not An Agent!');
  RAISE EXCEPTION 'FAILED: a bad agent name was kept';
EXCEPTION WHEN check_violation THEN RAISE NOTICE 'ok  agent names are checked'; END $$;
SELECT pg_temp.check(core.emit_event(:'ws_f', 'build', 'build.project.created', 'project', gen_random_uuid(), :'oak') > 0,
  'the old seven-argument call still works');

RESET ROLE;
DROP SCHEMA app_test CASCADE;
