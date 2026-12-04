# forvex-kit

Shared code for the public forVEX apps on the **forvex-apps** Supabase project.

| Path | What |
|---|---|
| `Package.swift`, `ios/ForvexCore` | **ForvexCore**, the iOS design system. Copied from reecosystem-core at 0.2.1. Apps pin a version tag ([docs/DESIGN_SYSTEM.md](docs/DESIGN_SYSTEM.md)) |
| `supabase/migrations` | **The forvex-apps core schema.** The only place core changes ([docs/CORE_SCHEMA.md](docs/CORE_SCHEMA.md)) |
| `supabase/tests`, `scripts/test-migrations.sh` | Applies the migrations to a throwaway Postgres and runs the behaviour checks |
| `contracts/CONNECTOR.md` | Connector contract v1: the one-way link into reecosystem |
| `contracts/SHARED_FOUNDATION.md` | What Run, Deal and Build share: owners, stable ids, links by id and revision, the one record in three layers, events, safe merges |
| `schemas/forvex.schema.json` | The forvex.json registry card schema |
| `docs/ADOPTING.md` | What an app does to move onto forvex-apps |
| `docs/LOCATION.md` | The workspace's home market: asked once at setup by every app, shared |
| `web/app-site` | The app marketing sites' shared header, family strip and footer: a reference each site ports |

## Applying the core migrations

Paul applies them, in file order, to the forvex-apps project (ref `svzcdqhxeywqrrypgtcv`):

```sh
supabase link --project-ref svzcdqhxeywqrrypgtcv
supabase db push
```

Or paste each file, in order, into the SQL editor. Then expose the `core` schema to the API
(Project Settings, Data API, Exposed schemas: add `core`). `ref` stays unexposed.

## Testing

```sh
bash scripts/test-migrations.sh           # starts a temporary local Postgres
DATABASE_URL=postgres://… bash scripts/test-migrations.sh
```

CI runs the same on every pull request that touches `supabase/`.

## Versions

Plain semver tags (`0.2.1`, `0.3.0`, ...) are ForvexCore versions, so Swift Package Manager can
pin them. No other tags.
