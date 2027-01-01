# Performance on a weak display

What Dearth's reference display can and can't draw, how that was measured, and
what has been done about it. The budgets and gates are SPEC §12; the rules to
code by come first below; open work is in `ROADMAP.md` (PERF, WEB).

The reference (T1) is the kitchen frame: 4× Cortex-A53, 2 GB, a PowerVR GE8300
drawing through Impeller on OpenGL ES, 1080p at 56 Hz (`docs/frame.md`). It left
the desk on 2026-12-13, so later numbers come from its emulator or the web
check. Re-measure on every Flutter upgrade.

## The rules to code by

Budgets (§12.1): 17.9 ms a frame (build p90 ≤ 7 ms, raster p90 ≤ 10 ms), under
1 % janky frames, none over 50 ms outside cold start. No fixed memory ceiling
(owner, 2026-10-11): what counts is growth. Each rule was measured
(below):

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
- **Nothing keyed by a date is kept for good**: `autoDispose` with `keepFor(ref)`.
- **Long JSON through `decodeOffThread`**, which leaves the UI thread past 8 KB.
- **Watch what changes, not the time**: `select` on `nowMinuteMsProvider`, and a
  small widget of its own for what does change every minute.
- **Measure, don't guess**: part by part, with an untouched scenario as control.
- **The guards are static**: `apps/dearth_app/test/performance_rules_test.dart`
  scans `apps/dearth_app/lib` and `packages/dearth_ui/lib` for banned drawing,
  layout, raw-Ticker and `Opacity`/`AnimatedOpacity` patterns (comments and
  strings stripped, audited per-rule allowlist); `tool/check_invariants.py`
  covers imports, `DateTime.now`, direct synced-table writes and banned drawing
  patterns in CI.

Tiers set the effects budget (§6.2): **T1** (RAM ≤ 3 GB or a weak Impeller-GLES
GPU) has no runtime blur, ambient motion at 30 fps, an image cache of 48 MB,
and keeps only Home and the current screen. Display classes (Wall-L / Wall-P /
Tablet / Phone) pick layout and navigation; `uiScale` comes from the diagonal
and viewing distance (§11.2). The renderer is settled: Impeller at 1080p
(owner, 2026-10-05).

## What the GPU charges for

- **Impeller keeps no raster cache.** Every frame in which anything moves
  redraws everything on screen, so costly fills are what hurt.
- **Gradients are the killer.** A full-screen corner-to-corner gradient costs
  ~73 ms a frame, a top-to-bottom one ~5 ms. Gradients inside paths, rounded
  cards and scaling radial glows are the same slow kind. Flat fills took the
  Toybox launcher's scroll from 14.4 to 45.2 fps.
- **Emoji as text under a changing transform** (a press, a pop-in, a card flip)
  is decoded and uploaded again every frame: twelve pulsing emoji ran at 7 fps
  as text and 57 from images.
- **Live text in a scrolling list** costs raster time on every frame. The
  Toybox launcher's titles and "New!" chips were most of its raster time.
- **Many small live layers add up** even when none dominates: of a recipe card's
  ~29 ms, text was ~5, emoji ~4, surface and shadow ~9.
- **A text `Shadow` with a `blurRadius` is a runtime blur**, redrawn whenever
  anything moves.
- **`SnapshotWidget` pieces are offscreen passes**, taken again whenever a piece
  lifts or remounts: they took Shape Sorter from 103 to 226 frames over 50 ms.

## What the CPU charges for

- **A controller per list item costs even at rest.** Each is a ticker that
  subscribes to its `TickerMode`, and the shell flips that on every switch.
- **Navigating builds the destination from scratch**, since T1 keeps only Home
  and the current screen (SPEC §12.6): ~2 ms of build to a kept screen, 5–15 ms
  a frame to a fresh one (emulator). Keeping every visited screen alive made
  switches ~3× faster for 105 MB more PSS (259 → 365 MB). ROADMAP OWN-1.
