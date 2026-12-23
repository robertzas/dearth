# Plan: PERF-6, opening Calendar and Month

One brief per session. Each step ships on its own: the change, a test, SPEC and
docs, a row in `docs/performance.md`, then green CI. The session that ships a
step ticks it here and names the next one under "In progress" in `PROGRESS.md`.
The last one deletes PERF-6 from `ROADMAP.md` and this file, in one commit.

## Where it stands (2026-12-23)

The frame is gone, so the numbers to steer by are the heaviest frame build in
`tool/calendar_probe.sh`: the app compiled ahead of time at the frame's size and
tier, with 60 events a week, on the desktop. The frame's own (2026-12-07) are
beside them; the budget there is 7 ms. Only numbers of one run compare, so each
step has its own pair.

| Step | Frame, build p90 | Step 2 | Step 3 | Widgets built |
|---|---:|---:|---:|---:|
| Opening Calendar, a week not seen before | 310 ms | 41.3 → 23.2 | **18.6 → 13.4** | 3,466 → 1,079 → 600 |
| Opening it again | | 56.1 → 19.3 | **16.2 → 10.3** | the same |
| Paging a week | 168 ms | 27.6 → 14.3 | **10.8 → 7.7** | |
| Month → week | | 34.6 → 16.1 | **12.3 → 9.4** | |
| Opening Month | 251 ms | 15.9 → 13.9 (step 1: a third off) | **10.3 → 8.1** | 792 → 448 |
| Home, the control | | 12 → 11 | 7.5 → 7.7 | |

Milliseconds of the UI thread's own time, which the probe counts since step 2.

What paging's heaviest frame was made of before step 3's second half, from a CPU
profile (`docs/performance.md`, Measuring, says how):

- **36 % painted the pictures** (event blocks 25, all-day lane 4, headers 3),
  most of it laying out words. That is what step 4 can spread.
- **About a quarter** built and laid out the three widgets each event still had
  (gone), 7 % of it for semantics that a display never turns on.
- **6 %** asked the system for its time zone, twice an event (gone).
- **"Visible hours first" brings little by itself.** The view opens on the hours
  that have the events: 1 block in 12 is outside them.

On the web, half of the first visit is text layout and the emoji font arriving,
which a display doesn't pay. CI's check times the second visit for that reason.

**CI's web check guards, it doesn't prove.** Step 1's gain didn't show there
(Month 1233 → 1292 ms lost), and opening Calendar read 2533 → 1292 with no change
to it. The web lays the painted words out in the frame, and the check runs with
semantics on, which a display has off. Judge a step by the probe.

## Rules for every step

- Keep every test id, label and gesture: `event.block.<id>`,
  `event.weather.<id>`, `event.allday.<id>`, `cal.dayhead.<date>`,
  `cal.month.<date>` (AGENTS rule 10).
- Compare pictures before and after, on the web (`SHOTS=1 tool/web_perf.sh`) and
  in the probe's native build. The web paints live what a display shows as an
  image, so a painter needs its own `RepaintBoundary`: without one Month laid
  out all its words again on every frame of the view switcher's animation.
- Measure with `tool/calendar_probe.sh OLD NEW`. The steps a change doesn't touch
  are the control.
- Don't keep Calendar alive on T1: that is OWN-1, the owner's to decide.

## Steps

### ✅ 1. Measure, and paint Month (2026-12-23)

`tool/calendar_probe.sh`, three new metrics in CI's web check (opening Calendar,
opening Month, paging three weeks), and the month's cells and chips in one
painter (`MonthFace`) under 42 tap targets.

### ✅ 2. Event blocks in one painter (2026-12-23)

`time_grid.dart` split into six files, then a column's blocks in one painter
(`BlocksFace`) over the hours that have any. With a detector per event over the
picture the week was still 1,500 widgets, and those targets cost about as much
as the painter; so the column has one detector that finds the block, and an event
is a `Positioned` and a `Semantics` (plus a `MouseRegion` where there is a mouse,
as in the probe). The pictures are kept by what they show, so "opening it again"
lays out no words.

Opening and paging a week never seen are at 56 and 52 % of the old build, just
short of the half this step aimed for; coming back is at 34 %. Making and drawing
the 74 blocks is down to 4–5 ms (a stopwatch, in another run); most of the rest
is step 3's.

Found on the way: events for several people never had their striped edge
(FR-CAL-11), whose boxes were 0 px wide. Fixed, in the agenda too.

### ✅ 3. Headers, and what paging rebuilds (2026-12-23)

The day headers and the all-day lane are one painter each, and paging builds only
the title and the days. That alone left opening where it was, so a CPU profile
came next: the event blocks' own targets cost more than the headers had. Now
`PaintedTargets` (`views/painted.dart`) serves the blocks, headers, lane and
Month: one detector over a picture, and a painter that names each target for
screen readers. Month's 42 `DPressable`s went the same way, for a fifth of its
frame. The People view's avatar headers are still widgets.

**The web question:** nothing to fix. In CPU time v0.1.194 and v0.1.195 page
alike (70 ms in the page and 730 against 760 drawing), v0.1.195 lays out fewer
texts a page (53 against 63), and Month differs in both directions between runs.
CI read Chrome's software drawing on a busy runner.

### 4. Spread what is left over frames (S–M)

- Opening is still the heaviest switch in the probe (13.4 ms). First frame: the
  screen's header and the empty grid, at their final size so nothing jumps. Next
  frames: the visible hours, then the rest, one column a frame.
- Paging must not flash: keep the old week until the new one's picture is ready.
- Test: after one pump the grid and headers are there; after the next few, every
  event; a tap in between adds nothing twice.
- Then close PERF-6: the frame's numbers can't be taken again, so record the
  probe's before and after for all three, and say so in `docs/performance.md`.
