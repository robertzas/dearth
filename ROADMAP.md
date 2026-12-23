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

The rest of the calendar bugs (owner, 2026-12-23), one per session, in this
order because each builds on the one before:

1. **BUG-19**: a changed day spreads to its whole series.
2. **BUG-23**: changing a series forgets its other changed days. It reuses what
   BUG-19 adds.
3. **BUG-20**: the last day of a series with an end date vanishes.
4. **BUG-21**: a series from another time zone shifts a day.
5. **BUG-22**: every-two-weeks rules with several weekdays.

After these, what comes next is the owner's call. *Recommended: FEAT-17 (Undo for
a whole series), since none of these changes can be taken back.*

---

## Bugs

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

### BUG-19 🟡 Changing a series from a changed day spreads that day to all of it (S)

*Reproduced (2026-12-23, throwaway test of a drag).* A weekly 9:00 "Swim
lesson" has one day renamed "Gala" and moved to 8:00. Drag that day to 7:00:
"This and following" names every later day "Gala", and "All events" names the
whole series "Gala" and puts it at 8:00, the dropped day too. There is no Undo
for either.

- **Where:** `moveOccurrence` in
  `apps/dearth_app/lib/features/calendar/event_sheet.dart` starts from the
  changed day's fields; `_updateSeries` in `event_ops.dart` shifts the
  series by how far the day moved from its own changed time.
- **Also** (*read*): with "All events" the changed day itself keeps its old row
  whenever the series' time stays the same, so a new length or note reaches every
  day but the one that was edited. The editor goes through the same code: a note
  added on "Gala" for all events renames them all.
- **Fix:** in `updateEventOps`, compare the day with what it was before the change,
  and put only the difference on the series as it has that day. A new day or time
  counts as one thing: the series lands where the day was dropped. A new length
  alone leaves its time. The day keeps what was its own ("Gala"), as a changed
  day of the series it goes on in; when nothing differs any more, its row goes.

### BUG-20 🟡 The last day of a series with an end date vanishes when it moves later (S)

*Reproduced (2026-12-23, throwaway test of the ops).* A weekly Monday event ends
on Monday Oct 19. Drag that last day to Tuesday: with "This and following" it is
gone, and with "All events" the series is a day short. If the end is the exact
start of the last day, as some calendars write it, an hour later is enough. There
is no Undo for either. The editor makes no end dates: they come from Google.

- **Where:** `updateEventOps` in
  `apps/dearth_app/lib/features/calendar/event_ops.dart` keeps the rule's
  `UNTIL` as it is, and the new last day is after it.
- **Fix:** let `UNTIL` reach the last day's new start: when the last instance the
  old rule makes would start after it, move it there, in the form it had (a date,
  or a UTC time). Never earlier, so a move back can't add or lose a day.

### BUG-21 🟡 Changing all of a series made in another time zone can move it a day (S)

*Reproduced (2026-12-23, throwaway test of the ops).* A Tuesday 8:00 event made
in Tokyo is on Monday evenings in Denver. Rename it there with "All events": it
is on Tuesday evenings from then on. It takes a series whose day is another one
at home.

- **Where:** `EventDraft.fields` in
  `apps/dearth_app/lib/features/calendar/event_ops.dart` writes the household's
  zone next to a rule whose weekdays are the old zone's.
- **Fix:** keep the series' `tz` when its day and time don't change, which covers a
  rename. When they do, write the household's zone and move the rule's days from
  the old zone's weekday to the new one with `RruleMove`.

### BUG-22 ⚪ A day of an every-two-weeks series moved into the next week changes the others' weeks (S)

*Reproduced (2026-12-23, throwaway test of the ops).* Every two weeks on Tuesday
and Friday, drag a Friday to the Monday after it with "This and following": the
Tuesdays go on in the weeks between. Only with several weekdays, an interval, and
a move over a Sunday night; the editor makes no such rules.

- **Where:** `RruleMove` in
  `packages/dearth_core/lib/src/calendar/recurrence.dart`.
- **Fix:** give the rule the `WKST` that keeps its days in one week, where there
  is one. Do it last: the editor can't make such a rule, so only a series from
  Google or a feed has it.

### BUG-23 🟡 Changing a series forgets its other changed days (S)

*Read (2026-12-23), not run.* One day of a weekly "Swim lesson" is renamed "Gala".
Change the series from another day: "This and following" drops every later changed
day, even when only the name or a note changes, and "All events" drops them when
the day or time does. "Gala" is a plain "Swim lesson" again, without a word and
without Undo. Deleted days are carried along since BUG-15; changed ones aren't.

- **Where:** `updateEventOps` (`EditScope.following`) and `_updateSeries` in
  `apps/dearth_app/lib/features/calendar/event_ops.dart`: the `OpKind.delete` for
  each of `exceptions`.
- **Fix:** carry a changed day to where its day goes, as BUG-19 does for the one
  being edited: it moves with the series, and keeps its own name, place and notes.
  A day whose time had been changed keeps that time.
- **To check:** the Hub sends the series to Google before its days
  (`google_job.dart:210`); try it with several changed days in one change.

---

## Speed on the displays

What was measured so far, and how, is in `docs/performance.md`.

### PERF-4 ⚪ Ten database round trips before the first frame (S)

*Read.* `main.dart` and `SessionStore.load` read keys one at a time, each a trip
to the database worker (slow on the web, AGENTS rule 11). Read them in one query.

### PERF-5 ⚪ A weak display starts at full effects, then rebuilds (S)

*Read.* `perfTierProvider` (`app/display_state.dart:176`) says t3 until Android
answers, then the whole theme changes. Remember the last tier and start with it.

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

### TEST-1 🟡 The weather and ICS jobs have almost no tests (M)

Nothing in `hub/dearth_hub/test` covers `WeatherJob` or `IcsJob` beyond a few
runs in `hub_test.dart`. HUB-7 lives there: do this before it. The photo job
has `photos_job_test.dart` since 2026-12-23, but Immich and the Google picker
aren't in it.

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
- **FEAT-17 🟡** Undo for "This and following" and "All events" (S). Moving or
  deleting offers it for one day only (`moveOccurrence` and `deleteOccurrence` in
  `features/calendar/event_sheet.dart`), and the editor's "Saved" never does. **Fix:**
  read the rows a change touches first, and let Undo write their old values back
  and delete the rows it made.
- **Deferred:** the Music box (owner, 2026-10-05; SPEC §10.9, §13.7).

---

## Decisions for the owner

- **OWN-1 Keep every visited screen alive on weak displays?** Switching gets
  about three times faster for 105 MB more memory (259 → 365 MB, measured
  2026-12-08). What is left of opening Calendar is mostly the screen around the
  days, which this would save (`docs/performance.md`). *Recommended: keep Calendar
  alive as well as Home, and measure that alone.*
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