- **A plain `Ticker` that skips updates still asks for every vsync**, and every
  one of those frames is drawn in full.

## The tools for it

| Tool (`dearth_ui`) | What it does | Watch out for |
|---|---|---|
| `DStillPaint` | Paints a still `CustomPainter` once into an image and draws that | Its inputs must stay equal between rebuilds. The web paints it live: give a big one its own `RepaintBoundary`. `shareKey:` shares one image between same-sized boxes, and keeps it for the next time (16 MB, least recently used first out): a painter equal by value can be its own key; `outset:` keeps a drop shadow; `opacity:` fades with no layer; `columns:` paints it a few pixels wide and stretches it |
| `DStillGradient` | A top-to-bottom gradient from an image one pixel wide (4 KB, not 8 MB) | Games use it through `Backdrop`. Never corner to corner |
| `DStillPaint(crisp: true)` | Pixel for pixel and unfiltered, so words stay sharp | Only for boxes that never scale: under a press or a flip it aliases |
| `DEmoji` | Draws each emoji once into an image at its size (LRU, 24 MB) | Text on the web, whose emoji font loads late. `tint:` makes a shadow and `opacity:` a fade with no layer. A painter draws the same images with `EmojiImages.paint` |
| `AmbientTicker` | Mutes itself between ticks, so 30 fps really is 30 | Use it for all ambient motion on T1 |
| `DPressable`, `DAnimatedBox` | Make their controller on the first press or change | Do the same for any new per-item animation |

Where `t.elevation.blur` is off (T1), use a crisp offset drop instead of a blur.

## What was measured, and what it brought

The performance pass (owner, 2026-12-07). "Emulator" is an Android 10 AVD set up
like the frame; paired runs, raster in ms.

