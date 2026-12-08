# SUGGESTIONS

The owner's backlog of verified improvements. Items 1–14 are in the
recommended order (owner, 2026-12-07; the icon and the performance pass
put first the same day); after them, the open items from the
full-tree review of 2026-10-11 (cleaned up on 2026-10-14) are grouped by
area. Fixed or disproven items are removed (the git log has what was done,
and durable findings live in `AGENTS.md`). 🔴 high · 🟡 medium · ⚪ low.

## Recommended order (2026-12-07)

Done from this order (2026-12-07): displays that install by themselves
take only frame-tested releases (SPEC §15.3), and nightly backups with
weeklies, an off-box copy and a weekly test restore (SPEC §8.7).

1. 🟡 **The app icon looks generic: rework it to be more expressive**
   (owner, 2026-12-07) — `tool/icons/dearth_icon.svg` is a diagonal indigo
   gradient (`#7B78F6 → #4646BE`) behind a geometric white "D", a
   radial-gradient sun and an 8 %-white hill: the stock "gradient + letter"
   mark that reads as machine-made and says nothing about a family's
   kitchen wall. **Fix:** sketch 3–4 directions that carry the product
   (the shared glance at the day, the family, the warmth of the frame on
   the wall), with a hand-drawn character over primitives; flat fills and
   a silhouette that still reads at 48 px on a launcher, inside Android's
   adaptive mask and as a favicon. Render each at real sizes beside
   neighbouring apps for the owner to pick, then regenerate every platform
   through `tool/icons/make_icons.sh` (one SVG source stays the rule).

