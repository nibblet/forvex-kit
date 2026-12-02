# The shared foundation: Run, Deal and Build

What forVEX Run, forVEX Deal and forVEX Build agree on, so they work on one house, point at each
other by id and keep no copies. Core holds the parts every app needs (migration
`20261202000100_core_shared_foundation.sql`); each app holds its own records.

## 1. Who owns what

| Thing | Owner | Everyone else |
|---|---|---|
| The house: address, location, tract, ZIP, physical facts | `core.properties` (+ `core.property_facts`) | Key on `property_id`. Create only through `core.resolve_property` |
| The pipeline: stage, follow-up, sellers and their contacts, activities | Run (`pipeline` schema, private) | Never store a stage, a follow-up date or a seller contact |
| The analysis: ARV, offer, screens and underwriting, buy boxes, investor profile, fees | Deal | Point at an analysis by id and revision |
| Rehab rates, estimates and the job | Build | Point at an estimate by id and revision |
| Files | `core.files` | Attach by id |
| What happened | `core.events` | Read by id; never join on address text |

No pipeline fields in Deal or Build. No feature in any app emails, texts or calls a seller:
agents suggest, people make every contact.

**An app's own typed inputs.** An app may keep a number a person types for that app's own
screen, as long as no other app reads it and it is never presented as the analysis. Build's
`build.projects.arv` and `offer_price` are such inputs today: hidden for Build's launch (Paul,
2026-12-01), never read by Run or Deal. Build drops them once it can show Deal's analysis for the
house instead.

## 2. Stable ids

| Id | Where | Rule |
|---|---|---|
| Property | `core.properties.id` | Never reused. After a merge the old id still leads to the kept house through `core.current_property_id(id)` |
| Run record | `pipeline.records.id` | One id from the first call to the sale. "Lead", "deal" and "in action" are layers of the same record, never new rows, so the Run deal id is the record id |
| Seller | `pipeline.contacts.id` | Private to Run. Contact details are encrypted, phone and email hashed for matching. Never sent to Deal or Build |
| Deal analysis | Deal's analysis id + `revision` | A revision is never edited after it is saved; a change is a new revision, so a link to revision 3 always shows what revision 3 said. Each analysis says whether it is a `screen` or an `underwrite` |
| Build estimate | `build` estimate id + `revision` | Build saves and reprices an estimate in place, so here `revision` is Build's save counter at link time: it tells a reader the estimate **changed since it was linked**, it does not fetch the old numbers. The estimate as first marked final is kept in `build.estimate_snapshots` and is the version Run reports against. If Build later keeps every version, the link rule becomes the same as Deal's |

## 3. Pointing at another app's object

An app that refers to another app's object stores four things, on its own record:

```
{ app: 'deal', type: 'analysis', id: <uuid>, revision: <int> }
```

The link is read through row-level security in the same workspace. Nothing is copied. For a
Deal analysis the revision pins the numbers; for a Build estimate it only marks "changed since"
(section 2). The one
exception is the reecosystem bridge: until Deal is on forvex-apps, Run keeps a small summary
(analysis id, ARV, offer, rehab, verdict) beside the link. It is dropped when Deal arrives.

Deal's revision `summary` holds only `arv`, `offer`, `rehab` and `verdict`, and is what Run shows
without reading `results`. `rehab` is either an amount (`35000`) or
`{ "level": "light" | "medium" | "heavy", "amount": 35000 }`. Write the second form whenever a
level was picked, so Run can show the level beside the amount.

## 4. One record in three layers (Run)

Every entry is a **lead**. A lead whose address resolves to a real `core.properties` row is a
**deal**; a seller isn't needed. A deal under contract or owned is **in action**. The layer
follows from the record, it is not stored separately. Screens and underwriting never move a
record between layers.

Stages: Lead, Attempting, Contacted, Appointment, Underwritten, Offer, Contract, Closed; then
by strategy Rehab, Listed, Pending, Sold (flip), Assigned (wholesale) or Rented (rental). End
stages: Lost, Dead, Do not call, and **Historical** for the old UGVille leads imported from
reecosystem (off the board, out of follow-ups and KPIs, revivable).

## 5. Events

`core.emit_event(workspace_id, app, kind, subject_type, subject_id, property_id, payload,
subject_revision, actor_agent)`:

- Kind is `<app>.<noun>.<verb>`: `build.estimate.saved`, `deal.analysis.saved`,
  `run.record.staged`.
- Call it in SQL, in the same transaction as the write it records, so a rolled-back write leaves
  no event.
- Payload is small (under 8 KB): ids, a revision, a few numbers. Never a document, never a
  seller's name, phone or email.
- The actor is the signed-in person (`actor_user_id`). When an agent acts for them, its named
  connection goes in `actor_agent` (`vex.coo`); the token's agent wins over the argument.