| # | Change | Date | Before → after |
|---|---|---|---|
| 0 | Flutter 3.47 → 3.50.1 (frame, total p90) | 12-07 | agenda fling 46 → 14, Paint 38 → 12, screensaver 98 → 59, Toybox scroll 67 → 55, week paging 264 → 206, month open 390 → 264. RSS +16–26 %, Paint's CPU 16 → 25 % |
| 1 | Calendar builds: cached emoji guesses and date formats, `DThemeScope`, a painted press highlight, month cells that watch nothing | 12-07 | emulator, build p90: week paging 33 → 22, month 43 → 29; opening Calendar −19 % |
| 2 | `DPressable` free at rest (60–140 per screen) | 12-08 | mounting 150: 95 → 57 ms; a switch's heaviest frame −10 %, Toybox −20 % |
| 3 | `AnimatedContainer` per row → `DAnimatedBox` | 12-08 | mounting 150: 37 → 25 ms |
| 4 | Screensaver: art painted once, crisp shadows on T1 | 12-08 | emulator raster p90 59 → 21, total p90 111 → 39, frames over 50 ms 126 → 18 |
| 5 | Each Toybox launcher tile one image | 12-08 | emulator raster p90 89 → 55, p50 65 → 21, 7 → 15 fps. The shadows were 9 % and the level dots 6 % of it |
| 6 | Photo-less recipe tiles painted once | 12-08 | emulator raster p90 66.6 → 63.4 |
| 7 | Each recipe card one image, a photo live on top | 12-08 | emulator raster p50 35–52 → 19, p90 45–77 → 26; with no cards at all it is 20/28 |
| 8 | Repeating events start their walk near the window | 12-09 | desktop: a week 4.4 → 0.37 ms, a month grid 4.2 → 0.33, a biweekly series from 2019 0.59 → 0.008 |
| 9 | A sync that found nothing new: the Hub writes no op, and providers compare values | 12-23 | five sync times and five health reports: the week's events, the countdowns and each watched setting recomputed 5 times → 0 (`calendar_m2_test.dart`) |
| 10 | New photos written 25 at a time, and the ones that left in one write | 12-23 | 60 photos added: 60 messages to every display → 3; 59 removed: 59 → 1 (`photos_job_test.dart`). Each one made a display showing photos read the whole list again |
| 11 | Month's cells and chips in one painter under 42 tap targets | 12-23 | desktop probe, heaviest frame: opening Month 11.2 → 7.8 ms (ranges 10.6–12.7 and 7.1–8.1), 2,385 → 792 widgets; opening the week and paging unchanged at 17 and 11.5. Web, semantics off: longest block about 540 → 355 ms; CI's web check (semantics on) saw no change, 1233 → 1292 ms lost over two openings |
| 12 | A week's event blocks in one painter per column, under one detector; two light widgets left per event | 12-23 | desktop probe, heaviest frame, UI thread's own time: opening a week 41 → 23 ms (ranges 35–47 and 20–24), opening one already seen 56 → 19, paging 28 → 14, Month → week 35 → 16; 3,466 → 1,079 widgets. Home, the control, 12 → 11. CI's web check (v0.1.195, three rounds each): opening Calendar 2650 → 1475 ms lost, but paging three weeks 1567 → 1817 and opening Month twice 1208 → 1467, with no overlap between the rounds. That was the web's software drawing, not the app: see Measuring |
| 13 | The day headers and the all-day lane in one painter each; every tap target on a painted picture (events, days, chips) found by one detector and named by its painter, with no widget of its own; paging builds only the title and the days | 12-23 | desktop probe, heaviest frame: paging 10.8 → 7.7 ms (ranges 9.8–12.3 and 7.2–8.2), opening a week 19 → 13, one already seen 16 → 10, Month 10.3 → 8.1, Month → week 12 → 9; the week 1,079 → 600 widgets, Month 792 → 448. Home, the control, 7.5 → 7.7. The headers and the lane alone brought paging 13.0 → 10.9 and opening nothing: a CPU profile then put a quarter of the frame in the three widgets each event still had, 7 % in semantics nobody had turned on, and 6 % in asking the system for its time zone (`HouseholdTime.wall`). CI's web check saw no change over five rounds each: opening Calendar 2233 → 2283 ms lost, paging 1508 → 1408, Month 1058 → 1050 |
| 14 | The time grid is built over frames: opening shows the days and the empty hours at their final size, then the all-day lane, then a column a frame; paging gets the next days ready behind the old ones, three parts a frame, and swaps them in one | 12-23 | desktop probe, heaviest frame: paging 16.0 → 5.7 ms (ranges 11.6–25.7 and 3.8–10.5), Month → week 19 → 7, opening a week 30 → 16, one already seen 20 → 15. The controls stood still: Home 14.3 → 14.1, Month 17.3 → 17.3. All frames of a step together grew: paging 17 → 26, opening 37 → 48. Other work ran on the computer, so every number is about twice part 13's; over four runs the new build's share of the old was 0.33–0.41 for paging, 0.30–0.37 for Month → week, 0.54–0.72 for opening and 0.63–0.76 for coming back. The settled screens match the old ones to the pixel. CI's web check, which still builds it in one frame, saw no change over three rounds each: opening Calendar 1817 → 1683 ms lost, paging 942 → 1000, Month 700 → 683 |
| 15 | Startup reads its keys in one query, and starts at the performance tier of last time | 12-25 | a paired device's reads before the first frame 11 → 3; a weak display's tier goes t1, not t3 → t1 with the whole theme rebuilt (`device_start_test.dart`). Time not measured |
| 16 | A Toybox level reads a few rounds of each game through an index, instead of ranking every round ever played | 12-25 | SQLite alone on a desktop, 30,000 rounds: 35 → 0.8 ms after each round, 3,720 → 492 rows brought to the UI thread. The same day: a minute on Home builds the now-line and no agenda row, a day nobody shows is let go after two minutes, and weather and sync messages over 8 KB are decoded in an isolate (`kept_data_test.dart`; time not measured) |
| 17 | Game backdrops from an image one pixel wide, the hourly weather chart one image, a celebration that fades with no layer, the last three launcher icons painted into their tiles, no blurred shadow on the art titles | 12-25 | emulator, raster p50, one pair beside other jobs (untouched control 31 → 40): Weather 68 → 42. Photos 34 → 38 and a celebration 81 → 86 are 15–20 % less against the control, but the Kids screen, hardly touched, moved as much the other way: noise. Bubble Pop, Feed the Monster: no difference seen. The launcher's scroll has no after. Software rendering doesn't show the frame's price for a gradient |

