-- The read-only preview lists the houses the re-hash will merge, and changes nothing.

\set ON_ERROR_STOP 1

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_what text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'FAILED: %', p_what; END IF;
  RAISE NOTICE 'ok  %', p_what;
END $$;

INSERT INTO core.workspaces (id, name, kind) VALUES ('00000000-0000-0000-0000-00000000cc01', 'Preview', 'team');
INSERT INTO core.properties (id, workspace_id, address_line1, city, state, zip, normalized_address, address_hash, created_at)
VALUES ('00000000-0000-0000-0000-00000000cc11', '00000000-0000-0000-0000-00000000cc01', '3 Pine Lane', 'Louisville', 'KY', '40207', '3 PINE LANE LOUISVILLE KY 40207', md5('3 PINE LANE LOUISVILLE KY 40207'), now() - interval '2 days'),
       ('00000000-0000-0000-0000-00000000cc12', '00000000-0000-0000-0000-00000000cc01', '3 Pine Ln', 'Louisville', 'KY', '40207', '3 PINE LN LOUISVILLE KY 40207', md5('3 PINE LN LOUISVILLE KY 40207'), now() - interval '1 day'),
       ('00000000-0000-0000-0000-00000000cc13', '00000000-0000-0000-0000-00000000cc01', '4 Pine Ln', 'Louisville', 'KY', '40207', '4 PINE LN LOUISVILLE KY 40207', md5('4 PINE LN LOUISVILLE KY 40207'), now());

\set out_file `mktemp`
\o :out_file
\i supabase/preview/rehash_preview.sql
\o
\set out `cat :out_file`
SELECT pg_temp.check(:'out' LIKE '%00000000-0000-0000-0000-00000000cc11%3 Pine Lane, Louisville%00000000-0000-0000-0000-00000000cc12%3 Pine Ln, Louisville%',
  'the preview lists the twin pair, keeping the older');
SELECT pg_temp.check(:'out' NOT LIKE '%4 Pine Ln%', 'a house with no twin is not listed');
SELECT pg_temp.check((SELECT count(*) FROM core.properties WHERE workspace_id = '00000000-0000-0000-0000-00000000cc01') = 3
  AND to_regprocedure('pg_temp.normalize_address(text,text,text,text)') IS NULL, 'the preview changed nothing');

SELECT core.rehash_properties() AS rh \gset
SELECT pg_temp.check(NOT EXISTS (SELECT 1 FROM core.properties WHERE id = '00000000-0000-0000-0000-00000000cc12')
  AND EXISTS (SELECT 1 FROM core.properties WHERE id = '00000000-0000-0000-0000-00000000cc11'), 'the re-hash merges the same pair the preview listed');
DELETE FROM core.workspaces WHERE id = '00000000-0000-0000-0000-00000000cc01';
