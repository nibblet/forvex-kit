# forvex-apps core schema

The Supabase project **forvex-apps** holds the public forVEX apps. Its `core` schema is small on
purpose: identity, workspaces, entitlements and billing, property, events, files and account
deletion. Everything else lives in an app schema (`scan`, `train`, `build`, `deal`, and the private `run` schemas) or in `ref`.

**The rules**

- Core migrations live only here, in `supabase/migrations`. Apps never alter core.
- No HomeVestors or other business data goes into forvex-apps before Paul's cutover.
- Every foreign key to `auth.users`, `core.users` or `core.workspaces` says `ON DELETE CASCADE`
  or `ON DELETE SET NULL`.
- Clients read through row-level security and change things only through the functions below.
  Billing, usage and AI rows are written only by forvex-apps-api with the service role.
- No backup tables in the database. Every log table has a retention period.
- Types are generated from the live schema (`supabase gen types`), never hand-written.

## Tables

| Area | Table | What it holds |
|---|---|---|
| Apps | `core.apps` | One row per app: bundle ids, trial, daily AI cap, deletion hooks, `internal` for private apps (Run) |
| People | `core.users` | `id = auth.users.id`. Name, email, time zone, channels, default workspace, platform role |
| | `core.app_accounts` | Which apps a person opened, last workspace per app, trial used |
| Workspaces | `core.workspaces` | `personal` or `team`, owner, and the shared settings (home market: ZIP, market, city, state, point, time zone; logo, colour). See [LOCATION.md](./LOCATION.md) |
| | `core.workspace_members` | Role: `owner`, `admin`, `member`, `viewer` |
| | `core.workspace_invites` | Email invites, by token hash |
| Billing | `core.entitlements` | One row per workspace per app: tier, source, trial, billing status, seats, feature flags |
| | `core.app_products` | App Store product id to app, tier and period |
| | `core.subscriptions` | One row per App Store original transaction, every app |
| | `core.plan_limits` | Tier, meter, limit, period (day, month, lifetime), per (workspace or user) |
| Usage | `core.usage_events` | One row per paid action, idempotent (25 months) |
| | `core.usage_counters` | Running totals, so a limit check is one read |
| AI | `core.ai_calls` | One row per model call: feature, tokens, audio, `cost_usd` (400 days) |
| | `ref.ai_prices` | Dated prices per provider and model |
| House | `core.properties` | Address identity, location (2020 Census tract `tract_geoid`, five-digit `zip5`), current physical facts. The one property spine for every app |
| | `core.property_aliases` | An id (and address hash) merged away, and the house it now leads to |
| | `core.property_merges` | One row per merge: both rows as they were and every moved row by primary key, so it can be undone (admins read it) |
| | `ref.zip_tracts` | HUD USPS ZIP-tract crosswalk by quarterly vintage, server-loaded |
| | `core.property_facts` | Every fact with source kind (`user` > `county` > `public_record` > `import` > `ai`), provider (`rentcast`, `realie`…) and date. Fields: the property columns plus stories, roof, foundation, exterior, architecture style, heating and cooling (`{has, type}`), subdivision, zoning, legal description, owner occupied |
| | `core.property_current_facts` (view) | The winning value of every field, with source, provider and date |
| | `ref.public_record_cache` | Public-record lookups, cached once for everyone (RentCast 12 months, others 180 days). The only place owner names and mailing addresses are kept |
| | `ref.public_record_calls` | Lookups per provider per UTC month, shared by every app |
| | `ref.property_sales`, `ref.property_taxes` | Sale history and tax years, global, keyed by parcel (APN and county), address hash as fallback |
| Ledger | `core.events` | `<app>.<noun>.<verb>` events, joined by id, with the person (`actor_user_id`), the agent that acted for them (`actor_agent`) the subject's revision and its `origin` (trigger, service or request: act on another app's event only when it is trigger or service). Payload under 8 KB |
| Files | `core.files` | Storage objects, path `{workspace}/{app}/…` |
| Connector | `core.connector_links` | A workspace's optional link to reecosystem (encrypted token) |
| | `core.connector_refs` | What was pushed where |
| Deletion | `core.file_purge_queue`, `core.account_deletions` | See [ACCOUNT_DELETION.md](./ACCOUNT_DELETION.md) |
| Admin | `core.admin_audit_log` | Before and after, with a reason (7 years) |

