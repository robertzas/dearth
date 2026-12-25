---
name: toybox-game
description: >-
  How to add or rework a game in Dearth's Toybox, the games for kids aged
  2–5 that run on a family wall display, and make it genuinely great:
  pre-reader design, adaptive levels, code-drawn art, bundled voice clips
  (Chatterbox teacher voice), the game host, speed on a weak 32-bit frame,
  unit, widget, layout and end-to-end tests, docs, gate, commit and
  deploy. Use it whenever someone asks to build, finish, add, polish, fix or test a Toybox game,
  names one of the games in SPEC FR-TOY-03 / Appendix B (Dot-to-Dot,
  Frog Hop, Story Time, Who's That?…), adds voice lines
  to a game, or designs a learning game for toddlers in this repo, even if
  they don't say "Toybox" or "skill".
---

# Adding a Toybox game

The Toybox (SPEC §10.8, FR-TOY-01…08, Appendix B) is a kid surface on a wall
display. Its players are 2 to 5 years old and most can't read; the owner's
child is 3, so aim for a 3-year-old's stretch: challenging, but achievable. The
reference display is a 32-bit Android photo frame with a weak GPU. The owner's bar is
"extremely high quality": a game should feel like a polished commercial
kids' app, run smoothly on that frame, and teach something real. This skill
collects how the Toybox's games were built, including the mistakes that
cost time.

A game is six things, and every one ships together:

1. A **catalog entry** and **rules** in `packages/dearth_core` (pure Dart,
   unit-tested).
2. **Voice lines** in `dearth_core` and their **clips** in the app's
   assets (the frame has no text-to-speech).
3. A **playfield widget** in `apps/dearth_app/lib/features/toybox/games/`,
   registered by id.
4. **Tests**: core rules, widget play-throughs, a layout check at four
   screen sizes, and a Playwright journey on four viewports.
5. **Docs**: SPEC Appendix B, README, PROGRESS.
6. A green **CI run**, which publishes the release displays install.

Read `AGENTS.md` and `PROGRESS.md` first; they're short and they win if
anything here disagrees with them. Then follow the steps below.

## One game per task

Finish one game end to end (green, committed, pushed), then stop and
report. Don't start the next game in the same task, even if a plan lists
several. The owner reviews each game before the next one
starts, and a half-built second game leaves the tree red for whoever comes
next. Mark the step in PROGRESS.md's **In progress** when you start.

## Step 1: Design it before you code it

Write the design down before any code: the row in SPEC Appendix B (and
the FR-TOY-03 list) if it isn't there yet, and for yourself the decisions
below. Most games that disappoint skipped one of them.

- **The skill it teaches** and why this mechanic teaches it. The learning
  should *be* the play: in Dot-to-Dot the numbers are the path; in Letter
  Sounds tapping a letter is hearing it. A quiz bolted onto a toy teaches
  less and bores faster.
- **Overlap.** Read the catalog (`kGames` in `toybox/games.dart`, Appendix
  B). Don't build a second Counting Garden; find the gap.
- **The ladder.** 3 to 6 levels, each a real step (more items, subtler
  differences, a new mode), matching Appendix B. The host moves levels:
  three wins with no miss between them go up (a round won with a hint
  counts neither way), three misses in a row come down (FR-TOY-04). A first
  level that is one long round sets `longStart: true`: one win goes up. Free-play
  games (no right answers: painting, instruments, a creature builder) set
  `freePlay: true` and unlock a level every three visits.
- **A round.** What she sees, hears and does, start to finish, in under a
  minute. What counts as a slip, how the hint appears, and how slips map
  to `win` / `helped` / `miss` (pass `countingResult` the number of `choices`:
  between two, a slip is a miss, or guessing climbs; else `resultFor` or a
  game-specific helper; never show failure, FR-TOY-04).
- **What the voice says**: the prompt, praise words, names of things, the
  hint. Every instruction a pre-reader needs must be spoken.
- **The reward moment**, specific to this game: the picture comes alive,
  the creature dances, the frog lands. The host adds confetti and a cheer;
  the game's own payoff is what makes it memorable.
- **Ids and labels** (`tid`s) for tests, and the label text E2E will read.

Lessons from the last games built:

- **Don't let the board give the answer away.** With the numbers on it, "what
  comes next?" was only "the next place"; a tint on the stripe being asked for
  told her the color.
- **A mistake can teach by itself**: the wrong two paints still make their
  color, and the voice names it.
- **A picture to finish** (a castle's windows, a rainbow's stripes) carries over
  between rounds and gives free play a goal.
- **Move up a level at a natural break**, not mid-count, and record the round at
  the level it was played (`finishRound(level:)`).
- **Age** (`minMonths`, Appendix B's starting point) and a launcher emoji
  that Android 10 can draw (Emoji 12 or older; a core test checks).

## Step 2: Core rules (`packages/dearth_core/lib/src/toybox/`)

- Add the `GameInfo` to `kExpansionGames` in `games.dart`: `id` (short,
  lowercase: it becomes test ids, settings keys and `game_events.game`),
  title, emoji, `minMonths`, `skills`, `levels`, `freePlay`.
- Put the rules in their own file (`creature.dart`, `tracing.dart`…), exported
  from `lib/dearth_core.dart`: level → round content, slip → result, the
  data (words, pictures, labels). Pure functions taking `Random`, so tests
  are deterministic and can sweep seeds.
- Avoid repeats: rounds take a `recent`/`last` argument so the same
  picture or answer doesn't come twice in a row.
- Unit-test the ladder and the content: every level produces valid rounds
  over 200 seeds, answers are unique, near misses are near, the data has
  no gaps. Name tests after requirements: `'FR-TOY-03 Rhyme Time: …'`.

Templates: `references/anatomy.md`.

## Step 3: Voice

Every line is a clip made offline by Chatterbox (in a voice *designed* in
words, no person cloned) and bundled; games ask for clips by id. Add the id
functions in `toybox/voice_clips.dart` (or a constant in `voice_line.dart`)
and the lines in `toybox/voice.dart`, check how they read
(`scripts/preview.py`, with `--say` to hear one), run `python3
tool/sounds/voice.py` (incremental: it makes only new or changed lines),
and update the two guard tests. `[[ ]]` spans (letter sounds like "buh")
pass through the `SOUNDS` and `RESPELL` tables in `voice.py`, which fails on an
unknown span — read `references/voice.md` before writing lines. You can't
hear the clips as you work; list the new ones for the owner to listen to
on the frame.

## Step 4: The playfield (`apps/dearth_app/lib/features/toybox/games/`)

- One file per game: a `StatefulWidget` taking the `GameController`
  (`c.level`, `c.random`, `c.kid`, `c.sound()`, `c.say()`, `c.cue()`,
  `c.finishRound()`; `c.keep()` and `c.kept()` for something she made that should
  be there next time, listed in `kKeptThings`; `c.leaving` when walking out of a
  long round should count), with a `@visibleForTesting` state class and debug
  getters for tests. Register it in `games/registry.dart`; until then the
  launcher hides the catalog entry.
- Build from the shared pieces so games feel like one family: `Backdrop`,
  `PlayArea`, `PictureTile`, `Hop`, `Wiggle` (`game_widgets.dart`);
  `TopPrompt`, `PromptPill` (with a say-again button), `TileRows`,
  `SubjectCard`, `GlyphView`, `LetterPair` (`voice_widgets.dart`). Look at
  a similar game first (`references/anatomy.md` lists them by mechanic).
- If an emoji makes a poor launcher tile, paint one: `GameIcon` in
  `toybox_screen.dart` already paints Bubble Pop's and Build-a-Creature's.

### Feel: designing for 2-to-5-year-olds

- **No reading.** Pictures, numbers and letters she's learning, and the
  voice. Text labels exist for grown-ups' screen readers and for tests.
- **Every touch answers within a frame**: a sound, a hop, a wiggle. Silence
  after a tap reads as "broken" to a toddler. Answer on the finger going
  *down* (a `Listener`, or `DPressable`): a `GestureDetector` with both tap
  and pan waits up to 100 ms, and a tap that slides 18 px becomes a pan.
  In drag games, a drag that ends near where it started is the tap she
  meant (`_dragFrom`, see `shapes.dart`).
- **The voice carries every round**: the prompt ~600 ms in, a 🔊 on the
  pill, the names of what she picks (`emojiWordClip`, `numberClip`),
  praise that says why, and the prompt again after ~10 s of stillness,
  twice at most, with the hint (`RoundVoice` in `voice_widgets.dart` does this;
  `HintGlow` is a light to put behind a spot).
- **A game left alone goes quiet** (FR-TOY-09). `RoundVoice` does it; a game
  with its own idle timer asks `c.remindAgain()` before it speaks up by itself
  and stops when that says no. Music or a loop that plays on needs an end too.
- **A second tap never counts.** She taps twice, and with several fingers:
  from the right answer until the next question is asked, a tap may hop or
  make a sound but answers nothing. Don't put the next choices under her
  finger before their question.
- **Mistakes are soft.** A wrong pick plays `c.cue()`, wiggles, maybe says
  what she picked; after two slips the right answer glows (`hint`). A long
  pause shows the same hint without counting a slip. Nothing ever says
  "wrong", and there's no failure screen.
- **Big, forgiving targets.** At least ~64 logical px on a wall (scale with
  `t.scale`); hit areas larger than the art; drags snap when close and
  float back when not; a tap that hits nothing does nothing.
- **Rhythm.** Prompt ~600 ms after a round appears (let it land), praise
  on success, `finishRound()` (the host records, celebrates and moves the
  ladder), next round after ~2.5–3.5 s. Calm-down games pass `calm: true`.
- **One voice at a time.** `say()` stops the clip before it, so a fast
  tapper hears only the latest. Keep effects under the voice (volume
  0.3–0.7); the host applies the grown-ups' volume cap.
- **Variety and growth.** Random content, no immediate repeats, levels
  that change what she does, not just how many.
- **Kid surface rules** (AGENTS rule 9): no destructive actions, no links,
  no text entry, no network, no settings. Time limits and bedtime are the
  host's job.

### Look: code-drawn and consistent

Art is drawn in code (`CustomPainter`, `Path`), so the app ships no image
files and everything stays crisp at any size; emoji are fine for pictures
of things. Match the family: soft two-color `Backdrop`s, white rounded
tiles with lilac borders, painted shapes outlined in dark ink (`0xFF2B2440`)
or a darker shade of their fill, bright but not neon fills, Fredoka for
kid text. `creature.dart`
and `coloring_pictures.dart` show the drawing style; reuse their helpers
(`_blob` Catmull-Rom loops, `_poly`) rather than inventing a new look.

### Speed: the kitchen frame is the target

Joyhong JT215M (SPEC §6, Appendix A): 32-bit ARMv7, 2 GB low-RAM Android 10,
PowerVR GE8300 on the OpenGL ES fallback, a 56 Hz panel. What keeps a game
smooth there (AGENTS rule 8, SPEC §12):

- No `BackdropFilter`, `ShaderMask`, `Opacity` over large subtrees, blurs
  that animate (a `BoxShadow` whose `blurRadius` changes counts), or a
  `saveLayer` per frame. Fade by multiplying each paint's alpha instead.
- Put each independently moving region in a `RepaintBoundary`. Drive
  per-frame motion with a `ValueNotifier` that a `CustomPainter` listens
  to (`super(repaint: notifier)`), not with `setState` on the whole board.
- **Continuous motion runs on an `AmbientTicker`** (`dearth_ui`), never a
  plain `Ticker` or a repeating `AnimationController`: it mutes itself
  between ticks, so T1 draws 30 frames a second. Skipping updates inside a
  plain ticker's callback saves nothing (it still asks for every vsync,
  and every frame is rasterized in full: Number Tracing ran at 57 fps,
  every frame over budget). Motion from `dt` must use the time since the
  last *drawn* tick. Respect `policy.maxParticles`.
- **Emoji that scale, turn or flip are drawn from images.** On the frame's
  GPU, an emoji drawn as text under a changing transform is decoded and
  uploaded again every frame: twelve pulsing emoji measured 7 fps (184 ms
  raster) as text, 57 fps (6 ms) from images. `DEmoji` does this already
  (and `tint:` makes a shadow without a layer).
- **Still scenery is painted once, into an image: `DStillPaint`.** The
  frame renders with Impeller, which keeps no raster cache: everything on
  screen is drawn again on every frame anything moves, and a
  `RepaintBoundary` only saves recording it. On the frame's GPU a diagonal
  gradient over the whole screen costs ~73 ms a frame, and one filling a
  path or rounded card 30–60 ms (a vertical gradient over a plain
  rectangle costs ~5): Memory Match's table and card backs, Shape Sorter's board and pieces
  and Counting Garden's hill held those games at 43–85 ms a frame while a
  card turned or a hint ring breathed; from images, 10–19.
  `DStillPaint(painter:)` takes the same `CustomPainter` and paints it
  again only when `shouldRepaint` says so or its box changes size, so
  inputs must stay equal between rebuilds (no new lists every build).
  `shareKey:` gives many same-sized boxes one image (a deck's backs), and
  `outset:` keeps a drop shadow that falls outside the box. Anything that
  changes every frame stays a `CustomPaint`, and don't wrap moving pieces
  in `SnapshotWidget` (a fresh offscreen pass each change: Shape Sorter's
  slow frames doubled).
- Measure on the frame: `tool/perf_gate.sh <ip> --only game.<id>`
  (or `games` for all, `probes` for the technique probes) prints each
  game's frame times; it mutes the frame while it plays. Without a display
  at hand, CI's web check is what there is: say in the report that the game
  wasn't measured on one.
- Build geometry once per size and cache it: `Path.combine` and path
  metrics are slow on this CPU (Build-a-Creature caches its unioned
  outlines; a dance frame unions nothing).
- Stop tickers and cancel timers in `dispose`. Decode any image at its
  display size.

### Testability: ids and labels are a contract

- Give every element a journey touches a `tid('<game>.<thing>[.<i>]', …)`
  (AGENTS rule 10). Put the readable text on that node: a `PictureTile`
  label, or `Semantics(label: …, excludeSemantics: true)` right inside the
  `tid`.
- Make labels carry state in a parseable form: `'Letter B, heard'`,
  `'Tracing B: 2 of 3 done'`, `'Wobblesaurus, pink: a round body, googly
  eyes'`.
  Tests play from what the screen says, as a person would.
- Keep a `tid`'d control's `onTap` non-null in every state (do nothing
  instead). On the web, a node whose role changes loses its id.
- A `GestureDetector` inside a `tid` makes its own semantics node and
  swallows the id: use `excludeFromSemantics: true`, or a `Listener`.
- Expose a lasting label for "done" (`'You found it!'`, `'X traced'`). The
  celebration is gone in ~2 s, and headless E2E can be slower than that.
  For "the round was cheered", E2E uses `expectCheered(page)`: the host's
  lasting `game.cheers` count, never the `celebration` overlay.

## Step 5: Look at it before you test it

Render the game to PNGs at the four layout sizes and at its key states
(fresh round, hint showing, finished), then look at them the way a
designer would: alignment, sizes of targets, crowding on the phone,
contrast, whether a 3-year-old could tell what to do. Copy
`scripts/shots_test.dart.tmpl` to `apps/dearth_app/test/zz_shots_test.dart`
and run it (instructions at its top: `SHOT_GAME`, `SHOT_LEVELS`). Crop
with ImageMagick (`magick`, `montage`) to inspect details. Fix, re-render, repeat. **Delete the shots test
before committing.** With every test green, this step still found
Build-a-Creature's part buttons too small to read, and showed that the
phone-size layout tests had been looking at the launcher, not the game.
Run the renders one after the other: four `flutter test` runs started together
raced on the shader build, and one crashed. Shoot the reward and blink states
too, where the last bugs were. After a tap, pump in steps (nine of 100 ms, not one
of 900): one long pump draws an animated color at its first frame, and it looks missing.

## Step 6: Tests

- **Widget tests** (`apps/dearth_app/test/toybox_<family>_test.dart`),
  opened through the real Toybox with `openToyboxGame(tester, '<id>',
  level:, size:, sound: RecordingSound())`:
  - a play-through: the prompt clip is said, the right pick wins, and
    `toyboxRounds(h)` records `('<id>', level, 'win')`;
  - slips: the cue, the hint after two, the result `helped`/`miss`;
  - the voice: `sound.said` holds the expected clip ids in order;
  - `expectNoFallbackText(byId('screen.game'))` (catches unstyled text);
  - the **layout test**: add `('<id>', 1)` and `('<id>', <busiest level>)`
    to the "lays out on a W×H screen" loop, which runs 390×844, 844×390,
    1080×1920 and 1920×1080 and fails on any overflow.
- **E2E** (`e2e/tests/toybox_<family>.spec.ts`): one journey that plays a
  round from the labels on screen, on all four projects. Every game is on
  for the demo kid (Ava, 2½). Extra URL flags go in the third argument:
  Who's That? needs faces, `openToyboxGame(page, 'whosthat', 'faces=1')`
  (widget tests: `openToyboxGame(tester, 'whosthat', faces: [...])`).
- `toybox_double_tap_test.dart` and `toybox_left_alone_test.dart` go through
  every registered game at its levels by themselves: random double taps, and
  nobody there. A new game needs nothing added, but must pass both. Random taps
  hardly end a round in a game of drags or moving targets: give it a double-tap
  test of its own.
- The voice guards in both packages must pass (`references/voice.md`).

## Step 7: Docs

- `SPEC.md`: the Appendix B row (ages, skills, how it plays, ladder) and
  the FR-TOY-03 list, if not already there.
- `README.md`: add the game to the Toybox games list (emoji and title,
  catalog order). The wiki's Features page (a separate repo,
  `dearth.wiki.git`) describes each game in its Toybox paragraph: add a line there too.
- `PROGRESS.md`: clear the **In progress** marker and update **State**
  (game count) if it changed. Anything durable (a new gotcha, rule or
  technique) goes into `docs/development.md` or this skill — not into a log.

## Step 8: Verify, commit, deploy, stop

1. `python3 skills/toybox-game/scripts/check_game.py <id>`: every
   place the game must appear (catalog, registry, tests, E2E, docs,
   clips).
2. Don't run the suites or E2E locally: CI is the test runner (AGENTS
   rule 1). It runs the gate and every Toybox journey on the four
   viewports on push.
