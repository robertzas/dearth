# ROADMAP

Everything worth doing next, in one list: bugs, speed, the web app, the Hub,
CI, tests, code and features. It replaced `SUGGESTIONS.md` and PROGRESS's
"Open items" on 2026-12-22, after a review of the whole tree.

**How to use it**

- Name an item by its id ("do BUG-1"). Ids are never reused or renumbered.
- One item at a time: finish it (docs, tests, green CI), then stop and report.
- When an item is done, **delete it here** in the same commit; the git log
  keeps the history. Durable findings go to `AGENTS.md`, `SPEC.md` or `docs/`.
- New items need evidence: a file and line, a measurement, or steps to
  reproduce. Say what wasn't checked.
- 🔴 loses data or breaks a promise · 🟡 people notice it · ⚪ nice to have
- Size: **S** one small change · **M** one session · **L** several sessions,
  with a plan first
- *Reproduced*: seen happening on 2026-12-22 (a throwaway test or a local
  Hub). *Measured*: a number from that day. *Read*: follows from the code, not
  run. Line numbers are from commit `bfaae97`.

## Next up (recommended order)

| | Item | Why first | Size |
|---|---|---|---|
| 1 | BUG-1 | One dropped download leaves a display without its data for good, and it says "synced" | S |
| 2 | BUG-2 | Edits made on the wall can silently never reach Google | M |
| 3 | BUG-3 | One stalled connection stops weather, calendars or photos until the Hub restarts | S |
| 4 | BUG-4 | The reward jar can be emptied again and again on a kid's display | S |
| 5 | CI-1 | A docs-only push ships a release to every display | S |
| 6 | WEB-1, WEB-2 | A 6 MB download becomes 1.5 MB, and the web app stops needing Google to start | M |
| 7 | PERF-1, PERF-2 | The photo frame keeps its photos, and never decodes a 12 MP original | M |
| 8 | PERF-3 | The Hub's heartbeats stop rebuilding the calendar on an idle wall | S |
| 9 | HUB-2, HUB-3 | Adding an album stops flooding every display, and a NAS scan stops freezing the Hub | S |
| 10 | PERF-6 | Opening Calendar and Month is still the slowest thing the family does | L |

---

## Bugs

### BUG-1 🔴 A failed snapshot download leaves a display missing its data (S)

*Reproduced.* A new or repaired device downloads a snapshot. If that download
fails once, the socket stays open and the next live change moves the cursor
past everything the device never got. It then shows as synced, and after a
reconnect the Hub sees a good cursor and sends no snapshot. In the test the
household row and an earlier list item were still missing after reconnecting.

- **Where:** `apps/dearth_app/lib/core/sync/sync_client.dart`: `_onWelcome`
  (304) sets `_welcomed` before `_bootstrap` (329); `_applyOps` (375) moves the
  cursor whatever it was. A failed bootstrap also skips the ping and telemetry
  timers, and a repair forgets itself (414) before it has succeeded.
- **Fix:** a failed bootstrap closes the socket and reconnects with backoff. No
  live op is applied, and no cursor saved, until a snapshot is in.
  `_repairPending` clears only after the repair worked. A device already hit
  has a cursor but no `households` row: start it again from 0.
- **Done when:** a test that fails the first snapshot request ends with every
  row, and one that fails during a repair still repairs.

### BUG-2 🔴 Wall edits to Google calendars can be lost (M)

*Read.* The events waiting to go to Google are a set in memory, emptied before
they are sent. A Hub restart (its own updates, a power cut) loses them. So do
five failures ten minutes apart (some 40 minutes without internet), and a
single "reconnect Google" answer. Nothing tells the family, and the two calendars
stay different. SPEC §8.4.3 promises nothing entered is dropped silently.

- **Where:** `hub/dearth_hub/lib/src/jobs/google_job.dart`: `_dirty` (32),
  `_dirty.clear()` (175), the give-up at five tries (213). An error that isn't
  a `ProviderException` leaves the loop and drops the rest of the batch.
- **Fix:** keep the queue in `job_states`, and remove an event once Google has
  it. Network, 5xx and sign-in errors retry without a limit, with backoff.
  Only a refusal of that one event (4xx) gives up, and Settings → Calendars
  says which event. Show how many are waiting.
- **Done when:** tests cover a restart between edit and push, an outage longer
  than an hour, and a reconnect.