2. 🟡 **A performance pass wherever it is possible and meaningful** (owner,
   2026-12-07) — the frame baseline (`tool/perf/baseline-JT215M-H01.json`,
   2026-10-09) misses the 17.9 ms budget almost everywhere that moves:
   navigate 5.5 fps (build p90 98 ms, worst 481 ms), agenda fling 6.7 fps
   (raster p90 26 ms), week paging 2.5 fps (build p90 216 ms), month open
   build p90 369 ms, Toybox launcher scroll 13.4 fps (raster p90 42 ms),
   screensaver crossfade raster p90 51 ms, Paint 40 fps; Bubbles alone
   holds 56 fps. **Fix:** run the perf gate on the current Flutter (it
   waits on the owner anyway), then take scenarios in order of what the
   family sees most (navigate, Home, agenda, screensaver, Toybox
   launcher): profile each on the emulator or the frame, fix what moves its
   p90, re-gate, update the baseline. Already scoped parts: recurrence
   off the UI isolate (item 4, after item 3's tests) and the recipe
   cards' gradients (item 12). Other suspects to check while there: 20
   files under `apps/dearth_app/lib` still build gradients (most Toybox
   scenery is already behind `DStillPaint`; the weather chart, art pack
   and Toybox launcher are not yet checked), and `Opacity` animating the
   kids' celebration (`kids/celebration.dart`).

3. 🟡 **TimeGrid, MonthView and AgendaView have no widget tests** — lane
   partitioning (`peopleColumns`), drag/resize math, day rollover on drop,
   and month/agenda windowing are the riskiest UI with no direct tests.
   Do this before item 4, so the rework has a net.

4. 🟡 **Recurrence is expanded on the UI isolate, per view** — the cause
   behind the standing calendar perf misses on the frame (week paging
   build p90 ~216 ms, month open ~370 ms). Two known parts:
   - `packages/dearth_core/lib/src/calendar/recurrence.dart`: the rrule
     package's fast-forward only applies to `interval == 1 && count == null
     && frequency ≤ daily`, so a biweekly event walks years of occurrences
     per expansion (the shared rule cache from 2026-10-11 saves parsing,
     not this).
   - `apps/dearth_app/lib/core/data/calendar.dart`: countdowns expand over
     a 400-day horizon (`today.addDays(400)`) and keep only the first
     in-window occurrence; Home's notes card depends on it.

   **Fix:** expand occurrences once per data change, off the UI isolate
   (a background isolate, or a Hub-maintained occurrence cache), keyed by
   row version and window; every view reads a ready window. For interval
   rules, seed iteration near the window by stepping whole periods;
   countdowns expand lazily until the first occurrence. Re-measure with
   the perf gate.

5. 🟡 **No randomized sync-convergence test** — SPEC §18 names
   "property-based convergence tests" as the mitigation for lost or
   duplicated data, but `packages/dearth_core/test` has none (its only
   randomness is in Toybox tests). **Fix:** a seeded fuzzer: N replicas
   apply random ops (field writes, deletes, append-only inserts,
   `stableId` rows) in random orders and partitions, then must reach
   identical tables. Cheap, and it guards the riskiest code.

6. 🟡 **Doorbell pop-up (FR-HA-03)** — an HA doorbell event wakes the
   displays and shows the camera (snapshot refresh 2 fps on T1, MJPEG on
   T2+) with Dismiss and quick actions (unlock needs grown-up mode,
   FR-HA-02). Nothing of Home Assistant exists yet, so it brings the
   minimum of FR-HA-01 / SPEC §13.8 with it: URL + long-lived token on the
   Hub, the one HA WebSocket (`subscribe_events` for the doorbell
   trigger), `camera_proxy` snapshots resized by the Hub and sent over an
   ephemeral channel (§8.6). Presence wake (FR-HA-04) is out: the house
   has no presence sensor.

7. 🟡 **Toybox insights for grown-ups (FR-TOY-06)** — `game_events`
   already records every round and the level ladder: a read-only
   grown-up page with what was played this week, levels reached, and games
   not yet tried. Also gives real data for choosing future games.

8. 🟡 **First–Then and choice boards (FR-KID-09/10)** — the most useful
   Kids item for a 2.5-year-old; builds on routines and the bundled voice.

9. ⚪ **Planner: copy last week / templates (FR-MEAL-04)** — small, used
   weekly, the most-wanted Meals item.

10. 🟡 **WebSocket fan-out has no backpressure** —
    `hub/dearth_hub/lib/src/connections.dart`: `DeviceSession.send` is
    fire-and-forget and a catching-up session's `_buffer` grows without
    bound. (Oversize pushes are refused now, and the 25 s ping closes dead
    sockets.) **Fix:** bound per-session buffered bytes and close on
    overflow; the device re-bootstraps.

11. ⚪ **Old releases pile up** (a release per push is by design: it feeds
    the frame's updates; 70 on the page as of 2026-12-07). A retention
    step pruning releases older than N weeks would keep the page usable —
    never the newest frame-tested release (SPEC §15.3).

12. 🟡 **Recipe cards fill with a corner-to-corner gradient each**
    (`apps/dearth_app/lib/shared/recipe_visual.dart`) — the slow kind of
    fill on the frame (AGENTS → Performance: ~73 ms/frame full screen),
    paid on every frame while Meals scrolls. **Fix:** flat fill, or paint
    once through `DStillPaint`. A few minutes' work.

13. ⚪ **Docs drifted from the tree:**
    - `docs/MAP.md` (cdeaf0f) describes another tree: it lists
      `recursive-improve.md` and `.claude/hooks/guard_read.py` (neither
      exists) and AGENTS.md at ~100 lines (432) and PROGRESS.md under 50
      (105). Regenerate it from this tree or delete it.
    - SPEC §11.9 says "All strings externalized (ARB)"; there are no ARB
      files. Mark it as the M5 i18n goal, or start externalizing before
      more screens land.
    - PROGRESS's "State (2026-10-15)" heading sits over lines from
      2026-11-30.

14. ⚪ **Retire the Postgres backend follow-up** (PROGRESS → Engineering
    follow-ups, SPEC §7.4) — dialect-aware `SyncStore` SQL is real work,
    and one household's Hub is well served by SQLite plus its nightly
    backups. If agreed, move it to "Decided against" and trim §7.4.

## Structure (maintenance, your call)

15. ⚪ **`admin_routes.dart` (601 LOC) mixes pairing/devices, updates,
    backup, secrets, ICS and photo-source checks, both OAuth flows and
    webhooks.** Split into device/oauth/photo/update route files behind one
    `requireAdmin` wrapper.

16. ⚪ **`kids_section.dart` (853 LOC) holds four inline sheet editors.** Move
    them beside `kids_ops.dart`, as calendar's `event_ops.dart` does.

## UI

17. ⚪ **With the frame's keyboard up, the shell's rail is short enough
    that the Toys label touches the Timers icon.** Found 2026-10-15, not
    changed.

## Testing

18. ⚪ **`dearth_ui` widget tests**: the toast queue, PIN-pad lockout,
    segmented and stepper controls.

19. 🟡 **E2E journeys for surfaces without one**: photo management
    (FR-PHO-01..09: favorite, hide, sources), notes, rewards and the reward
    jar, shopping list consolidation. All reachable in demo mode; one
    happy-path journey each to start. (Weather and the screensaver have
    theirs.)

## Decided against (so they aren't suggested again)

- Purging tombstones: devices keep theirs, and a long-offline outbox could
  bring a purged row back.
- Switching `DPressable` press feedback off inside scrollables: the press
  timeout already spares flings.
- CI `concurrency:` instead of the supersede job: the owner chose the job
  (2026-10-05).
- Presence wake (FR-HA-04): no presence sensor in the house (owner,
  2026-12-07).
- Photos sent by family through a per-person upload link on the Hub
  (owner, 2026-12-07).