3. Commit only this game's paths, named explicitly (never `git add -A`:
   the tree may hold someone's unrelated work, like the owner's
   uncommitted notes). The voice clips are in plain git, not LFS:
   `git check-attr filter -- <clip>` says `unset`. Message: `feat(toybox):
   <Game>`, a body that says what it does and why, test counts, and the
   attribution line the session asks for.
4. Push to `main`, then watch the `build.yml` run. If a job fails, read
   it, fix, push again, and repeat until green.
5. Stop and report: what the game does, what was verified, new clips to
   listen to, anything left for the owner. The release CI published is
   what displays install; there is nothing to deploy by hand.

## Gotchas that cost hours

- **Tests that never opened the game.** A launcher tile below the fold
  can't be tapped. `openToyboxGame` now scrolls to it and fails if the
  game didn't open; keep that check in any helper you write.
- **`Hop`/`Wiggle` remount their child** (a `TweenAnimationBuilder` keyed
  on the count). Never wrap a stateful board in them.
- **Headless E2E is slow on wall sizes** (~200 ms per mouse step): assert
  lasting labels, not the celebration; drag through on-screen waypoints
  (`trace.point.N`) rather than long synthetic paths.
- **Tests deal the same rounds every time** (`kDeal` in `app_harness.dart`), so a test
  that only works for this deal passes until something shifts it. Read what the round
  asks from the state or the labels, and run a new test with `DEAL=2`, `3` and `4` too.
  Take randomness from `c.random` only.