### BUG-3 🟡 A stalled response stops a Hub job until the Hub restarts (S)

*Read.* The 20 s timeout covers the response's headers, not its body. A
connection that stalls halfway never ends, the job stays marked as running,
and the scheduler never runs it again.

- **Where:** `packages/dearth_integrations/lib/src/http/fetcher.dart:72`;
  `hub/dearth_hub/lib/src/jobs/scheduler.dart:72`.
- **Fix:** put the timeout around the whole exchange (longer for photos), and
  give each job a time limit in the scheduler as a second net.
- **Done when:** a fetcher test with a body that never ends times out, and a
  scheduler test shows a stuck job runs again.

### BUG-4 🟡 Opening the reward jar is refused by the Hub on some displays (S)

*Reproduced.* On a kid's-room display, and on any display that isn't an admin
device while grown-up mode is locked, the surprise is shown and then the Hub
refuses the entry that empties the jar (`acl:approval_requires_adult`). The
repair fills the jar again, so it can be opened again.

- **Where:** `hub/dearth_hub/lib/src/kernel.dart:136` allows only `undo` and
  `redeem`; `openJarOps` (`features/kids/kids_ops.dart:149`) writes
  `jar_reveal`.
- **Fix:** the Hub accepts a `jar_reveal` that the kid's jar balance covers.
  The same list names `denied` where the app writes `declined` (135): share
  the names from `dearth_core`.
- **Done when:** a Hub test opens a full jar from a kid's-room device and is
  refused with an empty one.

### BUG-5 🟡 "This and following" restarts the count of a repeating event (S)

*Reproduced.* A series of 10 lessons changed from the 5th on becomes 14: the
new series keeps `COUNT=10`. Only series with a count, which come from Google
or ICS, are affected.

- **Where:** `apps/dearth_app/lib/features/calendar/event_ops.dart:195`.
- **Fix:** the new series gets the count minus the instances before the split.

### BUG-6 🟡 A half-written picture can be served, and cached for a year (S)

*Read.* A resized picture is written straight to its final name, and a second
request checks that name before it checks whether the file is still being
made. A Hub stopped mid-write leaves a broken file for good. The reply says
"immutable", so a display keeps what it got.

- **Where:** `hub/dearth_hub/lib/src/blobs.dart:127`.
- **Fix:** write to `.part`, then rename, as `_put` already does. Delete left-over
  `.part` files at start.

### BUG-7 🟡 A device whose keystore fails is unpaired at every start (S)

*Read.* When Android's keystore refuses the token, `save` puts it in the
database, but `load` reads only the keystore.

- **Where:** `apps/dearth_app/lib/core/session.dart:107` and 142.
- **Fix:** `load` falls back to `session.token`.

### BUG-8 ⚪ The Hub accepts changes to append-only tables (S)

*Read.* SPEC §8.4.4 says it rejects them. `_validate` never looks at the kind
of op, so a device could rewrite or delete a ledger entry.

- **Where:** `hub/dearth_hub/lib/src/kernel.dart`, `_validate`.
- **Fix:** for `appendOnly` tables, accept only `insertOnly` from devices.

### BUG-9 ⚪ Edits can lose to older ones after an offline restart (S)

*Read.* The clock that stamps edits starts from the wall time at each start. A
device whose clock is behind and that can't reach the Hub stamps new edits
older than its own last ones, and they don't take. The Hub has the same gap.

- **Where:** `hlcProvider` (`apps/dearth_app/lib/core/providers.dart:31`),
  `HubKernel`.
- **Fix:** start the clock from the newest stamp in the database.

### BUG-10 ⚪ On the web, a sound that failed to load once stays silent (S)

*Read.* The native player forgets a failed load and tries again; the web one
keeps the failure (`apps/dearth_app/lib/core/sound_web.dart:29`).

### BUG-11 ⚪ Discover shows the same feeds for as long as the app runs (S)

*Read.* `recipeFeedProvider` (`features/meals/meals_data.dart:246`) is never
refreshed. On a wall that stays up for weeks, "Popular this week" is from the
day it started. **Fix:** let a feed go some hours after it was last shown.

---

## Speed on the displays

What was measured so far, and how, is in `docs/performance.md`.

### PERF-1 🟡 Displays keep no photos on disk (M)

