-- Named agent connections for OAuth clients.
--
-- Apps' MCP servers (forVEX Run first) sign agents in with Supabase Auth's OAuth 2.1 server, so
-- an agent's token is an ordinary access token for the person who approved it, with the OAuth
-- client's id in its client_id claim. A person names each client they approved ("this Claude
-- connector is vex.coo"); core.current_agent() then reads the name from the token's client, so
-- every write through it is recorded as that agent and is undoable. No access token hook and no
-- secrets: the mapping is a table the person owns.
--
-- current_agent() order: the forvex_agent claim (a token minted for an agent), then the person's
-- name for the token's client_id, then 'mcp.client' for any OAuth client not named yet, so an
-- unnamed connector's writes are still an agent's. A session from signing in has no client_id
-- and no agent.

BEGIN;

CREATE TABLE core.agent_connections (
  user_id uuid NOT NULL REFERENCES auth.users (id) ON DELETE CASCADE,
  -- Supabase Auth's OAuth client id, as in the token's client_id claim.
  client_id text NOT NULL CHECK (length(client_id) BETWEEN 1 AND 200),
  agent text NOT NULL CHECK (agent ~ '^[a-z][a-z0-9_.-]{1,62}$'),
  label text CHECK (label IS NULL OR length(label) <= 120),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, client_id)
);
CREATE TRIGGER agent_connections_touch BEFORE UPDATE ON core.agent_connections
  FOR EACH ROW EXECUTE FUNCTION core.touch_updated_at();

ALTER TABLE core.agent_connections ENABLE ROW LEVEL SECURITY;
-- A person sees and names only their own connections. An agent can't rename itself.
CREATE POLICY agent_connections_own_read ON core.agent_connections FOR SELECT TO authenticated
  USING (user_id = auth.uid());
CREATE POLICY agent_connections_own_insert ON core.agent_connections FOR INSERT TO authenticated
  WITH CHECK (user_id = auth.uid() AND core.current_agent() IS NULL);
CREATE POLICY agent_connections_own_update ON core.agent_connections FOR UPDATE TO authenticated
  USING (user_id = auth.uid() AND core.current_agent() IS NULL)
  WITH CHECK (user_id = auth.uid());
CREATE POLICY agent_connections_own_delete ON core.agent_connections FOR DELETE TO authenticated
  USING (user_id = auth.uid() AND core.current_agent() IS NULL);
GRANT SELECT, INSERT, UPDATE, DELETE ON core.agent_connections TO authenticated;
GRANT ALL ON core.agent_connections TO service_role;

-- The token's OAuth client, or null for a session from signing in.
CREATE FUNCTION core.current_client_id()
RETURNS text
LANGUAGE sql
STABLE
SET search_path = core, public
AS $$
  SELECT nullif(coalesce(
    nullif(current_setting('request.jwt.claim.client_id', true), ''),
    (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'client_id')), '');
$$;

-- SECURITY DEFINER to read the mapping under its own policies' check (current_agent is called
-- inside those policies). Reads only the caller's own row.
CREATE OR REPLACE FUNCTION core.current_agent()
RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = core, public
AS $$
DECLARE
  v_claim text;
  v_client text;
  v_agent text;
BEGIN
  v_claim := nullif(coalesce(
    nullif(current_setting('request.jwt.claim.forvex_agent', true), ''),
    (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'forvex_agent')), '');
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;
  v_client := core.current_client_id();
  IF v_client IS NULL THEN
    RETURN NULL;
  END IF;
  SELECT c.agent INTO v_agent FROM core.agent_connections c WHERE c.user_id = auth.uid() AND c.client_id = v_client;
  RETURN coalesce(v_agent, 'mcp.client');
END;
$$;

REVOKE ALL ON FUNCTION core.current_client_id() FROM PUBLIC;
REVOKE ALL ON FUNCTION core.current_agent() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.current_client_id() TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION core.current_agent() TO authenticated, service_role;

COMMIT;