App settings are not in core. Each app keeps `<app>.workspace_settings` (one row per workspace)
and `<app>.user_settings` (one row per person), with typed columns.

## Functions

| Call | Who | Does |
|---|---|---|
| `core.start_workspace(app, workspace_id?)` | person, after every sign-in | Creates the person, opens the app account, makes a personal workspace the first time, makes sure the workspace has the app, returns person, workspace, workspaces and plan |
| `core.set_workspace_location(workspace_id, zip, city, state, market_id, market_label, time_zone?, latitude?, longitude?, actor?)` | server (forvex-apps-api, after an owner or admin check) | Sets the workspace's home market. `core.workspace_location_json(workspace)` is the shape every reader returns. See [LOCATION.md](./LOCATION.md) |
| `core.rpc_workspace_plan(workspace_id, app)` | member | The Plan row: tier, trial, billing status, renewal |
| `core.has_app(workspace_id, app)` | member, server | True when the workspace holds an open entitlement for the app. An internal app counts only with an admin grant. False for outsiders |
| `core.rpc_create_invite`, `rpc_accept_invite`, `rpc_set_member_role`, `rpc_remove_member` | owner, admin, invitee | Membership changes. A workspace always keeps an owner |
| `core.resolve_property(workspace_id, address…, apn?, county?)` | member | The only way to create a property. Returns `matched_by`: `address`, `alias` (an address merged away), `parcel` or `created` |
| `core.merge_properties(keep, drop, reason)` | admin, server | Repoints every foreign key to `core.properties` (any schema, found from the catalog), logs the dropped row, leaves an alias, deletes `drop`. A one-per-house conflict in an app table stops it with the table named |
| `core.unmerge_properties(merge_id, reason)` | admin, server | Undoes a merge: the dropped house returns with its id, every moved row (logged by primary key) goes back, the kept house gets its own columns back |
| `core.current_property_id(id)` | viewer, server | The house an id leads to today, following a merge |
| `core.rehash_properties()` | server | Recomputes every address hash under the current rule, merges new twins, re-keys the public-record cache and history. Run once by migration 20261202000100; safe to run again |
| `core.zip_tracts(zip)`, `core.tract_zips(tract)` | anyone signed in | The crosswalk, newest vintage |
| `core.set_property_fact(property_id, field, value, source, app?, source_ref?, observed_at?, provider?)` | member (`user` source), server (others) | Records a fact (skips a repeat of the newest value from the same source and provider) and refreshes the column, when the field is one |
| `core.property_history(property_id)` | viewer | The house's sales and tax years, newest first |
| `core.public_record_get`, `_save`, `_reserve`, `_release`, `_usage`, `_save_history` | server | The public-record cache, the central monthly lookup count, and sales and taxes (`ref` isn't served by the API) |
| `core.emit_event(workspace_id, app, kind, subject_type?, subject_id?, property_id?, payload?, subject_revision?, actor_agent?)` | member, server | Appends to the ledger. Call it in SQL in the same transaction as the write. The token's `forvex_agent` claim wins over `actor_agent` |
| `core.check_limit(workspace_id, user_id, app, meter)` | member (for themselves), server | Allowed, used, remaining, resets_at |
| `core.record_usage(…, idempotency_key)` | server | Records a paid action, enforces the limit atomically |
| `core.apply_app_store_subscription(…)` | server, after Apple's signature check | Records the subscription and sets the tier |
| `core.record_ai_call(…)`, `core.ai_budget(workspace_id, app)` | server (the AI gateway) | Cost ledger and the daily cap |
| `core.reserve_ai(workspace_id, user_id, app, feature, meter?, idempotency_key?, reserve_usd?)`, `core.settle_ai(reservation_id, ok)` | server (the AI gateway) | Reserve the meter and the daily cap atomically before a model call (calls in flight count), settle after: the meter is recorded only on success. A reservation left open stops counting after 10 minutes |
| `core.rpc_account_deletion_plan`, `core.rpc_delete_account` | person | Account deletion |
| `core.admin_grant_entitlement`, `core.admin_create_workspace`, `core.admin_delete_account` | platform admin | Audited admin actions |
| `core.purge_old_logs()` | server, daily | Retention |

## Internal apps

forVEX Run is internal (`core.apps.internal`): people can't see its row, it has no App Store
products, and only `core.admin_grant_entitlement` can give it to a workspace (a trigger refuses
any other source). `core.start_workspace('run')` is refused, before it writes anything, to a
person with no entitled workspace. Every policy on a private table checks both
`core.has_role(workspace_id, …)` and `core.has_app(workspace_id, 'run')`.
`supabase/tests/20_internal_apps.sql` proves a public-only user sees zero private rows.

## The address rule

One rule for the ecosystem, the same as reecosystem's `core.canonical_address_hash`:
`core.normalize_address` drops periods and `#`, then applies `core.normalize_address_canonical`
(reecosystem's function, copied as is: commas and USA out, a city/state/ZIP already in the street
line dropped, USPS suffixes folded: STREET to ST, DRIVE to DR, …; directionals kept).
`core.address_hash` is the sha256 hex of the result. For any address without a period or `#`,
forvex-apps and reecosystem give the same hash. A ZIP+4 is different text from its five-digit
ZIP, as in reecosystem.

## Merging two houses

`core.merge_properties` is the only way two property rows become one. It finds every foreign
key that points at `core.properties` in any schema, so a new app table is covered without a core
change. App foreign keys to `core.properties` say `ON DELETE RESTRICT` or `NO ACTION`, never
`CASCADE`: then a house can't disappear with app rows still on it, and deleting a workspace still
cascades (both tested in `30_shared_foundation.sql`). An app table that allows one row per house
must be resolved by the app before a merge; the merge stops and names it. The old id and the old
address keep leading to the kept house (`core.current_property_id`, and `resolve_property`'s alias
match). See `contracts/SHARED_FOUNDATION.md` for what each app holds by id.

## The census tract and ZIP

`core.properties.tract_geoid` is the 2020 Census tract GEOID (11 digits). The server stamps it
from the Census geocoder as a `public_record` fact with provider `census`; people can't set it.
`zip5` is the five-digit ZIP from the address. Tract and ZIP are equal market keys; HUD's USPS
crosswalk in `ref.zip_tracts` joins them. Neighborhoods are private and are not in core.

## Lessons from reecosystem

From a read of reecosystem's live core schema on 2026-11-29 (132 tables, definitions only):

| reecosystem | forvex-apps |
|---|---|
| `core.user_id_map` because ids changed once | `core.users.id = auth.users.id` from day one |
| Teams and workspaces, `team_id` on workspaces | Workspaces only. Add an organisation layer only for multi-office franchises |
| `core.handle_new_user` trigger made a workspace for every sign-in from any app | No trigger. `core.start_workspace(app)` |
| Three sign-in methods (REST password, cookie bridge, supabase-swift) | Sign in with Apple plus an email code, all through the Supabase SDK, shared Keychain |
| Each app edited the app CHECK constraint; plan and billing in `features` jsonb | `core.apps` registry by foreign key; real columns; jsonb for flags only |
| `rebuild.app_store_subscriptions` for one app | `core.subscriptions` for every app |
| `property_links`, `deal_links`, `property_merge_audit` | `core.resolve_property` only, one per workspace per address hash, parcel id second |
| One properties row mixed address, facts, owner, liens, pipeline stage and an engine setting | Properties, facts with sources, and app state on the app's own record |
| `property_api_cache` per workspace | `ref.public_record_cache` once, globally |
| Market on the workspace (Build) and on the profile (Train) | Once, on `core.workspaces` |
| Backup tables and unbounded logs in core | None; every log has a retention period |

## Still open

- The shared Keychain group needs every forVEX app under one Apple team id. Scan's bundle
  prefix is `com.forvex` and the others are `app.forvex`; that is fine for a Keychain group,
  but check the team id is the same.
