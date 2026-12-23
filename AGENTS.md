# AGENTS.md — working on Dearth

**Dearth** is a family command center for wall-mounted touchscreens: a
shared calendar, meals and recipes, chores and rewards, a toddler
Toybox, photos, and weather. It runs fast on a cheap Android frame,
looks good enough to leave on the wall, and keeps the family's data on
its own hardware — local-first, no subscription, no vendor cloud. Two
experiences drive every design call: **the five-second glance** (anyone
across the kitchen knows what's happening today) and **the five-minute
delight** (a 2.5-year-old can play in the Toybox and nothing she taps
can break the family's data). The full product contract is `SPEC.md`.

This file is the working manual: read it before any task. It is loaded into
every session, so it holds rules and traps only. The other documents carry the
detail; open one when the task needs it:

| Doc | What it's for |
|---|---|
| `ROADMAP.md` | Everything worth doing next, by id (`BUG-1`, `PERF-3`), with evidence, fix and size; decisions for the owner; what was decided against. Delete an item in the commit that finishes it. |
| `PROGRESS.md` | Where the build is: what's in progress, what's built, what waits on the owner, how to resume after an interruption. Update it when a step starts and finishes. |
| `SPEC.md` | The product contract. Requirement IDs (`FR-CAL-12`) are referenced from code comments and test names; sections (`SPEC §12.9`) from code, tests and tools. Changing specified behavior means updating SPEC in the same commit. |
| `docs/performance.md` | What a weak display's GPU and CPU charge for, the tools against it, every measurement so far, how to measure. Read it before any speed work. |
| `docs/frame.md` | The kitchen frame: hardware, stock ROM, kiosk, keyboard, traps. Read it before touching platform code or `deploy_frame.sh`. |
| `skills/` | Task playbooks. `skills/toybox-game/SKILL.md` (design for pre-readers, rules, voice clips, art, speed on the frame, tests, docs, deploy) — read it before touching `lib/features/toybox/` or `dearth_core`'s `src/toybox/`. |
| `.agents/skills/` | Generic Dart and Flutter skills from upstream, not written for this repo. Where one differs from this file, this file wins: Material comes from `material_ui` (rule 12), `dart format` doesn't run over existing files (Style), and CI runs the suites (rule 1). |
| `README.md` | The landing page: what Dearth does, screenshots, the Toybox's game list, quick start, links into the wiki. |
| [Wiki](https://github.com/robertzas/dearth/wiki) | The user guide: install the Hub, configuration, backups, updating, Google Calendar/Tasks/Photos, Home Assistant, the wall display, building from source and Android signing. It is a separate git repo (`https://github.com/robertzas/dearth.wiki.git`): when a change alters setup or a setting, update the page there too. |

## Layout

| Path | What lives there |
|---|---|
| `packages/dearth_core` | Pure Dart. Drift schema (`lib/src/db/tables.dart`), sync (HLC, ops, merge, protocol, `SyncStore`, `Mutator`), and domain logic (calendar, recipes, kids, weather models, solar). **No Flutter imports.** |
| `packages/dearth_integrations` | Pure Dart provider adapters (weather, Google, ICS, photos, recipes, music) behind small interfaces, with fixture-based tests. |
| `packages/dearth_ui` | Flutter design system: tokens, themes, display classes, `uiScale`, tiers, motion, components. No app state. |
| `hub/dearth_hub` | Dart server: sync authority, pairing, blobs, jobs, integrations, admin API, web hosting. |
| `apps/dearth_app` | The Flutter app for every platform. Feature-first folders under `lib/features/<feature>/`. Solo mode's built-in Hub lives in `lib/core/solo/`. |
| `e2e/` | Playwright end-to-end suite against the web build and a test Hub. |
| `tool/` | `check.sh`, `codegen.sh`, `build_all.sh`, `e2e.sh`, `dev_hub.sh`, `build_web.sh`, `web_assets.sh`, `deploy_frame.sh`, `perf_gate.sh`, `calendar_probe.sh` (see Commands). `icons/` (SVG source of every app icon, `make_icons.sh`). `fonts/make_emoji_font.sh` (builds `DearthEmoji.ttf`: the emoji Android 10's font lacks, from a pinned Noto Color Emoji) and `web_fallback.sha256` (the emoji and symbol fonts the web build downloads from Google Fonts, pinned; a Flutter upgrade can change their paths, and the build then fails and says what to do). `perf/` (perf-gate baselines). `sounds/` (the Toybox voice). `find_adb.sh` (how both ADB scripts find adb). `web_assets.sh` pins `sqlite3.wasm` by SHA-256: a new sqlite3 version needs its hash added there. |
| `skills/` | Task playbooks for agents, checked in with the code: `toybox-game/` (adding a Toybox game). |
| `.github/` | `workflows/build.yml`: every push to `main`, except one of documentation alone (its `paths-ignore`), runs the gate and the E2E suite, builds every platform plus the Hub image, and publishes a GitHub release `v<major>.<minor>.<run>` (major and minor from the app's pubspec, the patch is the run number). `actions/setup`: shared Flutter, pub and LFS setup. `actions/hub-build`: one Hub bundle from the Hub-only workspace (`hub/pubspec.workspace.yaml`, also used by the Dockerfile). |
| `docs/` | `performance.md` and `frame.md` (above), and the README's screenshots (`images/`). |
| `compose.yml`, `Dockerfile` | Hub deployment (SPEC §14.6) and its Watchtower updater. |

## Golden rules

1. **Never leave the tree red; CI is the test runner.** Don't run the
   suites or E2E locally; a new or changed test file is the one exception:
   run that file before pushing it. When a step is ready, commit and push to `main`;
   the `build.yml` run (gate, E2E, every platform) is the check; a newer
   push cancels every older run on its branch, so batch related commits. A
   push of documentation alone (`**.md`, `docs/`, `skills/`) starts no run:
   don't wait for one. If a run fails, read the failing job, fix, push again,
   and repeat until green before starting anything new. If a session is interrupted, the next
   one checks the latest run and fixes or reverts first (see
   `PROGRESS.md`).
2. **All synced writes go through `Mutator`** (devices) or the Hub's op
   pipeline. Never `INSERT`/`UPDATE` a synced table directly: it bypasses
   HLC stamping, replication and the outbox.
3. **Synced columns are nullable or defaulted.** Op field keys are SQL
   column names (`start_ms`, `profile_ids`). JSON columns hold encoded text;
   `Mutator` encodes `Map`/`List` values for you.
4. **Append-only tables** (`ledger_entries`, `feeling_entries`,
   `game_events`) use `Mutator.insertOnly` and are never updated. Balances
   are sums. Concurrent inserts of the same deterministic id converge
   first-writer-wins (lowest HLC).
5. **Natural-key rows use `stableId(kind, parts)`** (chore instances, routine
   runs, shopping states) so devices converge offline.
6. **Instants are epoch ms (UTC); local dates are `LocalDate`/`YYYY-MM-DD`.**
   Every "today" decision goes through `HouseholdTime`. No ad-hoc
   `DateTime.now()` in feature code.
7. **Integrations run on the Hub** (in Solo mode, the Hub built into the
   app: `core/solo/`). Widgets never call providers or HTTP.
8. **Performance is a requirement** (SPEC §12). Don't use `BackdropFilter`,
   `ShaderMask`, `Opacity` over large subtrees, or animated blur in feature
   code. Give independently animating regions a `RepaintBoundary`. Decode
   images at display size. Ambient animations are capped at 30 fps on T1 —
   via `AmbientTicker`, never a plain `Ticker` that skips updates (see
   Performance).
9. **Kid surfaces have no destructive actions.** Anything irreversible needs
   grown-up mode (PIN).
10. **Test identifiers are a contract.** Widgets on user journeys use
    `tid('area.thing', child)` (a `Semantics(identifier:)`). Playwright
    selects them via `flt-semantics-identifier`. Renaming one means updating
    `e2e/`. When a test needs to read text, put the `tid` on a node that
    carries the text itself: a leaf, or `Semantics(label: …,
    excludeSemantics: true)` directly inside the `tid`. A container's
    children are separate DOM nodes, so the container exposes no text.
    The calendar's events, days and chips are painted: their ids are
    `PaintedTarget`s, the same in the DOM, but a widget test finds them with
    `paintedSpot(id)`, not `byId`.
11. **Write in bulk.** Many ops go into one `Mutator.commit` (or
    `DataWriter.commit`), which applies them with `SyncStore.applyOpsBulk`
    inside a single transaction. Raw maintenance writes use `db.batch`.
    Never `await` one statement per row in a loop: on the web, every
    statement is a round trip to the drift worker (hundreds of ms while
    frames are busy). Seeding the onboarding demo one statement at a time
    once made it look hung.
12. **Import Material from `package:material_ui/material_ui.dart`**, never
    `package:flutter/material.dart`. Flutter 3.47 moved Material into its
    own package, and go_router only recognizes material_ui's `MaterialApp`.
13. **Binary files go through Git LFS.** `.gitattributes` lists the
    extensions (images, fonts, wasm, archives, media). Check
    `git lfs ls-files` before committing a new kind of binary. Generated text
    (`database.g.dart`, `web/drift_worker.js`) stays in plain git, and so do,
    by the blocks at the end of `.gitattributes`, the generated app icons
    (small, changed about once a year) and the Toybox's voice clips (owner,
    2026-12-22: ~30 MB, so never remake them all casually). The LFS budget ran
    out in December 2026 and refills on 2027-01-01: until then a push that
    adds LFS objects fails, so hold binary changes or ask the owner.
14. **Follow the token-optimization skill in every session** (owner, 2026-12-23): load
    `token-optimization:token-optimization` before anything else. `ROADMAP.md` groups
    work that shares files into packages (`TOY-1`…): do one package a session, read
    only its section, and add new items to the package whose files they touch.

## Product modes (SPEC §7.2)

| Mode | What it is |
|---|---|
| **Hub** | Docker Hub on the LAN/HTTPS domain; devices pair with a QR + code, get a bearer token, sync over one WebSocket. |
| **Solo** | The real Hub runs inside the app on 127.0.0.1 (`core/solo/`): every feature works on one device with no server. Households move Solo ↔ Hub with data and blobs (imported rows are stamped with the target's clock so the family's settings win). |
| **Toybox only** | A network-free first-run mode: one child + grown-up PIN, only the Toybox and trimmed Settings. |
| **Demo** | `?demo=1`: a seeded household at a fixed clock, in every build — how E2E and the perf gate run. |

## Commands

| Purpose | Command |
|---|---|
| Everything green? | the latest `build.yml` run on `main` (`tool/check.sh` reproduces the gate locally, `--serial` one at a time) |
| Regenerate drift code | `tool/codegen.sh` (after editing `tables.dart`) |
| Run the Hub locally | `tool/dev_hub.sh` |
| Run the app (web / linux) | `cd apps/dearth_app && flutter run -d chrome` / `-d linux` |
| Build all host-buildable targets | `tool/build_all.sh` (CI builds iOS/macOS/Windows on their own runners) |
| Web E2E (Playwright, 4 viewports) | `CHROME_PATH=/usr/bin/google-chrome-stable tool/e2e.sh <area>` (`SKIP_BUILD=1` reuses the web build) |
| Build the web app as the Hub serves it | `tool/build_web.sh` (not `flutter build web`: that one loads its renderer and emoji from Google and isn't compressed) |
| What the web build needs (sqlite3.wasm, drift worker, fallback fonts) | `tool/web_assets.sh` (`build_web.sh` runs it) |
| App icons from the SVG source | `tool/icons/make_icons.sh` |
| Set up, check or update a wall display | `tool/deploy_frame.sh <ip>` (`--check` changes nothing; `--no-kiosk` makes Dearth the Home app instead of FreeKiosk; a USB serial works too; `--help`) |
| Web perf check vs the last release (SPEC §12.9; CI runs it) | `CHROME_PATH=/usr/bin/google-chrome-stable tool/web_perf.sh` (`--base vX`, `--base-dir`, `--new-dir`; `ROUNDS=`) |
| The calendar's frame builds, two builds side by side on a Linux desktop | `tool/calendar_probe.sh build DIR`, then `tool/calendar_probe.sh OLD NEW` (~1.5 min each; needs xvfb-run and xdotool) |
| Perf gate on a real display (SPEC §12.9) | `tool/perf_gate.sh <ip>` (~15–20 min, unattended; ends in a Markdown report; `--update-baseline` after an accepted change) |
| Regenerate / remake voice clips | `tool/sounds/voice.py` (all; or `<clip_id>` for one) |

## The weak display (T1)

The reference is a cheap wall frame: 32-bit Android 10, 2 GB of RAM, a
PowerVR GE8300 at 1080p and 56 Hz. It left the desk on 2026-12-13, so check
changes in the web app and CI; `docs/frame.md` has the details. While coding:

- Every native dependency must ship **armeabi-v7a**.
- **No Google Play Services** (no `google_sign_in`, no FCM) and **no
  text-to-speech**: OAuth happens on the Hub, voice clips are bundled.
- Emoji past version 12 need `DearthEmoji.ttf`; content emoji go through
  `DEmoji`.
- The clock can be wrong at boot: nothing syncs until `ClockCheck` says it's
  plausible.
- Keep the bottom-right corner clear on wall displays (`kKioskCornerClearance`).

## Performance (SPEC §12 is the contract)

Budgets (§12.1): 17.9 ms a frame (build p90 ≤ 7 ms, raster p90 ≤ 10 ms), under
1 % janky frames, none over 50 ms outside cold start. No fixed memory ceiling
(owner, 2026-10-11): what counts is growth. The rules, each measured in
`docs/performance.md`:

- **Impeller keeps no raster cache**: when anything moves, everything on screen
  is drawn again. Flat fills are cheap; a gradient corner to corner, or inside a
  path or rounded card, is not.
- **Still scenery goes through `DStillPaint`**, painted once into an image. Add
  `crisp: true` when it has words and never scales. Cards and tiles in a
  scrolling list are one image each.
- **Emoji through `DEmoji`**, never as text under a changing transform.
- **Pictures from the Hub through `hubPicturesProvider`**, never
  `Image.network`: it keeps the file on the display and decodes it at the size
  shown (Solo mode's Hub sends originals).
- **Ambient motion through `AmbientTicker`**: a plain `Ticker` that skips
  updates still draws every frame.
- **No controller per list item**: `DPressable` and `DAnimatedBox` make theirs on
  first use. Do the same for any new per-item animation.
- **No blurred text shadows on T1** (`t.elevation.blur`), and no
  `SnapshotWidget` around moving pieces.
- **Spread a heavy switch over frames** (`TimeGrid`): the empty screen at its
  final size, then a part a frame. Build what replaces it behind it, in few frames.
- **Compare values in providers**: a Set, List or Map is a new object every
  time, so an unchanged one still rebuilds its watchers.
- **Measure, don't guess**: part by part, with an untouched scenario as control.

Tiers set the effects budget (§6.2): **T1** (RAM ≤ 3 GB or a weak Impeller-GLES
GPU) has no runtime blur, ambient motion at 30 fps, an image cache of 48 MB,
and keeps only Home and the current screen. Display classes (Wall-L / Wall-P /
Tablet / Phone) pick layout and navigation; `uiScale` comes from the diagonal
and viewing distance (§11.2). The renderer is settled: Impeller at 1080p
(owner, 2026-10-05).

## Data, sync and migrations (SPEC §8 is the contract)

- Ops merge **field-level last-writer-wins** under Hybrid Logical Clocks;
  ties are impossible (node id breaks them). A device's database is a
  replica — a wiped device re-bootstraps from the Hub's scoped snapshot.
- **Solo mode** runs the real Hub inside the app (rule 7); moving a
  household Solo ↔ Hub copies synced tables and blobs, stamps imported
  rows with the target's clock (a fresh Hub's defaults would otherwise
  win), and leaves integration secrets behind (§8.7).
- Scopes (§8.5) are implemented at **table granularity** in v1;
  row-level rules (private lists, per-calendar visible roles) are a
  known follow-up.
- **Schema migrations stay additive** (§8.4.5): bump `schemaVersion`,
  add `if (from < N)` steps in `DearthDb.migration`, and extend
  `packages/dearth_core/test/schema_test.dart` to upgrade a database
  file at the old version. Hub-only tables are created on devices too
  and stay empty there.
- **Android Keystore is shared by every build of `app.dearth`**: anything
  that starts a demo/session in-process on the device (the perf-gate
  scenarios) must use `SessionStore(secure: false)`, or it wipes the
  installed app's Hub token.

## Toybox and its voice

Read `skills/toybox-game/SKILL.md` first, and its `references/voice.md` before
touching a voice line. What holds whatever the task:

- **62 games ship** (SPEC §10.8; Appendix B is the per-game contract), all on by
  default: ages are starting points (FR-TOY-01).
- **A game id is forever**: it is in every `game_events` row. The level ladder is
  recomputed from rounds, so it converges with no level table.
- All art is drawn in code. Every clip is bundled, in plain git (rule 13).
- **The voice is designed from words, never cloned from a real person**, even if
  asked, and no person or character is named in its description: the clips ship
  in a public repo. The owner picked it on 2026-12-22. Remake only the lines
  you change; `voice.py --all` is the owner's call (~30 MB of history each time).

## Releases and updates (SPEC §15.3)

- Every green push to `main` publishes **`v<major>.<minor>.<run>`**, and displays
  that install by themselves take it (57 MB and a restart). A push of
  documentation alone (`**.md`, `docs/`, `skills/`: `paths-ignore` in
  `build.yml`) runs and publishes nothing, so keep anything the build or a test
  reads out of those paths. An APK per ABI, all signed with one release key:
  GitHub secrets in CI; locally `apps/dearth_app/android/key.properties` (gitignored) points at
  `~/.config/dearth/android-release.jks`, which must be backed up.
- **The app updates itself from GitHub**, not through the Hub: two minutes after
  start, every four hours, and when Settings → Updates opens, checked against
  the APK's SHA-256. It installs silently where the device's own adbd lets it
  (`pm install -r -S size` with the APK streamed to its stdin, in the
  foreground: adbd kills what a shell leaves behind), else through Android's
  confirm screen. Per display: When I tap (default) / Nightly / When idle;
  never while a timer runs.
- **The Hub updates itself** through the Watchtower beside it in `compose.yml`
  (wiki → Updating). Without it, it only reports. The owner updates the
  household's Hub: if a task needs a newer one, stop and say so.
- CI's `web-perf` job gates every release (`tool/web_perf.sh`).
  `tool/perf_gate.sh` needs a real display: ask the owner before running it.

## Testing

CI runs everything below on every push (golden rule 1); these are the
commands it uses, for reproducing a failure it reports.

- `dearth_core`, `dearth_integrations`, `dearth_hub`: `dart test`. Provider
  adapters are tested against recorded fixtures; no network in tests.
- `dearth_ui`, `dearth_app`: `flutter test` (unit + widget). Widget tests
  run as Android: platform channels report missing-plugin errors as
  their own failures, so the harness (`test/support/`) fakes them.
- End to end: `tool/e2e.sh` builds the web app, starts a Hub with
  `DEARTH_FAKE_PROVIDERS=1` on a temp data dir, and runs Playwright across
  the Wall-L, Wall-P, Tablet and Phone projects. `SKIP_BUILD=1` reuses the
  last web build. `CHROME_PATH=/usr/bin/google-chrome-stable` uses a system
  Chrome instead of downloading one. Extra arguments go to
  `playwright test`, e.g. `tool/e2e.sh tests/calendar.spec.ts`. CI splits
  the suite across sixteen runners (`--shard=N/16`: the runners free under
  the free plan's 20-job limit when the web build lands, see the top of
  `build.yml`) against the Hub job's compiled binary
  (`DEARTH_HUB_BIN`); locally it runs three
  browsers (more starve each other and journeys time out). Playwright's
  runner needs Node: under Bun it can't load its TypeScript config, and
  the time is all in the browser anyway.
- `tool/check.sh` runs analyze and every suite at once after codegen
  (`--serial` for one at a time). CI runs it in groups on separate runners
  (`--only=codegen`, `--only=analyze`, `--only=core,integrations,hub,ui`,
  and `--only=app --shard=N/4`, which splits the app's tests four ways);
  the failing job's name gives the command that reproduces it.
- E2E specs drive the app through `e2e/tests/helpers.ts`:
  - `openDemo(page, route)` starts a seeded local household at a fixed
    clock (`?demo=1&e2e=1&now=…`).
  - `tap()` clicks the centre of the node, as a finger would. Empty
    semantics containers can overlap it in the DOM, and Flutter hit-tests
    the pointer position itself.
  - `expectText()` polls the aria-label and the text content.
  - `scrollTo()` wheels lazy lists until a `tid` is built (wall side
    sheets start near the middle: it wheels over the target's own column).
  - `goTo()` uses whichever navigation chrome the layout shows.
  - Widget tests that open a Toybox game must scroll the launcher tile
    into view (`openToyboxGame` does it and fails unless the game opened;
    it takes provider `overrides`).
- Name tests after requirements where possible: `FR-CAL-12: quick add …`.
- Flaky watch: the meals FR-RCP-01 scaling journey (CI shard 5/16) failed
  twice at one stepper step and passed elsewhere — if it fails, rerun
  before digging.

## Code generation

Drift code lives next to the schema (`database.g.dart`) and is committed.
After editing `tables.dart`, run `tool/codegen.sh`. Builders take ~90 s the
first time.

## Style

- Strict analysis (`analysis_options.yaml` at the root). No `dynamic`, no
  `print` (use `package:logging` / the app logger).
- The code isn't `dart format`-ed (lines run to ~160–200 columns). Don't
  run the formatter on existing files: it reflows unrelated code and buries
  the real change in the diff.
- Prefer small, composable widgets with `const` constructors.
- Riverpod: narrow providers, `select` in widgets, no business logic in
  `build`. Riverpod 3 pauses providers that nothing listens to, so in an
  event handler `ref.read(p).value` is null and `ref.read(p.future)` can
  wait forever unless a visible widget watches `p`. For one-off reads,
  query the database directly (e.g. `shoppingListOnce(db)`).
- Comments explain *why*. Reference spec sections (`SPEC §8.4`) when a rule
  comes from there.

## Gotchas that cost time (all verified)

- `DTheme` exposes the type scale as `text`, not `type`:
  `ThemeExtension.type` is the extension lookup key; overriding it made
  `DTheme.of(context)` fail.
- Text drawn above the Navigator (toast host, overlays) or in the display
  layer (screensaver, night clock — rendered above the app's Navigator
  while the app sits under `TickerMode(enabled: false)`) needs its own
  `Material(type: transparency)` ancestor or Flutter draws the yellow
  debug underline; the display layer also needs its own Navigator for
  sheets, and it must *listen* to what it shows (Riverpod 3 pauses the
  subscriptions of consumers under a disabled TickerMode, so a `ref.read`
  can be empty or stale). `expectNoFallbackText()` in
  `test/support/app_harness.dart` catches fallback-styled text.
- A `GestureDetector` inside a `tid` forms its own semantics node and
  drops the id: use `excludeFromSemantics: true` when the gesture needs
  a pointer position anyway. Related: Flutter web drops a node's
  `flt-semantics-identifier` when its role changes — keep a tid'd
  control's `onTap` non-null (do nothing instead).
- Never derive an id from `String.hashCode` — the web and the VM hash
  strings differently (holiday ids are name slugs; deterministic ids are
  UUIDv5 via `stableId`).
- A quick second tap can race a widget's own in-flight animation (a
  flying cookie caught a tap and flew straight back): make moving
  pieces ignore taps while animating.
- Review renders that pump in one frame show implicit animations mid-
  flight: pump review screenshots in steps.
- A backgrounded shell function's `$!` is the subshell, not `adb` — adb
  logcat readers leak in perf tooling without explicit pids.
