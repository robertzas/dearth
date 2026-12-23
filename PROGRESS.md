# PROGRESS — where the build is & how to resume

`AGENTS.md` is the working manual (rules, commands, environment,
conventions, gotchas) — read it first; this file is **state**: what's
built, what's open, and how to pick up after an interrupted session.
Any session that starts work updates this file when a step starts and
finishes. Build history lives in `git log` and the CI runs; durable
findings belong in `AGENTS.md`/`SPEC.md`, not here.

## Resume after an interruption

1. Check the latest `build.yml` run on `main` (CI is the test runner;
   AGENTS golden rule 1). If it failed, fix or revert the failing change
   and wait for green before any new work. Never stack work on a red tree.
2. Read **In progress** below: if a line describes unfinished work, that
   is where the last session died — resume it (or revert it) first.
3. Otherwise pick from **Open items** (or the owner's next request),
   add a line under **In progress**, and remove it when done, folding
   anything durable into `AGENTS.md`/`SPEC.md`/`SUGGESTIONS.md`.

## In progress

- **The Toybox for a three-year-old, and a new voice** (owner, 2026-12-22), split into sessions: `skills/toybox-game/plans/three-year-old-2026-12.md` has the status table, designs and findings. All seven sessions are done.

## State (2026-12-22)

- **First–Then and choice boards** (FR-KID-09/10, 2026-12-22): two tiles beside a kid's routines make a board of two or three big pictures in a few taps, on the spot and without a PIN; it opens full screen, the voice reads it out (33 new clips, `board_*`), and it stays on top of her page for the day. Stored as a routine that never comes due plus its run, so nothing changed in the schema and an older Hub or display is fine. Not built: photos as pictures (her real pajamas), and showing a board on the wall by itself when a phone makes it.
- **Color Mixer** (FR-TOY-03, 2026-12-22): the 62nd Toybox game, what two colors make. She pours two paints into a bowl, the voice names what they make, a chameleon turns that color and a missing stripe of a rainbow is painted; later the voice asks for a color, white joins for pink and light blue, and she guesses before the spoon stirs. 18 new clips (`mixer_*`) and a pouring sound. Not measured on a T1 display (the frame is gone).
- **Caterpillar Count** (FR-TOY-03, 2026-12-22): the 61st Toybox game, counting from one to fifty from the first round. A caterpillar eats the numbers in order and grows a segment for each, colored by its ten; ten numbers are a round, five rounds reach fifty, and it turns into a butterfly. Later she picks the next number from three apples, fills in missing ones, and counts by tens. Five new clips (`caterpillar_*`). Not measured on a T1 display (the frame is gone).
- **Alphabet Castle** (FR-TOY-03, 2026-12-22): the 60th Toybox game, with every letter on screen from the first round. She wakes a castle's 26 windows; later the voice asks for a letter, and lit windows stay lit, so each castle ends with the whole alphabet read aloud and a sunrise. Two new clips (`castle_start`, `castle_done`). Not measured on a T1 display (the frame is gone).
- **A new voice for the Toybox** (FR-TOY-03, 2026-12-22, twice): all 1,907 clips are spoken by Chatterbox as a sunny, unhurried music teacher, the owner's pick of four, designed from words and cloned from nobody. The first version crackled: a filter in `voice.py` lifted the voice's breath and creak. It is gone, and every take is now checked for creak (vowels without a clear pitch: 2.2 % on average, 16–21 % before). Prompts pause before the word that matters ("Can you find... the letter B?"). One to ten still fit the 0.85 s beat of Peekaboo Pals, Drum Count, Dice Dash and Bus Stop; ten games now wait for the closing line to end before the next round, and a line that interrupts another fades it out.
- **A device that falls behind can't fill the Hub's memory** (SPEC §8.4.3, 2026-12-22): changes made while a device catches up wait in a buffer of 5,000 ops at most; past that the Hub closes the socket (4413) and the device reconnects and goes on from its cursor.
- **A gentler ladder, and numbers to fifty** (FR-TOY-04, 2026-12-22): a round won with a hint no longer ends the climb in any game (three wins with no miss between them, among the last six rounds at a level); Hundred Square has a 1–50 level (10 → 20 → 50 → 100 → hidden) and starts at 4+; letters sit in the middle of their tiles in Letter Sounds and Hear the Sound; the monsters' shut eyes show a lid.
- **Tracing covers every letter and numbers to twenty** (FR-TOY-03, 2026-12-18; owner: the letter tracing didn't show every letter, and no game reached double digits for their 3-year-old): Letter & Name Tracing climbs lines and curves → straight capitals → every capital → small letters → every letter with her name first and every fourth round, and deals every letter of a level before any repeats (it used to stop at 15 straight capitals, then trace only her name); Number Tracing goes 1–5 → 0–9 → 10–15 → 11–20, two-digit numbers traced digit by digit and counted as a full ten-frame plus the rest. Both start at 3+ (36 months). Teens elsewhere: Dot-to-Dot (level 3), Rocket Countdown (3), Bead Slider (3), Number Fishing (2), Who Has More? (2), Hundred Square (2).
- **Web perf check in CI** (SPEC §12.9, 2026-12-14): the frame is off the desk for good, so every push's web build is measured against the previous release in a frame-like, throttled Chrome (`tool/web_perf.sh`, the `web-perf` job; the release waits for it), and displays that install by themselves take the newest release instead of only `Frame-tested:` ones (§15.3).
- **Install the web app** (FR-CMP-01, 2026-12-13): Settings → Screen & sound → Install Dearth on the web: Chromium's install dialog (index.html keeps `beforeinstallprompt`), or per-browser steps (Edge, Safari Add to Dock / Home Screen, Firefox can't on computers); on a plain http:// address it says installs need HTTPS. The manifest has a stable `id` and `scope`.
- **Pairing that explains itself** (SPEC §9.2, 2026-12-12): the Hub's own web app puts the admin password first when pairing; an empty password no longer reaches the Hub as "Pair this device first"; a device whose token the Hub refuses (removed, or a Hub set up again) shows one "isn't paired anymore" screen with Pair again (Hub, name and role kept) instead of every Hub button failing; the Hub's 401 messages say what to do.
- **Toybox insights** (FR-TOY-06, 2026-12-09): Settings → Toybox shows each kid's last seven days (time a day, rounds, games and levels), the skills behind them with what's mastered (three wins at a game's top level), and the games not tried yet. Item-level skills ("counts to 7") would need per-item results: not built.
- **Doorbell pop-up** (FR-HA-03, 2026-12-09): the Hub's first piece of Home Assistant. One WebSocket (address + long-lived token in the vault), rings from chosen doorbell entities or a `dearth_doorbell` event, the camera from `camera_proxy` snapshots, Dismiss on every display. Settings → Home Assistant. Tiles, unlock, presence and the rest of FR-HA wait.
- **App icon** (owner's pick, 2026-12-07): a family of three under one roof on the app's cream, flat fills; `tool/icons/dearth_icon.svg` → `tool/icons/make_icons.sh` for every platform.
- **Google Photos** (FR-PHO-04): Settings → Photos → Add photos from Google Photos signs in for the Photos Picker permission when needed and shows the picker as a QR code (2026-11-30).
- **Flutter 3.50.3 / Dart 3.14.3**, every pub/npm dependency at its latest stable (test, qr and material_color_utilities stay where the Flutter SDK pins them; pub packages last upgraded 2026-12-22), AGP 9.4.1 (the newest Flutter 3.50 knows) / Kotlin 2.4.20 / Gradle 9.6.1 (AGP 9.4 needs 9.6; Kotlin 2.5 and Gradle 9.9 are past what Flutter 3.50 knows), Node 26 LTS for E2E (2026-12-13).
- CI green; the frame is on **v0.1.126** (it installs GitHub releases
  itself; the owner triggers updates in Settings → Updates).
- **M1–M3 built and shipping** — Home, Calendar (Google two-way + ICS +
  People + kid timeline + reminders + the Family calendar offer),
  Weather, Photos & screensaver, Settings (grouped, searchable), Meals
  (aggregated search, planner, cook mode, family box, synced kitchen
  timers), Lists (Google Tasks sync), Kids (chart, celebrations,
  approvals — approve or send back "Not yet" — routines, reward jar,
  star bank, stickers), Solo and Toybox-only modes, the Android platform
  channel (brightness, night, screen off, clock check), FreeKiosk bridge,
  device removal, GitHub self-updates for app and Hub, HeliBoard + emoji
  working on the frame.
- **62 Toybox games**, all voiced (Chatterbox), the first 59 audited for frame
  speed (2026-10-13/14); every game is on by default.
- **Deferred**: the Music box (owner, 2026-10-05) — its requirements
  stand in SPEC §10.9/§13.7 for when it comes back.

## Open items

**Features not yet built** (milestone tags in SPEC §10):

- Meals: planner templates / copy last week (FR-MEAL-04), leftovers
  links (FR-MEAL-03), per-period shopping view with sources and checked
  state (FR-SHOP-02..05), allergen/diet hard filters (FR-RCP-03),
  cuisine passport / seasonal / "haven't had in a while" feeds
  (FR-RCP-04), drag-to-move in the planner.
- Kids: voice prompts / TTS playback, photos on boards (FR-KID-10),
  kindness hearts (FR-KID-16), growing garden
  (FR-KID-17), potty chart (FR-KID-18), proud wall (FR-KID-19), feelings
  check-in (FR-KID-23), adult rotation / fairness (FR-KID-05), approval
  notifications (§10.14).
- Photos: verify against real Amazon / folder sources on a live Hub.
- Settings: diagnostics page. Web Push / share targets / collections
  (FR-PHO-08, FR-CMP-03) where still tagged [M2]+.

**Engineering follow-ups**:

- Postgres backend (`DEARTH_DB_URL`): `SyncStore` needs dialect-aware
  SQL (`?` vs `$n` placeholders) first (SPEC §7.4).
- Slim the Hub image (411 MB).
- Weather on events for far-away locations needs a Hub job (geocode +
  forecast; FR-CAL-19 note).
- Fluent Emoji pre-rasterized set / `vector_graphics` (SPEC §11.3): the
  web still fetches Noto Color Emoji at runtime.
- Everything in `SUGGESTIONS.md` (perf, CI release retention, missing
  widget/E2E tests).

**Standing perf misses on the frame** (known, not regressions; the gate
re-measures each release). On Flutter 3.50.1 (2026-12-07, before the
calendar build fixes): build p90 opening the calendar 310 ms, month open
251 ms, week paging 168 ms, the other destinations 70–125 ms; raster p90
Toybox scroll 29 ms, screensaver crossfade 30 ms, navigate 38 ms. The
performance pass (SUGGESTIONS) is working through these; its first
part (calendar builds, 2026-12-07) cut week paging and month build time
by about a quarter on the frame emulator; the second (2026-12-08) made
`DPressable`, in every row, chip, cell and tile, cheap at rest (no
controller, transform or paint object until pressed: mounting 150 is
40 % faster), which every destination's first frame pays; the third (2026-12-08)
did the same for the `AnimatedContainer` in chips, segmented controls,
rail and bar items, list rows and Settings' sections (`DAnimatedBox`:
mounting 150 is 31 % faster); the fourth (2026-12-08) made the screensaver's
crossfade cheap: art scenes paint once into images that fade by
alpha, and on T1 the overlay text drops a crisp shadow instead of a blurred
one (raster p90 59 → 21 ms on the frame emulator); the fifth (2026-12-08)
paints each Toybox launcher tile (hue, icon, title, level dots, "New!")
once into one image, drawn unfiltered so its words stay sharp (raster p90
89 → 55 ms, p50 65 → 21 on the frame emulator; the frame was unreachable,
so the gate there re-measures it); the sixth (2026-12-08) paints the recipe
cards' photo-less tiles once (their corner-to-corner gradient was filled on
every frame of a scroll) and gives the gate a `meals_scroll` scenario: on
the frame emulator, offline so every card shows the tile, raster p90 66.6 →
63.4 ms (three runs each, −5 %); the seventh (2026-12-08) paints each recipe
card whole (surface, shadow, tile, emoji and words) into one image, a photo
live on top: the Meals scroll's raster p50 35–52 → 19 ms, p90 45–77 → 26 on
the frame emulator, offline (the floor with no cards at all is 20/28; the
frame was unreachable, so the gate there re-measures it); the eighth (2026-12-09)
starts each recurring series' walk near the window instead of at its first
instance (the rrule package skips ahead only for INTERVAL=1 rules without
COUNT): on a desktop VM, a week of a household with seven old repeating series
4.4 → 0.37 ms, a biweekly series from 2019 0.59 → 0.008 ms; countdowns expand
only each series' next instance. The gate's seeded events don't repeat, so it
doesn't see this.

## Waiting on the owner

- **macOS and iOS builds are off for now** (owner, 2026-12-22: GitHub had no macOS runners): the repository variable `SKIP_APPLE=1` leaves the macOS and iOS apps and the macOS Hub out of CI and the releases. `gh variable delete SKIP_APPLE` turns them back on.
- **Git LFS budget is spent until 2027-01-01** (2026-12-07): pushes that add LFS objects (mp3 clips, fonts, images) fail until then. The app icons moved to plain git so the new icon could ship.
- **Decide on the Flutter 3.50.1 perf baseline**: the gate ran on the frame on 2026-12-07 (built from 5270110). Frame times beat the 2026-10-09 baseline in every scenario that moves, but RSS grew 16–26 % in each (PSS at the end 188 MB against 267) and Paint's CPU 16 → 25 %, so it fails. `tool/perf_gate.sh 10.0.1.148 --update-baseline` accepts it (the standing misses below are its numbers) whenever the frame is at hand again. Then try Settings → Photos → Add photos from Google Photos once Google is connected.
- **Listen to the new voice in the games**, the letter sounds above all
  (`letter_*`, `sound_*`), Color Mixer's `mixer_*` and the boards' `board_*`:
  machines checked every clip. `python3 tool/sounds/voice.py <id>` makes new takes of one.
- **Pick the frame's update policy**: Settings → Updates is still "When
  I tap"; Nightly or When idle now take the newest release, which passed
  CI's web perf check (2026-12-14: no more Frame-tested gating).
- **Bring the Hub's compose up to date** (wiki → Updating → The Hub:
  the new `compose.yml` + `dearth_update_token` once) — until then the
  Hub only reports new releases. While there, **give the backups a home
  off the Hub's disk**: mount a NAS folder and set
  `DEARTH_BACKUP_COPY_DIR` (wiki → Backups, 2026-12-07); Settings →
  Hub → Backups then shows the copy. Keep `dearth_key` in a password
  manager: the backups don't carry it.
- **Connect Google Calendar** by following the wiki's Google Calendar page
  (no internet exposure). The live Hub still reports the placeholder
  `DEARTH_PUBLIC_URL=https://dearth.example.com` (2026-11-30): delete it
  from `.env` and restart (Hubs after 2026-11-30 ignore it anyway).
- **Add the RecipeAPI.io and RapidAPI (Tasty) keys** in Settings →
  Recipes, then re-record those two fixtures from real responses
  (`packages/dearth_integrations/test/fixtures/recipeapi_search.json`,
  `tasty_list.json` follow the documented shapes).
