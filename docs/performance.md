# Performance on a weak display

What Dearth's reference display can and can't draw, how that was measured, and
what has been done about it. The budgets and gates are SPEC §12; the rules to
code by are in `AGENTS.md`; open work is in `ROADMAP.md` (PERF, WEB).

The reference (T1) is the kitchen frame: 4× Cortex-A53, 2 GB, a PowerVR GE8300
drawing through Impeller on OpenGL ES, 1080p at 56 Hz (`docs/frame.md`). It left
the desk on 2026-12-13, so later numbers come from its emulator or the web
check. Re-measure on every Flutter upgrade.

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
| `DStillPaint` | Paints a still `CustomPainter` once into an image and draws that | Its inputs must stay equal between rebuilds. The web paints it live: give a big one its own `RepaintBoundary`. `shareKey:` shares one image between same-sized boxes, and keeps it for the next time (16 MB, least recently used first out): a painter equal by value can be its own key; `outset:` keeps a drop shadow; `opacity:` fades with no layer |
| `DStillPaint(crisp: true)` | Pixel for pixel and unfiltered, so words stay sharp | Only for boxes that never scale: under a press or a flip it aliases |
| `DEmoji` | Draws each emoji once into an image at its size (LRU, 24 MB) | Text on the web, whose emoji font loads late. `tint:` makes a shadow with no layer. A painter draws the same images with `EmojiImages.paint` |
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

Earlier: 14 games' still scenery through `DStillPaint` (Memory Match raster p90
83 → 16), and the first 59 games audited one by one (2026-10-13/14).

**Not measured on a real T1 display:** parts 4–8, and the three newest games
(Alphabet Castle, Caterpillar Count, Color Mixer).

**Still over budget**, frame, Flutter 3.50.1, before part 1: build p90 opening
Calendar 310 ms, Month 251, week paging 168, the other destinations 70–125;
raster p90 navigate 38, screensaver 30, Toybox scroll 29. The gate's seeded
events don't repeat, so it doesn't see part 8.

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
  than the clock.
- **On a Linux desktop:** `tool/calendar_probe.sh` compares the calendar's frame
  builds between two builds, compiled as for a display, at the frame's size and
  tier. No web fonts and no throttling, so it is the steadier of the two for
  build work; its raster times mean nothing (software OpenGL). Since part 12 it
  counts the time the UI thread computed, not the clock: with a compile running
  beside it, the clock read 21 → 20 ms for a build with less than half the
  widgets. Its numbers don't compare with part 11's. Run it with nothing else
  going, though: beside other builds paging's ranges overlapped (part 13), and
  alone they didn't.
- **Where a frame goes:** the probe's build has the VM service. Turn the
  `profiler` flag on (`setFlag`, with `profile_period` at 100), read
  `getCpuSamples`, and keep the samples inside the heavy `Flutter.Frame` events.
  It found in one run what switching parts off had missed.
- **By hand:** `dumpsys SurfaceFlinger --latency`. HWUI's `gfxinfo` sees nothing
  under a Flutter surface; its `Pipeline=` line describes the Android window.
- Measure part by part: switch one thing off, run again, and keep an untouched
  scenario as a control. The Toybox tiles' cost wasn't where it looked.

## The renderer (owner, final 2026-10-05)

Impeller on OpenGL ES at 1080p, with no manifest flag. The deprecated Skia
opt-out measured 56.8 fps against 14 on the old Toybox grid, and lower
resolutions reached 57. Both were turned down, for the renderer's future and
for crisp photos and text. SPEC §12.2 has the escalation ladder.
