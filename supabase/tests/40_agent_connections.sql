-- Named agent connections: core.current_agent() from an OAuth token's client. Run by
-- scripts/test-migrations.sh after the other tests.

\set ON_ERROR_STOP 1

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_what text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'FAILED: %', p_what; END IF;
  RAISE NOTICE 'ok  %', p_what;
END $$;
GRANT EXECUTE ON FUNCTION pg_temp.check(boolean, text) TO PUBLIC;

INSERT INTO auth.users (id, email) VALUES
  ('00000000-0000-0000-0000-0000000004a1', 'agent-owner@example.com'),
  ('00000000-0000-0000-0000-0000000004b1', 'other@example.com');

SELECT set_config('request.jwt.claim.role', 'authenticated', false);
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000004a1', false);
SELECT set_config('request.jwt.claim.forvex_agent', '', false);
SELECT set_config('request.jwt.claim.client_id', '', false);
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000004a1","role":"authenticated"}', false);
SET ROLE authenticated;

SELECT pg_temp.check(core.current_agent() IS NULL AND core.current_client_id() IS NULL, 'a signed-in session is no agent');

-- An OAuth token (PostgREST sets request.jwt.claims) for a client not named yet.
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000004a1","role":"authenticated","client_id":"client-claude-1"}', false);
SELECT pg_temp.check(core.current_client_id() = 'client-claude-1', 'the token''s client is read');
SELECT pg_temp.check(core.current_agent() = 'mcp.client', 'an unnamed connector is still an agent');
DO $$ BEGIN
  INSERT INTO core.agent_connections (user_id, client_id, agent) VALUES ('00000000-0000-0000-0000-0000000004a1', 'client-claude-1', 'vex.ceo');
  RAISE EXCEPTION 'FAILED: an agent named its own connection';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok  an agent can''t name its own connection'; END $$;

-- The person, signed in, names it.
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000004a1","role":"authenticated"}', false);
INSERT INTO core.agent_connections (user_id, client_id, agent, label) VALUES ('00000000-0000-0000-0000-0000000004a1', 'client-claude-1', 'vex.coo', 'Claude on my phone');
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000004a1","role":"authenticated","client_id":"client-claude-1"}', false);
SELECT pg_temp.check(core.current_agent() = 'vex.coo', 'a named connection writes as its agent');

-- The forvex_agent claim wins.
SELECT set_config('request.jwt.claim.forvex_agent', 'vex.cfo', false);
SELECT pg_temp.check(core.current_agent() = 'vex.cfo', 'a token minted for an agent keeps its name');
SELECT set_config('request.jwt.claim.forvex_agent', '', false);

-- Someone else's token through the same client is not that agent, and can't see the name.
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000004b1', false);
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000004b1","role":"authenticated","client_id":"client-claude-1"}', false);
SELECT pg_temp.check(core.current_agent() = 'mcp.client', 'a name is one person''s');
SELECT pg_temp.check(NOT EXISTS (SELECT 1 FROM core.agent_connections), 'another person sees none of it');
DO $$ BEGIN
  INSERT INTO core.agent_connections (user_id, client_id, agent) VALUES ('00000000-0000-0000-0000-0000000004a1', 'client-x', 'vex.cmo');
  RAISE EXCEPTION 'FAILED: named a connection for someone else';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok  no one names a connection for someone else'; END $$;

RESET ROLE;
SELECT set_config('request.jwt.claims', '', false);
SELECT set_config('request.jwt.claim.client_id', '', false);