- **The token's agent** is `core.current_agent()`: the `forvex_agent` claim if the token has one;
  else, for a Supabase OAuth token (an MCP connector), the name the person gave that OAuth client
  in `core.agent_connections` (their own rows only, named from a signed-in session, never by an
  agent), else `mcp.client`. A session from signing in has no agent.
- `subject_revision` is the revision the event is about, so Run's ledger can show "estimate v3
  saved" without reading Build's tables.
- **An event error rolls back the write.** Because the event is in the same transaction, a
  payload over 8 KB, a bad agent name or a property from another workspace stops the save
  itself. Keep payloads to ids and a few numbers and that never happens.
- **Call as the person.** Apps call their write functions (and so `core.emit_event`) with the
  person's own token, so `actor_user_id` is them. A call with the service role records no
  person: use it only for jobs that really have none (nightly checks, intake webhooks), and say
  so in the payload (`"via": "job"`).
- **Origin.** Each event records how it was written (`core.events.origin`, since
  20261209000100): `trigger` (an app's own trigger, on a write the person was allowed to make),
  `service` (the service role) or `request` (a direct call). Any member can call
  `core.emit_event` under any app's name, so a `request` event is a claim, not a fact. **An app
  that changes its own data because of another app's event reads only `trigger` and `service`
  events.** Deal's stage sync on `run.record.staged` is the first such reader.
- A merge of two houses repoints `property_id` on past events too: the ledger follows the house,
  not the address it was first saved under.

Event kinds in use or agreed:

| App | Kinds |
|---|---|
| Build | `build.estimate.saved` (every save and reprice, so expect many), `build.estimate.finalized`, `build.estimate.status_changed`, `build.project.status_changed` |
| Run | `run.record.created`, `.staged`, `.resolved`, `.merged`, `.unmerged`; `run.activity.logged`; `run.link.added` |
| Deal | `deal.deal.created`, `.staged`, `.exit_set`; `deal.analysis.saved`, `.discarded`; `deal.buy_box.saved` |

### Stage sync between Run and Deal

In a workspace with Run, a deal's stage syncs both ways through these events, on Run's stage keys.
Neither app reads the other's pipeline tables; they match on the house (`property_id`).

- **Run takes `deal.deal.staged`** (`{from, to}`) and moves the open record on the house, unless
  Run itself moved that record at or after the Deal event (**Run wins a tie**). With no open
  record, an open Deal stage starts one (source `deal`). `deal.deal.created` starts one the same
  way but never moves an existing record. `deal.analysis.saved` links that revision to the record.
- **Deal takes `run.record.staged`** (`{from, to, reason}`) and moves its deal on the house.
- **No echo.** A move one app makes because of the other's event says so in its own event:
  Run's carries `"via": "deal", "deal_event_id": <id>`; Deal's should carry `"via": "run",
  "run_event_id": <id>`. Each app skips events marked as coming from itself. Run also skips a
  Deal move to the stage it already has.

## 6. Merging houses, and how to declare a foreign key

Two property rows become one only through `core.merge_properties(keep, drop, reason)`
(workspace admins and the server). It repoints every foreign key to `core.properties` in every
schema, so app tables need no merge code. For that to be safe:

- Declare an app's foreign key to `core.properties` as `ON DELETE RESTRICT` (or `NO ACTION`),
  never `CASCADE`. A house then can't vanish with an estimate or a deal still on it. Deleting a
  workspace still cascades through both (tested).
- A table that allows one row per house (a `UNIQUE (property_id)`) stops a merge when both houses
  have a row. The app resolves its own conflict first; the merge names the table.
- Give every table that points at a house a primary key. A merge logs each moved row by its key,
  so `core.unmerge_properties(merge_id, reason)` can put a wrong merge back: the dropped house
  returns with its own id and every row that moved goes back to it. A row that moved through a
  table with no primary key can't be undone that way.
- The re-hash in migration 20261202000100 merges houses that the new rule makes one.
  `supabase/preview/rehash_preview.sql` lists those pairs read-only before it is applied.

**For Build:** change `build.projects.property_id` to `ON DELETE RESTRICT`.

## 7. Address rule and import

`core.address_hash` is sha256 of the normalized address, the same rule as reecosystem's
`core.canonical_address_hash` (periods and `#` are dropped first here). It replaced md5 in
migration 20261202000100.

- **Every copy from reecosystem creates houses through `core.resolve_property`**, never by
  copying `address_hash` or inserting into `core.properties`. That includes Build's catch-up copy
  at the web cutover. A copied hash from a different rule makes a second house for the same
  address. Old reecosystem ids go on Run's `pipeline.legacy_refs`, so the import can be traced
  and re-run.
- **Public-record cache keys are `core.address_hash`.** Any code that builds a `lookup_key` for
  `ref.public_record_cache` (RentCast, Realie) takes the property's `address_hash` from the
  database, never its own hash of the address. Otherwise a lookup already paid for misses the
  cache and counts against the RentCast monthly allowance again. forvex-apps-api already does
  this (`lib/build/public-records-server.ts`).