Earlier: 14 games' still scenery through `DStillPaint` (Memory Match raster p90
83 → 16), and the first 59 games audited one by one (2026-10-13/14).

**Not measured on a real T1 display:** parts 4–8, and the three newest games
(Alphabet Castle, Caterpillar Count, Color Mixer).

**Still over budget** when it was last on a desk, frame, Flutter 3.50.1, before
part 1: build p90 of the other destinations 70–125 ms; raster p90 navigate 38,
screensaver 30, Toybox scroll 29. The gate's seeded events don't repeat, so it
doesn't see part 8.

### Opening Calendar and Month (PERF-6, parts 11–14, closed 2026-12-23)

The frame's own numbers are from 2026-12-07, before all of it, and **can't be
taken again**: it is gone. What stands in for them is the heaviest frame in
`tool/calendar_probe.sh`, in ms of the UI thread. Only the two numbers of a pair
come from one run, so multiply the steps, don't subtract across them.

| | Frame, build p90 | Month painted | Blocks painted | Headers and targets painted | Spread over frames |
|---|---:|---:|---:|---:|---:|
| Opening Calendar, a week not seen before | 310 | – | 41.3 → 23.2 | 18.6 → 13.4 | 30.1 → 16.4 |
| Opening it again | | – | 56.1 → 19.3 | 16.2 → 10.3 | 20.1 → 15.2 |
| Paging a week | 168 | – | 27.6 → 14.3 | 10.8 → 7.7 | 16.0 → 5.7 |
| Month → week | | – | 34.6 → 16.1 | 12.3 → 9.4 | 19.0 → 7.1 |
| Opening Month | 251 | 11.2 → 7.8 | 15.9 → 13.9 | 10.3 → 8.1 | 17.3 → 17.3 |
| Home, the control | | | 12 → 11 | 7.5 → 7.7 | 14.3 → 14.1 |

(The last pair is from a busy computer: only its ratio counts.) Multiplied, the
heaviest frame of opening Calendar is down to about a fifth, of paging to an
eighth and of opening Month to a half. On the frame that would be some 70, 22 and
120 ms: an estimate, and still over the budget of 7.

Worth knowing before touching it again:

- **Spreading isn't free.** Each extra frame costs its own pass over the screen
  and a wait of 18 ms: over all its frames, paging went from 17 to 26 ms and
  opening from 37 to 48. So a column a frame only while something is on its way in
  anyway, and three parts a frame behind a screen that stands still: one a frame
  there nearly doubled paging's work (12.5 → 23.6 ms) and took ten frames to show
  the week.
- **What is left of opening is the screen around the days** (the switcher, the
  chips, quick add), as heavy as Home's own first frame. Keeping Calendar alive
  would save it: ROADMAP OWN-1.
- **"Visible hours first" brings little**: the view opens on the hours that have
  the events, and 1 block in 12 is outside them.
- **On the web half of the first visit is text layout and the emoji font
  arriving**, which a display doesn't pay, so CI's check times the second visit.
  It paints live what a display shows as an image, so a painter needs its own
  `RepaintBoundary`: without one Month laid out its words again on every frame of
  the view switcher's animation. CI's check guards a release; judge build work by
  the probe.

**The baseline** (`tool/perf/baseline-JT215M-H01.json`) is from 2026-10-09. The
3.50.1 run beat its frame times and failed on memory and Paint's CPU; whether to
accept it is ROADMAP OWN-2.

## Measuring