*Read.* SPEC FR-SSV-06 [M1] promises the next 200 photos stay on each display,
and §8.4.7 a cache on disk. The app has none: `Image.network` keeps pictures in
memory only, 48 MB on T1, about five full-screen photos (8.3 MB each decoded).
Every slide is fetched again, and with the Hub down the frame falls back to
the drawn art. Browsers have their own cache; this is the native apps.

- **Where:** `features/photos/screensaver.dart:133`, 301 and 332, and the other
  `Image.network` calls (recipes, faces, jigsaw, thumbnails).
- **Fix:** an image provider for Hub blobs with a disk cache by sha and size
  (LRU, §12.1's caps), and a slow prefetch of the next slides. The token stays
  out of the key, so pairing again keeps the cache.
- **Done when:** the frame shows its photos with the Hub stopped, tested with a
  Hub that goes away.

### PERF-2 🟡 In Solo mode the frame decodes full-size photos (S)

*Read.* A built-in Hub can't resize, so it serves originals, and the
screensaver asks for no decode size. A 12 MP photo is 48 MB decoded, all of
T1's image cache. SPEC §7.2 says the app decodes at display size.

- **Where:** `features/photos/screensaver.dart:133`, 301, 332 and the viewer in
  `photos_screen.dart:179`. **Fix:** `ResizeImage` in both the precache and the
  slide, from one helper so the two share an entry. Do it with PERF-1.

### PERF-3 🟡 The Hub's heartbeats rebuild an idle screen (S)

*Measured.* Five writes of a calendar's `last_sync_ms`, which change nothing on
screen, recomputed the week's events five times and the countdowns five times.
Five writes of `integrations.status` made every watched setting send its value
again. On a real household that is every 10 minutes per Google calendar, every
3 with Google Tasks, and every weather refresh. Each is also an op in the log
and a transaction on every display.

- **Where:** `enabledCalendarIdsProvider` (`core/data/calendar.dart:48`) and
  `settingProvider` (`core/data/household.dart:85`) never compare values; the
  writes come from `integrations.dart:83`, `google_job.dart` and
  `photos_job.dart`.
- **Fix:** compare in the providers (the raw setting before decoding, the set of
  ids by value). On the Hub, write a status only when its text changed, and
  the times at most once an hour or outside the synced tables.
- **Done when:** a provider test counts no recompute for a heartbeat.

### PERF-4 ⚪ Ten database round trips before the first frame (S)

*Read.* `main.dart` and `SessionStore.load` read keys one at a time, each a trip
to the database worker (slow on the web, AGENTS rule 11). Read them in one query.

### PERF-5 ⚪ A weak display starts at full effects, then rebuilds (S)

*Read.* `perfTierProvider` (`app/display_state.dart:176`) says t3 until Android
answers, then the whole theme changes. Remember the last tier and start with it.

### PERF-6 🟡 Opening Calendar and Month is still far over budget (L)

Build p90 on the frame (2026-12-07): opening Calendar 310 ms, Month 251, paging
a week 168, against a budget of 7. The work since then took about a quarter
off on the emulator. No single hotspot is left: it is the number of widgets
built in one frame.

- **Fix, in order:** measure again with CI's web check; build the visible hours
  first and the rest over the next frames; draw month cells and event blocks in
  one painter each, as recipe cards and Toybox tiles are.
- Keeping Calendar alive on T1 would do most of it for memory: see OWN-1.

### PERF-7 ⚪ Weather and sync messages are decoded on the UI thread (S)

*Measured on a desktop:* 0.55 ms for a 9 KB report. A real 10-day report is
about 34 KB and the frame's CPU is many times slower, so expect a dropped frame
or two at each refresh. SPEC §12.7 wants large payloads in an isolate: use
`compute` past some size on native.

### PERF-8 ⚪ Memory pressure clears only one of three image caches (S)

*Read.* `didHaveMemoryPressure` (`app/app.dart:98`) leaves `DEmoji`'s 24 MB and
`DStillPaint`'s 16 MB. Clear them too, and let the emoji on screen redraw.

### PERF-9 ⚪ Per-day data is kept for as long as the app runs (S)

*Read.* The providers for meals, chores, routine runs and the kid's day are
keyed by date and never let go: one more set per day and per week paged, on a
display meant to run for 30 days. Use `autoDispose` with `keepFor`, as the
calendar windows do. `core/data/household_data.dart:79`, 113, 129;
`features/kids/kids_data.dart:63`; `features/calendar/kid_day.dart:52`.

### PERF-10 ⚪ Drawing that breaks our own rules (M)

*Read, none measured: measure before changing.*

- `Opacity` over a moving pill in `features/kids/celebration.dart:170`, and over
  emoji in `kid_widgets.dart:108` and `kid_timeline.dart:369` (give `DEmoji` an
  opacity).
- Full-screen gradient boxes behind moving games: Bubble Pop, Music, Feed the
  Monster, Shape Sorter, Word Pop and the shared `Backdrop`. Use `DStillPaint`.
- The weather chart's gradient, and the blurred text shadow on the art titles
  in `photos_screen.dart`.
- Three launcher icons still drawn live on every frame of its scroll: Who Has
  More?, Letter Monster and Word Pop (a radial gradient).

### PERF-11 ⚪ Home's agenda is rebuilt every minute (S)

*Read.* Every row is rebuilt to move the "now" line
(`features/home/agenda_card.dart:35`). Give the line its own widget.

### PERF-12 ⚪ Each finished Toybox round reads a child's whole history (M)

*Read.* The ladder query (`features/toybox/toybox_data.dart:168`) ranks every
round ever played, on every new round, and the table only grows. Not slow
today. Measure with a year of play (about 30,000 rows) before deciding.

---

## The web app

### WEB-1 🟡 The Hub sends the web app uncompressed (S)

*Measured.* `main.dart.js` goes out as 6.0 MB; gzip makes it 1.74 MB and brotli
1.48. `sqlite3.wasm` is 0.76 MB and would be 0.36. `server.autoCompress`
(`hub/dearth_hub/lib/src/server.dart:135`) only works on replies without a
length, and files have one. A reverse proxy may hide this; the LAN address
doesn't.

- **Fix:** compress the files when the image and archives are built, and serve
  the `.br` or `.gz` beside each. Compress large JSON replies too (recipes).
- Also here: everything but `index.html` is cached for an hour (168), so a
  browser can run the old app after an update. Files already carry an ETag:
  send `no-cache` and let the browser ask.

### WEB-2 🟡 The web app needs Google's servers to start (S)

*Read, from the built bootstrap.* CanvasKit loads from `gstatic.com` and emoji
from Google Fonts. On a network without internet the page never gets past its
splash, though the files are already in the build. Build with
`--no-web-resources-cdn`, and bundle an emoji font for the web (its size needs
a look). A test blocks every outside host and opens Home.

### WEB-3 🟡 The faster renderer and database are switched off (M)

*Read.* SPEC §12.10 wants skwasm and the isolation headers. CI builds without
`--wasm` and the Hub sends no COOP/COEP. Without them Chrome can't use the fast
file storage either, and the database runs on IndexedDB. Send the headers
(`credentialless`, so recipe photos from other sites still load), build with
`--wasm`, and compare with `tool/web_perf.sh`.

### WEB-4 ⚪ The splash still shows the old "D" (S)

`apps/dearth_app/web/index.html` draws a purple square with a letter; the icon
has been the family under a roof since 2026-12-07.

---

## The Hub

### HUB-1 🟡 Thirty days of weather fill the log and every backup (M)

*Estimated.* Each refresh stores a whole report as an op, about 34 KB, 144 times
a day. That is some 150 MB in the 30-day log, against a few MB of family data,
and it is copied into each of up to 22 backups. A device that was away for a
day receives every one. Check first on the real Hub:
`SELECT tbl, COUNT(*), SUM(LENGTH(op_json)) FROM op_log GROUP BY tbl`.

- **Fix:** for rows only the Hub writes (weather, integration status), keep only
  the newest op when compacting, and skip older ones when a device catches up.

### HUB-2 🟡 Photos are added and removed one write at a time (S)

*Read.* Up to 150 photos a run, each its own transaction and its own message to
every display, and each makes a display showing photos read the whole list
again. AGENTS rule 11. `hub/dearth_hub/lib/src/jobs/photos_job.dart:244` and
276. **Fix:** write in groups of 25, and removals in one.

### HUB-3 🟡 Scanning a photo folder freezes the Hub (S)

*Read.* The hourly scan lists and stats up to 10,000 files synchronously on the
Hub's only thread (`photos_job.dart:198`). On a slow NAS, sync and every page
wait for it. **Fix:** run it in an isolate.

### HUB-4 🟡 Downloaded pictures are never cleaned up (M)

*Read.* The clean-up skips every blob that came from a web address
(`blobs.dart:178`): all recipe pictures ever shown, and an album's photos after
the album is removed. Looking one up by its address also reads the whole table.
**Fix:** remember when a blob was last read; remove those nothing points at and
nobody has opened for 90 days; add an index on `origin` (schema version 4).

### HUB-5 🟡 Forty recipe cards start forty downloads at once (S)

*Read.* `/api/img` has no limit: each new picture is a download and up to four
`vips` processes, and two displays asking for one picture fetch it twice.
**Fix:** a queue of four, one fetch per address, and one `vipsheader` call
instead of two (`blobs.dart:151`, 162).

### HUB-6 ⚪ The admin password costs 0.6 s of CPU on every request (S)

*Measured:* 0.63 s a call on a desktop. Moving a household sends it with every
picture, so 1,000 photos add about ten minutes. Remember a checked password's
hash in memory (`api/http_utils.dart:77`).

### HUB-7 ⚪ Some ICS feeds are rewritten every six hours (S)

*Read.* A feed without `LAST-MODIFIED` that stamps the time of download looks
changed every time, so every event is written again (`basic_jobs.dart:112`).
Compare the fields before writing.

### HUB-8 ⚪ The Hub writes ops one at a time (M)

*Read.* `HubKernel.write` and `accept` run several statements per op, while
devices use `applyOpsBulk`. It matters when a household is imported, above all
into the Hub inside a wall display. `kernel.dart:48`.

### HUB-9 ⚪ A slow device that is already live isn't limited (M)

The buffer of a device catching up is capped since 2026-12-22. The socket
doesn't say how much it hasn't sent, so a live one that reads slowly can still
grow. Not seen in practice; it would need acks from the device.

### HUB-10 ⚪ The Hub image is 411 MB (M)

`libvips-tools` and what it brings are most of it. The web build also carries
4.9 MB of `flutter_soloud` files the web never loads.

---

## CI and releases

### CI-1 🟡 A docs-only push ships a release (S)

Five of 55 commits since 2026-12-01 touched only Markdown. Each ran the whole
build and published a release, which every display set to install by itself
downloads (57 MB) and restarts for. **Fix:** `paths-ignore` for `**.md`,
`docs/**` and `skills/**` in `.github/workflows/build.yml`. A push that also
changes code still runs everything.

### CI-2 ⚪ Old releases pile up (S)

105 on the page, about 450 MB each. Prune past an age or a count, never the
newest ones. The number is OWN-5.

### CI-3 ⚪ One run in five fails (S)

10 of the 54 finished among the last 60. Most came with a new feature. The
causes weren't read: list them, and see whether running just the new test file
first would have caught them.

---

## Tests

Every bug above gets a test with its fix. These are gaps on their own.

### TEST-1 🟡 The weather, ICS and photo jobs have no tests (M)

Nothing in `hub/dearth_hub/test` runs `WeatherJob`, `IcsJob`, `PhotosJob` or
`Scheduler`. BUG-3 and HUB-2, 3 and 7 all live there. Do it before them.

### TEST-2 ⚪ Journeys nobody walks (M)

Playwright covers most of the app, but not: curating photos (favorite, hide,
sources), notes, opening the reward jar, and asking for a reward and approving
it. One happy path each.

### TEST-3 ⚪ Design-system pieces without tests (S)

The toast queue, the PIN pad's lockout and the stepper (`dearth_ui`).

---

## Code

### CODE-1 ⚪ Two copies of the same helper (S)

- `_forKid` in `features/kids/kids_data.dart:94` and
  `features/calendar/kid_day.dart:102`.
- `blobSha` (`core/sync/hub_api.dart:321`) and `blobShaOf`
  (`hub/…/jobs/basic_jobs.dart:192`): one in `dearth_core`.
- Two classes named `EventDraft`, one in the app's `event_ops.dart` and one in
  `dearth_integrations`. Rename one.

### CODE-2 ⚪ `time_grid.dart` holds five things (M)

1,007 lines: the grid, dragging, the header with weather, event blocks and two
painters. Split it before PERF-6 changes it.

---

## Docs

### DOC-1 ⚪ The wiki is behind (S)

*Building from source* says Flutter 3.50.1 and Node 24; the repo needs 3.50.3
and Node 26. The wiki is its own repository, so this is a separate push.

### DOC-2 ⚪ Read SPEC against the code, section by section (M)

This review corrected what it ran into (snapshots, the API table, the media
pipeline, the test tools, the web build). §9, §10 and §13 were not checked
line by line.

---

## Features not built yet

The requirement ids point into SPEC §10. Milestones are §17's.

### Meals

- **FEAT-1 ⚪ Copy last week, and planner templates** (FR-MEAL-04, S). Used every
  week; the most wanted.
- **FEAT-2** Shopping per period, with sources and checked state
  (FR-SHOP-02…05).
- **FEAT-3** Hard filters for allergies and diets (FR-RCP-03).
- **FEAT-4** Leftovers that link to their meal (FR-MEAL-03); dragging meals in
  the planner.
- **FEAT-5** Cuisine passport, seasonal and "haven't had in a while" feeds
  (FR-RCP-04).

### Kids

- **FEAT-6** Boards (FR-KID-09/10): her real things as pictures, and a board made on
  a phone showing itself on the wall.
- **FEAT-7** Spoken prompts on the chart and routines.
- **FEAT-8** Feelings check-in (FR-KID-23), kindness hearts (16), growing garden
  (17), potty chart (18), proud wall (19).
- **FEAT-9** Adult rotation and fairness (FR-KID-05); approval notifications
  (§10.14).

### Toybox

- **FEAT-16** Insights by item ("counts to 7", "knows B"): needs results per item,
  which rounds don't record (FR-TOY-06).

### Everything else

- **FEAT-10** Edit Home's widgets (FR-HOME-03); list templates (FR-LIST-02); bin
  day (FR-HH-01).
- **FEAT-11** Home Assistant beyond the doorbell: tiles, unlock from the
  popup, who's home (FR-HA-01, 02, 05…07).
- **FEAT-12** Web Push, share targets and photo collections (FR-CMP-03,
  FR-PHO-08).
- **FEAT-13** A diagnostics page in Settings.
- **FEAT-14** The forecast for events far from home, which needs a Hub job
  (FR-CAL-19).
- **FEAT-15** The Fluent emoji set (SPEC §11.3).
- **Deferred:** the Music box (owner, 2026-10-05; SPEC §10.9, §13.7).

---

## Decisions for the owner

- **OWN-1 Keep every visited screen alive on weak displays?** Switching gets
  about three times faster for 105 MB more memory (259 → 365 MB, measured
  2026-12-08). *Recommended: keep Calendar alive as well as Home, and measure
  that alone.*
- **OWN-2 What is the weak display now?** The budgets and baseline are from a
  32-bit Android 10 frame that has left, and the same model now runs Android
  17 on 64 bits. *Recommended: keep 32-bit T1 as the target and CI's web check
  as the gate, and take a new baseline when a display is at hand.* That also
  settles the baseline waiting since 2026-12-07.
- **OWN-3 Give up on Postgres?** SQLite with nightly backups serves one
  household, and Postgres needs a second SQL dialect in the sync store.
  *Recommended: yes; trim SPEC §7.4 and the setting.*
- **OWN-4 The app is 57 MB against a 35 MB budget** (SPEC §12.1); the voice is
  30 MB of it. *Recommended: raise the budget to 65 MB.*
- **OWN-5 How many releases to keep?** *Recommended: the newest 30.*

---

## Decided against

So they aren't suggested again.

- Purging tombstones: devices keep theirs, and a long-offline outbox could
  bring a purged row back.
- Switching `DPressable`'s press feedback off inside scrollables: the press
  timeout already spares flings.
- CI `concurrency:` instead of the job that cancels older runs (owner,
  2026-10-05).
- Paid or third-party CI runners (owner, 2026-10-08).
- The Skia renderer, or a lower resolution, on the frame (owner, 2026-10-05).
- Presence wake (FR-HA-04): no presence sensor in the house (owner,
  2026-12-07).
- Photos sent by family through a per-person upload link (owner, 2026-12-07).
- An isolate for repeating events: the walk now starts near the window, and a
  hop would cost more than it saves (2026-12-09).
