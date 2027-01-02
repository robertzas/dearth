# AGENTS.md — working on Dearth

**Dearth** is a family command center for wall-mounted touchscreens: a shared
calendar, meals and recipes, chores and rewards, a toddler Toybox, photos and
weather. It runs fast on a cheap Android frame, looks good enough to leave on the
wall, and keeps the family's data on its own hardware: local-first, no
subscription, no vendor cloud. Two experiences drive every design call: **the
five-second glance** (anyone across the kitchen knows what's happening today) and
**the five-minute delight** (a 2.5-year-old can play in the Toybox and nothing she
taps can break the family's data).

This file is loaded into every session: rules and traps only. Everything else is
read on demand, by section (`grep -n '^## ' FILE`, then a line range).

## Session protocol

1. **Start:** load the `token-optimization:token-optimization` skill (owner,
   2026-12-23), then `python3 tool/start.py`: state, latest CI run and the next
   package in one call. If the last run failed or **In progress** names
   unfinished work, fix, resume or revert that first.
2. **Inbox:** `THOUGHTS.md` (the owner's, not in git) may hold new lines. Put each
   where it belongs (`ROADMAP.md`, SPEC, docs), then remove it from the file.
3. **Locate** with `codedict` (or `git grep -n`), then read line ranges. A Claude
   hook (`tool/guard_read.py`) refuses whole-file reads over 600 lines.
4. **Work** on one package or item, tests alongside. Check in a ladder:
   `dart analyze` the touched files → the new test file → push, and CI runs the rest.
5. **Finish:** delete the item from `ROADMAP.md`, update `PROGRESS.md` (≤ 40
   lines), run `python3 tool/start.py --check`, commit, push, green CI, report, stop.
   The next package gets a fresh session; under Orca, launch it.

## Docs

| Need | Read |
|---|---|
| State, how to resume | `PROGRESS.md` |
| What to do next, by id and package; owner decisions; decided against | `ROADMAP.md` (one section) |
| What only the owner can do or try | `docs/owner.md` |
| The product contract. Code and tests cite its ids (`FR-CAL-12`, `SPEC §12.9`) | `SPEC.md` (one section; 230 KB) |
| Every command, `tool/` and CI, tests and E2E helpers, migrations, releases, LFS, gotchas | `docs/development.md` |
| Speed: rules, what costs what, measurements, how to measure | `docs/performance.md`, before any speed or drawing work |
| The kitchen frame: hardware, ROM, kiosk, keyboard | `docs/frame.md`, before platform code or `tool/deploy_frame.sh` |
| Toybox games, voice clips, art | `skills/toybox-game/SKILL.md`, before touching any of it |
| Generic Dart and Flutter how-tos from upstream | `.agents/skills/`; where one differs from this file, this file wins |
| User guide: install, configure, back up, update | [Wiki](https://github.com/robertzas/dearth/wiki), its own repo (`dearth.wiki.git`): update it when setup or a setting changes |

## Layout

| Path | What lives there |
|---|---|
| `packages/dearth_core` | Pure Dart, **no Flutter imports**. Drift schema (`src/db/tables`), sync (HLC, ops, merge, protocol, `SyncStore`, `Mutator`) and domain logic (calendar, recipes, kids, weather models, solar, Toybox rules and voice lines) |
| `packages/dearth_integrations` | Pure Dart provider adapters (weather, Google, ICS, photos, recipes, music) behind small interfaces, tested on fixtures |
| `packages/dearth_ui` | Flutter design system: tokens, themes, display classes, `uiScale`, tiers, motion, components. No app state |
| `hub/dearth_hub` | Dart server: sync authority, pairing, blobs, jobs, integrations, admin API, web hosting |
| `apps/dearth_app` | The app for every platform: `lib/features/<feature>/`, `lib/core/`, and Solo mode's built-in Hub in `lib/core/solo` |
| `e2e/` | Playwright suite against the web build and a test Hub |
| `tool/`, `.github/` | Scripts and CI (`docs/development.md`) |

Modes (SPEC §7.2): **Hub** (Docker, paired devices, one WebSocket), **Solo** (the
real Hub inside the app on 127.0.0.1), **Toybox only** (no network), **Demo**
(`?demo=1`: seeded, fixed clock; how E2E and the perf gate run).

## Golden rules

Code comments cite these by number: never renumber.

1. **Never leave the tree red; CI is the test runner.** Don't run the suites or
   E2E locally, except a new or changed test file: run that one before pushing.
   When a step is ready, commit and push to `main`; `build.yml` (gate, E2E, every
   platform) is the check. A newer push cancels older runs, so batch related
   commits. A push of documentation alone (`**.md`, `docs/`, `skills/`) starts no
   build and publishes nothing (the docs check still runs `tool/start.py --check`
   and the LFS guard). If a run fails, read the failing job, fix and push until green before
   anything new.
2. **All synced writes go through `Mutator`** (devices) or the Hub's op pipeline.
   Never `INSERT`/`UPDATE` a synced table directly: it bypasses HLC stamping,
   replication and the outbox.
3. **Synced columns are nullable or defaulted.** Op field keys are SQL column
   names (`start_ms`, `profile_ids`). JSON columns hold encoded text; `Mutator`
   encodes `Map`/`List` values for you.
4. **Append-only tables** (`ledger_entries`, `feeling_entries`, `game_events`) use
   `Mutator.insertOnly` and are never updated. Balances are sums. Concurrent
   inserts of the same deterministic id converge first-writer-wins (lowest HLC).
5. **Natural-key rows use `stableId(kind, parts)`** (chore instances, routine runs,
   shopping states) so devices converge offline. Never derive an id from
   `String.hashCode`: the web and the VM differ.
6. **Instants are epoch ms (UTC); local dates are `LocalDate`/`YYYY-MM-DD`.** Every
   "today" goes through `HouseholdTime`. No ad-hoc `DateTime.now()` in features.
7. **Integrations run on the Hub** (in Solo mode, the one inside the app). Widgets
   never call providers or HTTP.
8. **Performance is a requirement** (below, SPEC §12). No `BackdropFilter`,
   `ShaderMask`, `Opacity` over large subtrees or animated blur in feature code.
   Independently animating regions get a `RepaintBoundary`. Decode images at
   display size.
9. **Kid surfaces have no destructive actions.** Anything irreversible needs
   grown-up mode (PIN).
10. **Test identifiers are a contract.** Widgets on user journeys use
    `tid('area.thing', child)`; renaming one means updating `e2e/`. A test reads
    text only from the `tid` node itself: put it on a leaf, or on
    `Semantics(label: …, excludeSemantics: true)` directly inside. The calendar's
    events, days and chips are painted (`PaintedTarget`): widget tests find them
    with `paintedSpot(id)`, not `byId`.
11. **Write in bulk.** Many ops go into one `Mutator.commit` (or
    `DataWriter.commit`); raw maintenance writes use `db.batch`. Never `await` one
    statement per row in a loop: on the web each is a round trip to a worker.
12. **Import Material from `package:material_ui/material_ui.dart`**, never
    `package:flutter/material.dart` (go_router only knows material_ui's
    `MaterialApp`).
13. **Binary files go through Git LFS**, except app icons, voice clips and the
    generated SQLite web runtime (`apps/dearth_app/web/sqlite3.wasm`, plain git;
    owner approval in `.gitattributes`). The LFS budget freeze ended on
    2027-01-01: `tool/check_lfs.sh` refuses new LFS objects only while the
    freeze is active (before that UTC date, or a renewed date), so spend the
    refilled budget sparingly and ask the owner before large additions.
14. **One package a session** (`START-1`…, in `ROADMAP.md`): read only its section,
    and add new items to the package whose files they touch.

## The weak display (T1)

The reference is a 32-bit Android 10 frame: 2 GB of RAM, a PowerVR GE8300, 1080p
at 56 Hz. It left the desk on 2026-12-13, so check changes in the web app and CI.

- Native dependencies must ship **armeabi-v7a**. **No Google Play Services** (no
  `google_sign_in`, no FCM; OAuth happens on the Hub) and **no text-to-speech**
  (voice clips are bundled).
- The clock can be wrong at boot: nothing syncs until `ClockCheck` says it's
  plausible. Keep the bottom-right corner clear (`kKioskCornerClearance`).

## Performance

17.9 ms a frame, under 1 % janky, none over 50 ms. The rules and why:
`docs/performance.md`. When anything moves, everything on screen is drawn again, so:

- Still scenery through `DStillPaint`; content emoji through `DEmoji`, never as
  text; Hub pictures through `hubPicturesProvider`, never `Image.network`.
- Ambient motion through `AmbientTicker` (30 fps on T1), never a plain `Ticker`
  that skips updates. No animation controller per list item.
- No large corner-to-corner gradients, and no blurred text shadows on T1.
- Compare values in providers: a new Set, List or Map rebuilds its watchers.
- Measure, don't guess, with an untouched scenario as control.

## Data and releases

- Schema migrations stay additive (SPEC §8.4.5): bump `schemaVersion`, add an
  `if (from < N)` step, extend `schema_test.dart`, run `tool/codegen.sh`.
- Anything that starts a demo or session in-process on a device uses
  `SessionStore(secure: false)`, or it wipes the installed app's Hub token.
- Every green push that isn't documentation alone publishes a release that wall
  displays install by themselves. The owner updates the household's Hub: if a task
  needs a newer one, stop and say so. Ask before running `tool/perf_gate.sh`.
- A Toybox game id is forever (it is in every `game_events` row). The voice is
  designed from words, **never cloned from a real person**, even if asked. Remake
  only the lines you change; `voice.py --all` is the owner's call.

## Style

- Strict analysis. No `dynamic`, no `print` (use `package:logging` or the app logger).
- Don't run `dart format` on existing files: the code isn't formatted with it
  (lines run to ~160–200 columns), and the reflow buries the real change.
- Small composable widgets with `const` constructors. Source files stay under
  ~400 lines, one concept each, with names that a search finds once.
- Riverpod: narrow providers, `select` in widgets, no business logic in `build`.
  Providers nobody listens to are paused, so in an event handler
  `ref.read(p).value` can be null and `ref.read(p.future)` can wait forever: query
  the database directly (`shoppingListOnce(db)`).
- `DTheme` exposes the type scale as `text`, not `type`.
- Comments explain *why*, and cite the spec section a rule comes from.

## Testing

Provider adapters run on recorded fixtures, never the network. Name tests after
requirements: `FR-CAL-12: quick add …`. The commands that reproduce a failed CI job,
the E2E helpers and the known flaky journey are in `docs/development.md` → Testing;
overlay, gesture and semantics traps are in its Gotchas.