- **The test clock is fixed** (`AppHarness` pins `now`), so time-based host
  behavior (free-play sessions recorded on leave) can't be measured in a
  widget test; cover the rule in core tests instead.
- **`expect()` inside a mocked callback** that runs during a pump throws a
  guarded-call conflict: record there, assert after.
- **"A Timer is still pending"**: end every widget test with `h.shutdown()`.
- **Emoji 13+ draws as a box on the frame.** The core guard test lists
  every emoji the Toybox shows; add new picture lists to it.
- **Riverpod in games**: don't read providers from a game; everything comes
  through `GameController`. No `DateTime.now()` (AGENTS rule 6).
- **Regenerating everything makes every clip anew** (a fresh model run
  re-reads even unchanged-sounding words), so `voice.py --all` changes
  clips the owner already approved. Remake only what you changed; the
  index does that for you.

## Reference files

- `references/anatomy.md`: file map, the `GameController` and widget
  APIs, sound effects, and code templates (core rules, game widget,
  widget test, E2E journey), with existing games grouped by mechanic.
- `references/voice.md`: voice lines, [[ ]] spans and respelling,
  pronunciation checks, making clips, the guard tests.
- `references/checklist.md`: the review checklist to run before
  committing.
- `scripts/check_game.py <id>`: checks that a game is wired in everywhere
  (catalog, registry, tests, E2E, docs, clips).
- `scripts/preview.py "line" …` or `--ids <prefix>`: shows the text the
  voice synthesizes (spans respelled); `--say` makes the clip to hear it.
- `scripts/shots_test.dart.tmpl`: the PNG render test for the visual
  review (copy it into the app's tests; delete it after).
