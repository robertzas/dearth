# Developing Dearth

The detail behind `AGENTS.md`: every command, the tests, releases, data and
migrations, and the traps that cost time. Read the section a task needs
(`grep -n '^## ' docs/development.md`), not the whole file.

## Commands

| Purpose | Command |
|---|---|
| Everything green? | the latest `build.yml` run on `main` (`tool/check.sh` reproduces the analyze/unit-test gate locally, `--serial` one at a time; it does not run E2E, web-perf, Docker or platform builds) |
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
| Regenerate / remake voice clips | `tool/sounds/voice.py` (new/changed lines only; name clip ids for new takes; `--all` remakes everything and is the owner's call) |

## What is in tool/ and .github/

- **`tool/`**: `start.py` (session state and `--check` for docs: paths, env vars, tool flags and toolchain versions; `--self-test` checks its scanners), `guard_read.py` (Claude hook refusing whole-file reads over 600 lines), `check_invariants.py` (AGENTS/CI golden-rule scan; `--self-test` checks its scanners and allowlists), `check_lfs.sh` (new LFS object guard: inspects every commit from the merge-base plus staged/unstaged/untracked files and base/HEAD attributes, catching renames, type changes, add-then-delete history and `.gitattributes` weakening; fails closed on an unknown base or missing merge-base), `test_check_lfs.sh` (fake-repo regression tests for the guard), `test_check_sh.sh` (check.sh argument/zero-job/lockfile regression tests), `check.sh`, `codegen.sh`, `build_all.sh`, `e2e.sh`, `dev_hub.sh`, `build_web.sh`, `web_assets.sh`, `web_perf.sh` (A/B perf check; checksum via `sha256sum` or `shasum -a 256`), `deploy_frame.sh`, `perf_gate.sh`, `provision.sh` (shared by both ADB scripts: passes a fresh `dearth_provision_nonce` request id to `ProvisionActivity` and waits for its nonce-matched, secret-free success or refusal log line), `test_provision.sh` (fake-adb regression tests for stale logs, refusals, flag mismatches, timeouts and unavailable logcat), `calendar_probe.sh` (see Commands). `icons/` (SVG source of every app icon, `make_icons.sh`). `fonts/make_emoji_font.sh` (builds `DearthEmoji.ttf`: the emoji Android 10's font lacks, from a pinned Noto Color Emoji) and `web_fallback.sha256` (the emoji and symbol fonts the web build downloads from Google Fonts, pinned; a Flutter upgrade can change their paths, and the build then fails and says what to do). `perf/` (perf-gate baselines). `sounds/` (the Toybox voice). `find_adb.sh` (how both ADB scripts find adb). `web_finish.mjs` (last step of `build_web.sh`: drops files no browser loads, compresses the rest, and generates the offline `sw.js` service worker from `tool/web_sw.template.js` for the Hub-served PWA; the bounded shell precache includes the pinned fallback and app fonts, navigations and mutable entrypoints are network-first with cache fallback, other static shell files are cache-first, and `web_sw.template.js` skips `/api/*` and cache-busts on build content). `image_formats.sh` (every picture format through the Hub image's libvips; the Dockerfile runs it, so an image that can't read one isn't built). `web_assets.sh` pins `sqlite3.wasm` by SHA-256: a new sqlite3 version needs its hash added there (Bash 3.2-safe for stock macOS).
- **`.github/`**: `workflows/build.yml`: every push to `main`, except one of documentation alone (its `paths-ignore`), runs the gate and the E2E suite, builds every platform plus the Hub image, and publishes a GitHub release `v<major>.<minor>.<run>` (major and minor from the app's pubspec, the patch is the run number). Documentation-only pushes/PRs run the lightweight `workflows/docs.yml` (`tool/start.py --check` and the LFS budget guard) and publish nothing. Third-party actions are pinned by full commit SHA with the version tag in a comment (CI-14/OPS-6); bump them deliberately or via `dependabot.yml` — never replace with a mutable major tag. `actions/setup`: shared Flutter, pub and LFS setup. `actions/hub-build`: one Hub bundle from the Hub-only workspace (`hub/pubspec.workspace.yaml` and its pinned lockfile `tool/hub-build/pubspec.lock`, also used by the Dockerfile; kept outside `hub/` so the root `flutter pub get` cannot delete it).

**Toolchain** (2026-12-28): Flutter 3.50.3 and Dart 3.14.3; every package at its
latest stable except test, qr and material_color_utilities, which the SDK pins.
AGP 9.4.1, Kotlin 2.4.20 and Gradle 9.6.1, the newest Flutter 3.50 knows. Node 26
for E2E.

## Testing

CI runs everything below on every push (AGENTS rule 1); these are the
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
- `tool/check.sh` runs analyze and every unit-test suite at once after codegen
  (`--serial` for one at a time, `--check-generated` to fail on stale generated
  files; portability: works on Bash 3.2). It rejects unknown/misspelled
  `--only` tokens, refuses an empty job set, and only accepts `--shard` when
  `app` is selected. CI runs it in groups on separate runners
  (`--only=codegen`, `--only=analyze`, `--only=core,integrations,hub,ui`,
  and `--only=app --shard=N/16`, which splits the app's test files into
  greedily balanced shards);
  the failing job's name gives the command that reproduces it.
- **What fails in CI, and what catches it first** (14 of the 95 runs that finished
  from 2026-12-09 to 2026-12-25, each read). Running just the new test file would
  have caught one for certain. So before pushing, run the new test file, then:
  - *Four were a Toybox test that depended on the deal* or on how long a clip is. Games
    now deal from a fixed seed in tests (`kDeal` in `test/support/app_harness.dart`), so
    a run repeats. Try others with a new or changed test:
    `for d in 2 3 4; do DEAL=$d flutter test test/<file>; done`.
  - *Two were an old test of what the commit changed* (the launcher's order, a
    widget found as "the first `LayoutBuilder`"). Run the test files that name it:
    `git grep -l <Widget or tid> -- '*_test.dart'`.
  - *Two were an E2E journey that raced* (a press timed at 900 ms; a list longer
    than what is built). Wait for what the user sees, and scroll to a row first.
  - *One was a new E2E spec nobody had run*: `SKIP_BUILD=1 tool/e2e.sh tests/<file>`
    after `tool/build_web.sh`.
  - *One was a slower start on the web*, which only E2E and the web perf check see.
  - *One was a real bug*: a job still running while the Hub stopped.
  - *Two were an Android build* after a Gradle or manifest change (build an APK before
    pushing those), and one no macOS runner being free (`SKIP_APPLE`).
- E2E specs drive the app through `e2e/tests/helpers.ts`:
  - `openDemo(page, route)` starts a seeded local household at a fixed
    clock (`?demo=1&e2e=1&now=…`).
  - `pairedPage(browser, baseURL)` is a wall display paired as an admin with
    the test Hub (via an admin enrollment code, because `DEARTH_AUTO_APPROVE`
    deliberately never mints admin devices, SEC-4), for what the demo has no
    Hub for. The Hub accepts photo folders under `DEARTH_E2E_PHOTOS`;
    `photos.spec.ts` draws its own pictures there.
  - `tap()` clicks the centre of the node, as a finger would. Empty
    semantics containers can overlap it in the DOM, and Flutter hit-tests
    the pointer position itself.
  - `expectText()` polls the aria-label and the text content.
  - `listItem(page, name)` matches an exact list row (`name` / `name, done`),
    excluding the adjacent `Remove <name>` button; list journeys use it (or an
    anchored regex) instead of an unanchored `button()` name.
  - `scrollTo()` wheels lazy lists until a `tid` is built (wall side
    sheets start near the middle: it wheels over the target's own column).
  - `goTo()` uses whichever navigation chrome the layout shows.
  - Widget tests that open a Toybox game must scroll the launcher tile
    into view (`openToyboxGame` does it and fails unless the game opened;
    it takes provider `overrides`).
- Name tests after requirements where possible: `FR-CAL-12: quick add …`.
- Flaky watch: no open flakes. The old meals FR-RCP-01 scaling journey no
  longer flakes (it waits for the intermediate stepper value); the shard-8
  Toybox `wall-p` timeout was a lazy-semantics race in `scrollTo`, which now
  reads boxes atomically in a bounded loop with a clear timeout, and the
  Toybox settings journeys await their section heading before scrolling.

## Data, sync and migrations

SPEC §8 is the contract.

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

Drift code lives next to the schema (`database.g.dart`) and is committed. After
editing `tables.dart`, run `tool/codegen.sh`. Builders take ~90 s the first time.

## Releases and updates

SPEC §15.3 is the contract.

- Every green push to `main` publishes **`v<major>.<minor>.<run>`**, and displays
  that install by themselves take it (57 MB and a restart). A push of
  documentation alone (`**.md`, `docs/`, `skills/`: `paths-ignore` in
  `build.yml`) publishes nothing; `workflows/docs.yml` still runs
  `tool/start.py --check` and the LFS budget guard (docs images are LFS objects)
  for it. A docs-only push landing while a code build is still running does not
  cancel that build's release: the freshness checks (`tool/check_freshness.py`)
  accept `main` advancing only through those ignored paths and still refuse any
  code change after the built commit. Keep anything the build or a test reads
  out of those paths. An APK per ABI, all signed with one release key:
  GitHub secrets in CI; locally the gitignored `key.properties` beside
  `apps/dearth_app/android/build.gradle.kts` points at
  `~/.config/dearth/android-release.jks`, which must be backed up. Release and
  profile builds fail closed without a key; debug builds use the debug key and
  need no keystore. For a local debug-signed non-release experiment, set
  `DEARTH_ALLOW_DEBUG_SIGNING=1` (or pass `-Pdearth.allowDebugSigning=true`);
  CI refuses missing secrets on `main` (CI-4). `tool/deploy_frame.sh` and
  `tool/perf_gate.sh` use the release/profile key on real frames; `deploy_frame.sh`
  allocates a free local ADB forward port per run, and device provisioning goes
  through the exported `ProvisionActivity` shared helper (`tool/provision.sh`)
  which accepts only shell/root callers (public API on Android 14+, with a
  reflective pre-34 path that fails closed and logs a refusal if a ROM hides
  the caller identity instead of crashing), logs a secret-free
  `Provisioned ok <nonce>` line with the requested flags after committing
  prefs, and makes both scripts fail rather than reporting success on a refusal,
  flag mismatch, timeout or stale log line (the helper passes a fresh
  `dearth_provision_nonce` per request and requires the same nonce back). The
  caller policy, probe selection and reflection denial/missing/exception
  failure paths are pure-Kotlin JVM unit tests (`ProvisionCallerTest`,
  `:app:testDebugUnitTest`); an API-29 emulator is not available in CI, so the
  hidden-API probe itself is still verified on the frame.
- **Hub image reproducibility** is partial: base image digests, the Hub-only Pub
  lockfile (`tool/hub-build/pubspec.lock`; `pubspec.lock` is the full
  workspace's) and `Dockerfile`'s `VIPS_VERSION` are pinned, but apt still reads live
  Debian trixie repositories (build tools/runtime packages can move). Bump
  `DEBIAN_DIGEST` and `VIPS_VERSION` together when trixie supersedes the vips
  source version; see the comments in `Dockerfile`.
- **Restoring a Hub backup**: stop the Hub first (restore refuses while it is
  listening), keep the original `dearth_key` — backups do not contain it — and
  use `dearth_hub restore <backup.db> [--blobs-dir DIR] [--allow-missing-blobs]`;
  restore fails closed if the key cannot decrypt the backup's secrets
  (`--allow-unreadable-vault` overrides for diagnosis only); see
  `docs/owner.md` and wiki → Backups for the runbook and secret-key custody.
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

## Binary files and Git LFS

**Binary files go through Git LFS.** `.gitattributes` lists the
extensions (images, fonts, wasm, archives, media). Check
`git lfs ls-files` before committing a new kind of binary. Generated text
(`database.g.dart`, `web/drift_worker.js`) stays in plain git, and so do,
by the blocks at the end of `.gitattributes`, the generated app icons
(small, changed about once a year), the generated SQLite web runtime
(`apps/dearth_app/web/sqlite3.wasm`; owner, 2026-12-28: ~0.75 MB, changes
only with sqlite3 upgrades) and the Toybox's voice clips (owner,
2026-12-22: ~30 MB, so never remake them all casually). The LFS budget ran
out in December 2026 and the freeze ended on 2027-01-01: `tool/check_lfs.sh`
blocks new LFS objects only before that UTC date (or a renewed freeze date),
so new LFS objects are allowed again; spend the refilled budget sparingly and
ask the owner before large additions.

## Gotchas that cost time

All verified.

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
  It also misses a change of nothing but the id: give a list's items a
  `ValueKey`, or a tile reused for the next row keeps the last one's.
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
