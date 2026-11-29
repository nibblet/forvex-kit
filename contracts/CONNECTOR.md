# Connector contract v1: forvex-apps to reecosystem

**Version:** 1.0.0 (`contracts/connector-version.json`). **Status:** draft for review, 2026-11-29.
**Sides:** a forvex-apps app (Scan on the phone, Build through forvex-apps-api) is the
**client**. REcontrol is the **server**, on reecosystem's behalf.

This is the only link between forvex-apps and reecosystem. There are no shared tables, no
foreign keys across projects, and no database credentials on either side.

## Rules

1. **One way.** forvex-apps pushes into reecosystem. reecosystem never writes to forvex-apps,
   and forvex-apps never stores reecosystem business data. The deal list a picker shows is
   fetched live and cached on the phone only; forvex-apps-api passes it through without saving it.
2. **Optional and off by default.** The Connect button shows only when the workspace's
   entitlement has `features.readvise_link = true`, or in Paul's private build. Until Paul
   decides otherwise this is his feature.
3. **References, not keys.** Each side keeps opaque references to the other:
   forvex-apps in `core.connector_refs (app, local_type, local_id, remote_type, remote_id)`,
   reecosystem in its own rows as `source = {app, workspace_id, object_id}`. Either side can be
   down without breaking the other.
4. **Idempotent pushes.** Every push carries an `idempotency_key`. Sending it again returns
   the first result and changes nothing.
5. **Versioned.** Every request sends `Forvex-Connector-Version: 1.0`. The server answers a
   major version it doesn't speak with `426` and `error.code = "unsupported_version"`.
   Additive changes bump the minor version; anything else is v2.

## Sign-in (OAuth 2.1 through REcontrol)

REcontrol's existing authorization server (the one behind the forVEX MCP connector) issues
the tokens: authorization code with PKCE (S256), public clients, rotating refresh tokens.

| | Scan (phone) | Build and others (server) |
|---|---|---|
| Client | `forvex-scan` | `forvex-apps-api` |
| Redirect URI | `forvexscan://connector/callback` | `https://api.forvex.app/api/connector/recontrol/callback` |
| Token kept in | Keychain (shared forVEX group) | `core.connector_links.refresh_token_ciphertext`, AES-256-GCM |
| Started by | `ASWebAuthenticationSession` | `GET /api/connector/recontrol/start` |

- **Scope:** `connector:v1`. A token with this scope can call only the endpoints below, never
  the MCP tools, and an `mcp:tools` token can't call these.
- **Who the token acts as:** the reecosystem user who signed in. Every endpoint is limited by
  that user's row-level security in reecosystem, exactly as their own REadvise session would be.
- **Revoking:** Disconnect calls `POST /api/oauth/revoke` with the refresh token, then the client
  forgets it (`core.connector_links.status = 'revoked'`). Deleting a forvex-apps account deletes
  its links.
- **Access token lifetime:** 1 hour. Refresh tokens rotate on every use (REcontrol already keeps
  a short grace window for a retried refresh).

## Endpoints

Base URL: `https://<recontrol host>/api/connector/v1`. JSON in and out, `Authorization: Bearer <access token>`.

### `GET /whoami`

```json
{ "user_id": "…", "email": "you@example.com", "workspaces": [{ "id": "…", "name": "…" }], "contract_version": "1.0.0" }
```

The client stores `user_id` and the chosen workspace as `remote_user_id` and
`remote_workspace_id` on the link. Email is shown once on the Connect screen and not stored.

### `GET /deals?workspace_id=…&q=…&limit=25&cursor=…`

The picker for Scan's "Attach to deal" and Build's "Pick a deal". Newest activity first; `q`
matches the address.

```json
{
  "deals": [
    { "id": "…", "address": "12 Main St", "city": "Louisville", "state": "KY", "zip": "40202",
      "status": "under_contract", "updated_at": "2026-11-28T15:02:11Z" }
  ],
  "next_cursor": null
}
```

