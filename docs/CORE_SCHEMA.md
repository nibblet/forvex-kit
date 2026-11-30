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
| Workspaces | `core.workspaces` | `personal` or `team`, owner, and the shared settings (market, location, time zone, logo, colour) |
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
| House | `core.properties` | Address identity, location (with the 2020 Census tract, `tract_geoid`), current physical facts |
| | `core.property_facts` | Every fact with source kind (`user` > `county` > `public_record` > `import` > `ai`), provider (`rentcast`, `realie`…) and date. Fields: the property columns plus stories, roof, foundation, exterior, architecture style, heating and cooling (`{has, type}`), subdivision, zoning, legal description, owner occupied |
| | `core.property_current_facts` (view) | The winning value of every field, with source, provider and date |
| | `ref.public_record_cache` | Public-record lookups, cached once for everyone (RentCast 12 months, others 180 days). The only place owner names and mailing addresses are kept |
| | `ref.public_record_calls` | Lookups per provider per UTC month, shared by every app |
| | `ref.property_sales`, `ref.property_taxes` | Sale history and tax years, global, keyed by parcel (APN and county), address hash as fallback |
| Ledger | `core.events` | `<app>.<noun>.<verb>` events, joined by id |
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
| `core.rpc_workspace_plan(workspace_id, app)` | member | The Plan row: tier, trial, billing status, renewal |
| `core.has_app(workspace_id, app)` | member, server | True when the workspace holds an open entitlement for the app. An internal app counts only with an admin grant. False for outsiders |
| `core.rpc_create_invite`, `rpc_accept_invite`, `rpc_set_member_role`, `rpc_remove_member` | owner, admin, invitee | Membership changes. A workspace always keeps an owner |
| `core.resolve_property(workspace_id, address…, apn?, county?)` | member | The only way to create a property |
| `core.set_property_fact(property_id, field, value, source, app?, source_ref?, observed_at?, provider?)` | member (`user` source), server (others) | Records a fact (skips a repeat of the newest value from the same source and provider) and refreshes the column, when the field is one |
| `core.property_history(property_id)` | viewer | The house's sales and tax years, newest first |
| `core.public_record_get`, `_save`, `_reserve`, `_release`, `_usage`, `_save_history` | server | The public-record cache, the central monthly lookup count, and sales and taxes (`ref` isn't served by the API) |
| `core.emit_event(workspace_id, app, kind, …)` | member, server | Appends to the ledger |
| `core.check_limit(workspace_id, user_id, app, meter)` | member (for themselves), server | Allowed, used, remaining, resets_at |
| `core.record_usage(…, idempotency_key)` | server | Records a paid action, enforces the limit atomically |
| `core.apply_app_store_subscription(…)` | server, after Apple's signature check | Records the subscription and sets the tier |
| `core.record_ai_call(…)`, `core.ai_budget(workspace_id, app)` | server (the AI gateway) | Cost ledger and the daily cap |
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

## The census tract

`core.properties.tract_geoid` is the 2020 Census tract GEOID (11 digits). The server stamps it
from the Census geocoder as a `public_record` fact with provider `census`; people can't set it. ZIP comes from the address. Neighborhoods are private and are not in core.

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

- `core.address_hash` is md5 of the normalized address. Confirm it matches reecosystem's
  `core.properties.address_hash` before the cutover copy, or change it here first.
- The shared Keychain group needs every forVEX app under one Apple team id. Scan's bundle
  prefix is `com.forvex` and the others are `app.forvex`; that is fine for a Keychain group,
  but check the team id is the same.
