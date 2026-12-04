# The home market

Every forVEX app asks where the person works, once per workspace, with the same step, and every
app reads the answer back. Adopted 2026-12-04 (Paul): "one component shared among apps, and all
ask on setup".

Before this, Build asked for a ZIP (to price its starter book), Train asked for a city (for its
practice sellers), and Deal and Scan asked nothing. Now the answer lives once, on the workspace.

## What is stored

On `core.workspaces` (migration `20261216000100_core_workspace_location.sql`):

| Column | What |
|---|---|
| `zip` | Five digits. The key: the server places the market from it |
| `market_id` | The market the ZIP sits in: a CBSA code for a metro, `nonmetro-XX` per state. Null when the ZIP isn't in the table |
| `market` | The market's label, e.g. "Charlotte-Concord-Gastonia, NC-SC" |
| `city`, `state` | What the person picked (state as two letters; filled from the market when only a ZIP was typed) |
| `time_zone` | IANA name from the phone's lookup |
| `latitude`, `longitude` | The picked place's centre, for apps that search nearby |
| `location_set_at`, `location_set_by` | When and by whom. `location_set_at` null means no app has asked yet |

The market table is forvex-apps-api's cost-factor table (`lib/build/pricing/data/cost-factors.json`:
Census ZCTA to CBSA, with BLS wages and BEA price levels), the one Build already prices from.

## Who can set it

Owners and admins. `core.set_workspace_location` is for the server only (service role); the
person goes through forvex-apps-api, which checks the role, places the ZIP in a market and calls
it, so the market always matches the ZIP. Every member reads it (the `workspaces_read` policy).

## The API

`forvex-apps-api`, as the person, `Authorization: Bearer <access token>`:

- `GET /api/workspace/location?workspace_id=…` → `{ location, can_edit }`. `location` is null
  until someone sets it.
- `PUT /api/workspace/location { workspace_id, zip, city?, state?, time_zone?, latitude?, longitude? }`
  → the same shape. 400 for a bad ZIP, 403 for a member who isn't an owner or admin.

`location` is `{ zip, city, state, market_id, market_label, time_zone, latitude, longitude, set_at }`.

## The iPhone step (ForvexCore 0.4.0)

- `CoreAreaSetupView(onSave:onSkip:)`: "Where do you work?", a search field with Apple's address
  suggestions (MapKit, on the phone: no key, nothing sent until Save), the picked place, a ZIP
  field when a city has several ZIPs, and Save. A typed five-digit ZIP saves on its own.
- `CoreHomeMarketClient(baseURL:accessToken:)`: `get(workspaceId:)` and `set(workspaceId:area:)`.
  `Reply.needsSetup` is true when nothing is set and this person may set it.
- `CoreArea` (what the phone picked) and `CoreHomeMarket` (what the server stored).

### When to show it

1. After sign-in and `core.start_workspace('<app>')`, call `get`.
2. `needsSetup` → show `CoreAreaSetupView` as the app's first setup step, before anything that
   needs the market (Build's price book, Train's first session). Already set → skip it: the person
   set it in another app.
3. A member who can't edit and finds nothing set is not asked; the app uses its defaults.
4. "Not now" is allowed. Ask again on the next launch, not on every screen.

### Settings

A **Home market** row in the Workspace group (group 2 of the Settings standard), or at the top of
the app's choices (group 4) when the app has no Workspace group: title "Home market", subtitle
`location.title` over `location.marketLine`, opening the same `CoreAreaSetupView` with
`initial: location.area`. Owners and admins edit; members see the value. Footer:
`CoreAreaSetupView.footer`.

## What each app does with it

| App | Uses |
|---|---|
| Build | The ZIP for the starter price book (`/api/build/workspace/setup`) and the pricing area |
| Deal | Shown on new deals' defaults; regional default assumptions are a separate decision |
| Train | The market for practice sellers ("Charlotte, NC") in place of its own city question |
| Scan | Nothing yet. Asks at setup so the workspace is ready for the other apps |

Handoff briefs for each app: forvex-ops project `handoffs/location-*.md`.