### `POST /documents` then `PUT` then `POST /documents/{id}/complete`

Scan pushes a captured document to a deal. The phone never writes reecosystem tables or storage
directly: REcontrol creates the `core.deal_documents` row, the storage object and the lane event.

1. Ask for an upload:

   ```json
   {
     "workspace_id": "…", "deal_id": "…",
     "filename": "Purchase agreement.pdf", "content_type": "application/pdf",
     "size_bytes": 482113, "sha256": "…", "kind": "purchase_agreement",
     "idempotency_key": "scan:<scan document id>:v1",
     "source": { "app": "scan", "workspace_id": "<forvex-apps workspace or device id>", "object_id": "<scan document id>" }
   }
   ```

   Answer: `{ "document_id": "…", "upload": { "url": "…", "headers": { … }, "expires_at": "…" } }`
   or, on a repeated key, `{ "document_id": "…", "status": "complete" }` with no upload.
2. `PUT` the bytes to `upload.url` with `upload.headers`. The URL is single-use and expires in 10 minutes.
3. `POST /documents/{document_id}/complete` with `{}`. REcontrol checks size and sha256, then
   writes the row and the lane event. Answer: `{ "document_id": "…", "status": "complete" }`.

`kind` is one of reecosystem's document kinds (REcontrol publishes the list at `GET /document-kinds`);
an unknown kind is stored as `other`.

### `POST /estimate-summaries`

Build sends an estimate's summary to a deal, so REadvise reads the snapshot instead of
joining Build's tables.

```json
{
  "workspace_id": "…", "deal_id": "…",
  "idempotency_key": "build:<estimate id>:<estimate revision>",
  "source": { "app": "build", "workspace_id": "…", "object_id": "<estimate id>", "revision": 7 },
  "summary": {
    "version": 1,
    "total_rehab": 48250.00,
    "contingency": { "percent": 0.10, "amount": 4386.36, "included": true },
    "categories": { "Kitchen": 14200.00, "Flooring": 6100.00, "Other": 1250.00 },
    "computed_at": "2026-11-29T16:20:00.000Z",
    "estimate_url": "https://build.forvex.app/e/…"
  }
}
```

`summary` is Build's `rehab_summary` shape (version 1) as REadvise reads it today, plus an
optional link back. Answer: `{ "snapshot_id": "…", "deal_id": "…" }`. A newer revision for the
same estimate replaces the deal's current snapshot; older ones stay as history.

## Errors

```json
{ "error": { "code": "deal_not_found", "message": "That deal isn't in this workspace." } }
```

| HTTP | code | Client does |
|---|---|---|
| 400 | `invalid_request` | Show the message |
| 401 | `invalid_token` | Refresh once, then mark the link `needs_reconnect` |
| 403 | `insufficient_scope`, `workspace_forbidden` | Show "Reconnect to REadvise" |
| 404 | `deal_not_found`, `document_not_found` | Refresh the picker |
| 409 | `upload_incomplete`, `checksum_mismatch` | Retry the upload with the same key |
| 413 | `too_large` (documents over 50 MB) | Show the message |
| 426 | `unsupported_version` | Ask for an app update |
| 429 | `rate_limited` (with `Retry-After`) | Back off |
| 5xx | `server_error` | Retry with the same key, with backoff |

## What REcontrol adds (Phase 1, in reecosystem)

Nothing here is built in Phase 0, and nothing in reecosystem changes until Paul starts Phase 1.

- `connector:v1` in `SUPPORTED_SCOPES`, and `normalizeScope` that keeps it instead of forcing `mcp:tools`.
- `forvexscan://connector` in the custom-scheme redirect allowlist (`api.forvex.app` is already covered by `*.forvex.app`).
- The five routes above under `app/api/connector/v1`, each checking the `connector:v1` scope.
  The existing MCP tools (`forvex_list_deals`, `forvex_register_document`, `forvex_link_document`)
  already hold most of the logic.
- A `rehab_summary` snapshot table on the deal, which REadvise reads.
