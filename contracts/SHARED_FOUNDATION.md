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

## 2. Stable ids

| Id | Where | Rule |
|---|---|---|
| Property | `core.properties.id` | Never reused. After a merge the old id still leads to the kept house through `core.current_property_id(id)` |
| Run record | `pipeline.records.id` | One id from the first call to the sale. "Lead", "deal" and "in action" are layers of the same record, never new rows, so the Run deal id is the record id |
| Seller | `pipeline.contacts.id` | Private to Run. Contact details are encrypted, phone and email hashed for matching. Never sent to Deal or Build |
| Deal analysis | Deal's analysis id + `revision` | A revision is never edited after it is saved; a change is a new revision. Each analysis says whether it is a `screen` or an `underwrite` |
| Build estimate | `build` estimate id + `revision` | The same: saved revisions don't change |

## 3. Pointing at another app's object

An app that refers to another app's object stores four things, on its own record:

```
{ app: 'deal', type: 'analysis', id: <uuid>, revision: <int> }
```

The link is read through row-level security in the same workspace. Nothing is copied. The one
exception is the reecosystem bridge: until Deal is on forvex-apps, Run keeps a small summary
(analysis id, ARV, offer, rehab, verdict) beside the link. It is dropped when Deal arrives.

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
  connection goes in `actor_agent` (`vex.coo`); the token's `forvex_agent` claim wins over the
  argument.
- `subject_revision` is the revision the event is about, so Run's ledger can show "estimate v3
  saved" without reading Build's tables.

## 6. Merging houses, and how to declare a foreign key

Two property rows become one only through `core.merge_properties(keep, drop, reason)`
(workspace admins and the server). It repoints every foreign key to `core.properties` in every
schema, so app tables need no merge code. For that to be safe:

- Declare an app's foreign key to `core.properties` as `ON DELETE RESTRICT` (or `NO ACTION`),
  never `CASCADE`. A house then can't vanish with an estimate or a deal still on it. Deleting a
  workspace still cascades through both (tested).
- A table that allows one row per house (a `UNIQUE (property_id)`) stops a merge when both houses
  have a row. The app resolves its own conflict first; the merge names the table.

**For Build:** change `build.projects.property_id` to `ON DELETE RESTRICT`.

## 7. Address rule and import

`core.address_hash` is sha256 of the normalized address, the same rule as reecosystem's
`core.canonical_address_hash` (periods and `#` are dropped first here). Paul's houses come over
through `core.resolve_property`, and the old reecosystem ids are kept on Run's
`pipeline.legacy_refs`, so the import can be traced and re-run.
