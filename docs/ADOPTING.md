# Putting an app on forvex-apps

What Scan, Train, Build and Deal each do when they move onto forvex-apps. The old PWAs stay on
reecosystem and don't change.

## 1. Sign-in

- **Sign in with Apple** and an **email code** (Supabase OTP), both through the Supabase Swift
  SDK. No passwords, no cookie bridges, no hand-rolled REST refresh.
- **One sign-in per iPhone.** Every forVEX app stores the Supabase session in the shared
  Keychain access group `$(AppIdentifierPrefix)app.forvex.shared`, so signing in to one app
  signs in the others. ForvexCore will carry the small `ForvexSession` storage adapter; until
  then each app sets the SDK's `localStorage` to a Keychain store with that group.
- After every sign-in, and on launch with a session, call `core.start_workspace('<app>')` and
  keep what it returns (person, workspace, workspaces, plan). Pass the workspace id when the
  person switches workspace.
- Sign out clears the shared Keychain entry, so it signs out every forVEX app on the phone. Say
  so on the button's confirmation.
- **Always a code, never a link.** Call `signInWithOTP(email:)` with no `redirectTo` and ask for the
  6-digit code. The project's **Confirm signup** and **Magic Link** email templates both carry
  `{{ .Token }}` and no `{{ .ConfirmationURL }}`: a link lands on the project Site URL, which is
  `run.forvex.app` because Run's OAuth server needs it, so a new person tapping it ends up in Run.
- **Show the real error.** Only a `URLError` means "check your connection". Map the auth error
  codes: `over_email_send_rate_limit` (too many codes this hour, try later or use Apple),
  the 60-second resend window (wait a minute; count down on the resend button), `otp_expired`
  (code expired or used, send a new one). For anything else show "Couldn't sign in" with the
  error code in muted text.

### The home market, right after sign-in

- Right after `core.start_workspace`, call `GET /api/workspace/location`. When `needsSetup`
  (nothing set, and this person is an owner or admin), show ForvexCore's `CoreAreaSetupView` as
  the first setup step and save with `CoreHomeMarketClient.set`. When it is already set, skip it:
  another forVEX app asked.
- Don't ask for a ZIP, city or market of your own. Read the workspace's (`location.zip`,
  `market_id`, `market_label`, `city`, `state`, `time_zone`).
- Add the Home market row to Settings. Details: [LOCATION.md](./LOCATION.md).

## 2. Your schema

- One schema per app, named for the app key (`train`, `build`, `deal`). Scan needs none until it syncs.
- Every row that belongs to a workspace has `workspace_id uuid NOT NULL REFERENCES
  core.workspaces(id) ON DELETE CASCADE`. Every person column references `auth.users(id)` with
  CASCADE or SET NULL.
- Houses are `property_id uuid REFERENCES core.properties(id)`, created only by
  `core.resolve_property`. Never store your own address copy as identity.
- Policies use `core.has_role(workspace_id, 'viewer' | 'member' | 'admin' | 'owner')`.
- Settings: `<app>.workspace_settings` (one row per workspace, owner and admin edit) and
  `<app>.user_settings` (one row per person), typed columns. Layout per
  [SETTINGS_STANDARD.md](./SETTINGS_STANDARD.md).
- Your first migration ships `<app>.account_plan` and `<app>.account_purge` and sets them on
  your `core.apps` row ([ACCOUNT_DELETION.md](./ACCOUNT_DELETION.md)).
- App migrations live in the app's repo and never touch `core`. If you need something in core,
  change forvex-kit first.

## 3. Money and AI go through forvex-apps-api

- **Purchases:** StoreKit 2 with `appAccountToken = workspace id`. Send every transaction to
  `POST /api/billing/transactions`; Apple's notifications go to `/api/appstore/notifications`
  (one URL for every app). Add your products to `core.app_products`.
- **Free limits:** call `POST /api/usage/check` to show "2 of 10 free sessions left", and let
  the server record the action when it does the paid work. Limits are rows in `core.plan_limits`.
- **AI:** every model call goes through the gateway in forvex-apps-api, which checks the limit
  and the daily dollar cap, calls the model, and writes `core.ai_calls`. No provider key ships in an app.
- Apps stay free to download, with purchases inside them.

## 4. The connector (optional)

Only if the app pushes into reecosystem: follow [contracts/CONNECTOR.md](../contracts/CONNECTOR.md),
behind `features.readvise_link` or the private build.

## 5. Internal apps (Run)

- The app row is internal, not self-serve, with no products. Paul grants it with
  `core.admin_grant_entitlement(workspace, '<app>', 'internal', 'internal', reason)`.
- Every policy on a private table checks `core.has_role(workspace_id, …)` AND
  `core.has_app(workspace_id, '<app>')`. Storage policies check the same two on `{workspace}/<app>/…`.
- The public apps never name a private schema. The private repo's CI proves a public-only user
  sees zero rows in every private table, as `supabase/tests/20_internal_apps.sql` does here.

## 6. forvex.json

Set `"supabase": "forvex-apps"` on the app's registry card.

## 6. An app with no accounts (Proof & Ash)

Proof & Ash keeps every owner's data on the phone and in their own iCloud, and promises "no
account". It uses forvex-apps only for its shared catalog. Its `core.apps` row is
`self_serve = false` with the no-op deletion plan, and it never calls `core.start_workspace` or
uses the shared Keychain sign-in. Its `proofash` schema holds reference data with no
`workspace_id`: anyone can read it, and the people in `proofash.maintainers` can write it.
Maintainers sign in with Apple, and the session stays local to the app. If the app later
syncs owners' data, it follows sections 1 to 3 like any other app.
