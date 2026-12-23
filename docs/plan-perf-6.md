# Plan: PERF-6, opening Calendar and Month

One brief per session. Each step ships on its own: the change, a test, SPEC and
docs, a row in `docs/performance.md`, then green CI. The session that ships a
step ticks it here and names the next one under "In progress" in `PROGRESS.md`.
The last one deletes PERF-6 from `ROADMAP.md` and this file, in one commit.

## Where it stands (2026-12-23)

The frame is gone, so the numbers to steer by are the heaviest frame build in
`tool/calendar_probe.sh`: the app compiled ahead of time at the frame's size and
tier, with 60 events a week, on the desktop. The frame's own (2026-12-07) are
beside them; the budget there is 7 ms.

| Step | Frame, build p90 | Desktop, median before → after step 2 | Widgets built |
|---|---:|---:|---:|
| Opening Calendar, a week not seen before | 310 ms | **41.3 → 23.2** | 3,466 → 1,079 |
| Opening it again | | **56.1 → 19.3** | the same |
| Paging a week | 168 ms | **27.6 → 14.3** | |
| Month → week | | **34.6 → 16.1** | |
| Opening Month | 251 ms | 15.9 → 13.9 (step 1: a third off) | 792 |

These are the UI thread's own ms, which the probe counts since step 2; step 1's
(11.2 → 7.8 for Month) were read off the clock and don't compare.

What the week's frame was made of before step 2, found by switching parts off
(four probes at once, so read the proportions):

- **The 74 event blocks are three quarters of its widgets** (36 each), about two
  thirds of opening (40 → 13 ms without them) and three quarters of paging
  (36 → 9).
- **The day headers** are about a quarter of what is left of opening, and two
  thirds of what is left of paging (8.9 → 3.0).
- **The rest** is the screen's own header: view switcher, chips, quick add. It is
  rebuilt on every page, though only the title changes.
- **"Visible hours first" brings little by itself.** The view opens on the hours
  that have the events: 1 block in 12 is outside them. The roadmap had it first;
  it is now step 4, for what is left.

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

### 3. Headers, and what paging rebuilds (S–M)

- **First, the web:** in step 2's CI run the web lost more on paging (1392–1733
  → 1816–1850 ms) and on opening Month (1084–1217 → 1467–1659), which step 2
  didn't touch. Not explained. Compare v0.1.194 with v0.1.195 once more on a
  quiet computer; if it holds, look for a column painted more than once in a
  page (the web lays its words out on every paint).
- `CalendarScreen` watches all of `calNavProvider`, so a page rebuilds the
  switcher, chips and quick add. Let the title and the body watch the date, and
  the rest only the view.
- Day headers (weekday, number, forecast) and the all-day lane in one painter
  each, with their targets over them.
- Month's 42 `DPressable`s are about 40 % of its remaining widgets: try one tap
  layer with a `semanticsBuilder`, and keep it only if the probe shows a gain.
- Test: paging a week rebuilds neither the switcher nor the chips (count builds).
- Done when: paging is lower than after step 2 beyond the ranges the probe prints.

### 4. Spread what is left over frames (S–M)

- Only if opening is still the heaviest switch in the probe. First frame: the
  screen's header and the empty grid, at their final size so nothing jumps. Next
  frames: the visible hours, then the rest, one column a frame.
- Paging must not flash: keep the old week until the new one's picture is ready.
- Test: after one pump the grid and headers are there; after the next few, every
  event; a tap in between adds nothing twice.
- Then close PERF-6: the frame's numbers can't be taken again, so record the
  probe's before and after for all three, and say so in `docs/performance.md`.