- **On a display:** `tool/perf_gate.sh <ip>` (15–20 min, unattended, ends in a
  report; `--only <scenario>`, `game.<id>`, `probes`). SPEC §12.9 says what it
  does to a paired display. Ask the owner first: it is a household device.
- **On the web:** `tool/web_perf.sh`, which CI runs on every push against the
  last release: the frame's layout, no GPU, two cores, 4× slower main thread.
  It sees Dart and Flutter work, not the frame's fill costs. A miss on the
  Meals scroll alone can be a lucky baseline: rerun once. A new emoji on screen
  makes the web fetch another part of its emoji font and lay the words out again
  (paging lost 2 s or 6 s with one build), so show it before measuring. Most of
  its lost time is Chrome drawing in software: paging a week costs the page
  ~70 ms of CPU and the drawing process ~750 (v0.1.194 and v0.1.195 alike), and
  opening Month swung 570–1180 in either direction between runs. So a small
  change there says little about the app. CDP's `SystemInfo.getProcessInfo`
  gives both processes' CPU time, which other jobs on the computer move less
  than the clock. WebAssembly and skwasm (v0.1.239) against JavaScript and CanvasKit:
  start 6.4 → 4.1 s, five screen switches 9.0 → 6.1 s, Calendar scroll 1.5 → 0.9 s
  lost, nothing slower. The heap figure fell from 48 to 18 MB because it leaves out
  WebAssembly's own memory. "Start to Home" stops when the screen is up, not when its data
  is. It opens the app on 127.0.0.1; a Hub on a plain `http://` address gets a
  heavier skwasm, which Chrome shows with `--host-resolver-rules="MAP dearth.test
  127.0.0.1"` and `http://dearth.test:<port>`. Run one check at a time: four at once, on cores of
  their own, swung the same build's start from 4.6 to 15.7 s.
- **On a Linux desktop:** `tool/calendar_probe.sh` compares the calendar's frame
  builds between two builds, compiled as for a display, at the frame's size and
  tier. No web fonts and no throttling, so it is the steadier of the two for
  build work; its raster times mean nothing (software OpenGL). Since part 12 it
  counts the time the UI thread computed, not the clock, so its numbers don't
  compare with part 11's. Since part 14 it also adds up each step's frames, and
  a step ends when the app wants no more of them: a fixed wait cut a page short
  when the renderer was slow. Run it with nothing else going: beside a render
  job every number was up to 1.5 times higher, and two pairs of probes at once
  read one and the same build as 15.5 and 11.3 ms.
- **Where a frame goes:** the probe's build has the VM service. Turn the
  `profiler` flag on (`setFlag`, with `profile_period` at 100), read
  `getCpuSamples`, and keep the samples inside the heavy `Flutter.Frame` events.
  It found in one run what switching parts off had missed.
- **On the frame's emulator:** the profile build of `integration_test/perf_test.dart`
  with `debug.dearth.perf_only` set (at most 91 characters): `still.<game>`,
  `still./weather` and `celebration` hold one screen in motion; `still.paint` is a
  control. With SwiftShader the emulator (37.1.11) segfaults every few minutes: take
  before and after in turn and keep what each run got. With `-gpu host` it doesn't
  crash, but a frame is 1 ms or a whole vsync and says nothing.
- **By hand:** `dumpsys SurfaceFlinger --latency`. HWUI's `gfxinfo` sees nothing
  under a Flutter surface; its `Pipeline=` line describes the Android window.
- Measure part by part: switch one thing off, run again, and keep an untouched
  scenario as a control. The Toybox tiles' cost wasn't where it looked.

## The renderer (owner, final 2026-10-05)

Impeller on OpenGL ES at 1080p, with no manifest flag. The deprecated Skia
opt-out measured 56.8 fps against 14 on the old Toybox grid, and lower
resolutions reached 57. Both were turned down, for the renderer's future and
for crisp photos and text. SPEC §12.2 has the escalation ladder.
