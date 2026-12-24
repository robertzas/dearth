# PROGRESS: where the build is

`AGENTS.md` is the working manual; this file is **state**: what is in
progress, what is built, and what waits on the owner. What to do next is in
`ROADMAP.md`. History is in the git log and the CI runs, and durable findings
go to `AGENTS.md`, `SPEC.md` or `docs/`, not here.

## Resume after an interruption

1. Check the latest `build.yml` run on `main`. If it failed, fix or revert that
   change and wait for green before anything new (AGENTS rule 1).
2. If **In progress** names unfinished work, that is where the last session
   stopped: resume or revert it.
3. Otherwise take the next item from `ROADMAP.md`, or the owner's request. Add a
   line under **In progress**, and remove it when it's done.

## In progress

Nothing.

## Built (2026-12-22, v0.1.184)

M1 to M3 are built and shipping (SPEC §17), except what `ROADMAP.md` lists.

| Area | What there is |
|---|---|
| Home | The five-second glance on every display class: today, what's next, the week, dinner, chores, notes, shopping |
| Calendar | Google two-way, ICS, the shared Family calendar, People and kid timeline views, quick add, drag, reminders, birthdays and holidays |
| Weather | Open-Meteo, NWS and Weather Underground merged; forecasts on outdoor events |
| Photos | Hub folders, Amazon albums, Google Photos, Immich; screensaver, night clock; each display keeps the next 200 photos for when the Hub is away |
| Meals | Search across six sources, planner, cook mode, family box, shopping lists, synced kitchen timers |
| Lists | Shared lists, two-way with Google Tasks |
| Kids | Chart with approvals, routines, First–Then and choice boards, reward jar, star bank, sticker book |
| Toybox | 62 games, all voiced and on by default; time limits, levels, insights for grown-ups |
| Doorbell | A Home Assistant ring wakes the displays and shows the camera |
| Modes | Hub, Solo (the Hub inside the app), Toybox only, demo |
| Running it | Self-updating app and Hub, nightly backups with an off-box copy and a weekly test restore, FreeKiosk bridge, device removal |

**Toolchain** (2026-12-22): Flutter 3.50.3 and Dart 3.14.3; every package at its
latest stable except test, qr and material_color_utilities, which the SDK pins.
AGP 9.4.1, Kotlin 2.4.20 and Gradle 9.6.1, the newest Flutter 3.50 knows. Node 26
for E2E.

**Not checked on a real weak display:** everything since 2026-12-07. The frame
left the desk on 2026-12-13, and CI's web check stands in for it
(`docs/performance.md`).

## Waiting on the owner

**Decisions** are in `ROADMAP.md` → Decisions for the owner.

**To do or to try:**

- **Listen to the voice in the games**, above all the letter sounds (`letter_*`,
  `sound_*`), Color Mixer (`mixer_*`) and the boards (`board_*`). The newest are the batch of
  2026-12-23: `letters_hear`, `trace_lines`, `breathe_tap`, `music_*`, `toybox_*`,
  `stories_6`, `stories_14` to `stories_21`, `farm_ask_*`, `who_thats_*`,
  `balance_ask_fewer`, `balance_build`, `balance_even`, `sizes_biggest*`,
  `sudoku_*_any`, the numbers past ten in `hop_to_*`, `tally_*` and `counting_yes_*`,
  and five foods (`word_kiwi`, `word_pepper`, `word_cherries`, `word_donut`,
  `word_cupcake`). Machines checked
  every clip; nobody has heard them all. `python3 tool/sounds/voice.py <id>`
  makes new takes of one.
- **Bring the Hub's compose file up to date** (wiki → Updating → The Hub): the new
  `compose.yml`, and `dearth_update_token` once. Until then the Hub only reports
  new releases. While there, mount a NAS folder and set
  `DEARTH_BACKUP_COPY_DIR` (wiki → Backups), and keep `dearth_key` in a password
  manager: backups don't hold it.
- **Connect Google Calendar** (wiki → Google Calendar; nothing opens to the
  internet). The live Hub still had the placeholder `DEARTH_PUBLIC_URL` on
  2026-11-30: delete it from `.env` and restart. Then try Settings → Photos → Add
  photos from Google Photos.
- **Pick the display's update policy**: Settings → Updates is still "When I tap".
- **Add the RecipeAPI.io and RapidAPI (Tasty) keys** in Settings → Recipes. Then
  record those two fixtures again from real answers
  (`packages/dearth_integrations/test/fixtures/recipeapi_search.json` and
  `tasty_list.json` follow the documented shapes).
- **Try the photo sources on the live Hub**: Amazon albums and folders are tested
  only against fixtures.

**Waiting on a date or on others:**

- **Git LFS is out of budget until 2027-01-01**: a push that adds LFS objects
  (fonts, images, sound effects) fails until then (AGENTS rule 13).
- **macOS and iOS builds are off** since 2026-12-22, when GitHub had no runners:
  the variable `SKIP_APPLE=1` leaves them out of CI and releases.
  `gh variable delete SKIP_APPLE` turns them back on.
