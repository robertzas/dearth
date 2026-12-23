# Plan: the Toybox for a three-year-old, and a new voice

The owner's request (2026-12-22): analyze the project and make the
improvements, updates and refactors that make sense; improve the games in
general; add better games for a 3-year-old, one with **all the letters**
and one with the **numbers 1–50**; and redo the voice with the local
**Chatterbox** model in a friendly, clear voice "similar to Elmo". They
then asked to split it into several sessions.

One session per row, in order. Each one: read this file's row and its
section (not the whole repo), do it, push, get CI green, tick the row,
stop and report. Don't run two at once: they share the working tree, and a
newer push cancels the older CI run.

| # | Session | Status | Needs |
|---|---|---|---|
| 1 | The game fixes: ladder, Hundred Square, letter tiles, monster eyes | ✅ 2026-12-22 | — |
| 2 | Engineering: dependencies, Hub backpressure, two file splits, docs | ✅ 2026-12-22 | — |
| 3 | The Chatterbox voice, every clip | ✅ 2026-12-22 | — |
| 4 | Alphabet Castle (all 26 letters) | ✅ 2026-12-22 | — |
| 5 | Caterpillar Count (1–50) | ✅ 2026-12-22 | — |
| 6 | The voice again: no crackle, a slower, sing-song teacher | ✅ 2026-12-22 | — |
| 7 | Color Mixer (extra, for fun) | ✅ 2026-12-22 | — |

**Owner decisions** (2026-12-22):

- **A. How the clips ship: plain git** ("just use git"), by a block at the end
  of `.gitattributes`. Every session can push its clips; a remake of the whole
  voice adds ~30 MB to the history for good.
- **B. Which voice: "C: Sunny"**, a slow, sing-song music teacher
  (`s6/ref/sunny_1.wav`, now `tool/sounds/voice_reference.flac`), from the four of
  session 6. Before it, session 3 shipped "Teacher 2", the show host
  (`s3/ref/spark_1.wav`; the page is `~/.cache/dearth/voice-design/compare/voices.html`).

---

## Session 1: the game fixes (done, 2026-12-22)

- **The ladder forgives hints** (`nextLevel`, `kClimbWindow`; SPEC FR-TOY-04):
  up after three wins with no miss between them among the last six rounds at
  that level. A "helped" round used to end the streak.
- **Hundred Square**: a 1–50 level (10 → 20 → 50 → 100 → hidden), from 48
  months; an upright phone gets rows of five up to fifty, an upright wall
  keeps its rows of ten.
- **Letters centred on their tiles** in Letter Sounds and Hear the Sound
  (`LettersOverPicture`), the wide pairs (Ww, Mm) kept off the edges.
- **Monsters' shut eyes draw a lid line** (`monster.dart`).

**Render tool**, for the sessions below: copy
`~/.cache/dearth/toybox-audit/zz_audit_test.dart.tmpl` to
`apps/dearth_app/test/zz_audit_test.dart` (delete it before committing), then
`SHOT_OUT=… SHOT_GAMES=hear,letters SHOT_LEVELS=1,3 SHOT_SIZES=390x844 flutter
test --no-pub test/zz_audit_test.dart`. It boots once per size, so run one
process per size side by side (four sizes, four games: about 20 s). It shoots
a game at rest only: tap something in it and shoot again, since the reward and
blink states are where session 1's last bugs were.

All 59 games were looked at this way at level 1 on 1920×1080 and 390×844
(contact sheets beside the template). The rest looked sound; levels above 1
were checked only for the four games changed here.

`SUGGESTIONS.md` has uncommitted edits from before this work and is the
owner's: don't commit it without asking.

## Session 2: engineering (done, 2026-12-22)

- **Packages**: `flutter pub upgrade`, 15 of them (flutter_soloud 5.6.1,
  material_ui 1.14.0, go_router 18.2.1); the lock file is the whole change.
- **SUGGESTIONS 9**: a device still catching up has at most 5,000 changes
  waiting on the Hub (`maxBufferedOps` in `connections.dart`; SPEC §8.4.3);
  past that the Hub closes the socket (4413) and the device reconnects from
  its cursor. The socket gives no count of unsent bytes, so a slow device that
  is already live is still not bounded.
- **SUGGESTIONS 13**: `admin_routes.dart` is now one file per area
  (`admin_device_`, `admin_integration_`, `admin_photo_`, `admin_update_`,
  `oauth_routes.dart`), registered through `AdminRouter`, which runs every
  handler behind `requireAdmin`. The route sweep in `hub_test.dart` reads
  every `*_routes.dart`.
- **SUGGESTIONS 14**: the chore, routine and reward editors moved from
  `kids_section.dart` to `lib/features/kids/`.
- **SUGGESTIONS 11**: `docs/MAP.md` deleted, SPEC §11.9 marks ARB as [M5],
  PROGRESS's State heading dated.
- Left for the owner: pruning old releases (10), retiring Postgres (12).

---

## Session 3: the Chatterbox voice (done, 2026-12-22)

All 1,900 clips are spoken by Chatterbox in the voice the owner picked. How it
works is in `references/voice.md` and the docstrings of `tool/sounds/voice.py`,
`voice_model.py`, `voice_judge.py` and `voice_design.py`. What later sessions need
to know:

- **New lines**: add them in `voice.dart`, then `python3 tool/sounds/voice.py`
  makes only those, in a minute or two. Read its last lines: it lists the clips
  no take of which passed.
- **Never a lone word to the model.** voice.py handles letters, numbers, words
  and letter sounds by itself, and joins "B. Buh, buh, ball." from parts. An
  invented word or an odd exclamation may need another spelling.
- **Beats**: one to ten run up to 0.82 s, letter names up to 0.86 s (W a
  second), bigger numbers up to 1.5 s. A game that counts on a fixed beat uses
  0.85 s or more, or `afterVoice(clip)`.
- **Nobody has heard the clips but machines.** The letter sounds are the ones
  for the owner to listen to.
- **`voice.py --check`** reads the finished clips back. It found what the
  checks on single takes had missed (a cold start loses its first sound), so
  run it on every new clip. A flagged clip that was heard right is a close
  call, not a fault: "thumb" is flagged every time.
- The GPU is shared: voice.py waits when it is full. A full run takes 45
  minutes to an hour and a half.

## Session 4: Alphabet Castle (id `castle`, 🏰; done, 2026-12-22)

Built as designed below (`castle.dart` in core and app, tests in
`toybox_alphabet_test.dart` in both). What changed on the way, and what
session 5 can reuse:

- **The wall's rows are 6-7-7-6**, not 7×4: the gate sits in the middle of the
  last row, so the letters still read left to right.
- **The end** is a sunrise: rooster, flags, "Good morning, castle!".
- **X is asked by name** at level 5: it starts no word.
- **`CastleLayout`** tries each board shape and keeps the one with the biggest
  windows, and is tested by itself for size, order and overlap: do the same
  for the 10×5 and 5×10 boards.
- **`afterVoice(clip, breath:)`** takes a shorter pause for a list read in one
  go; the alphabet takes about 22 s.
- **`lookAlike(a, b)`** (`words.dart`) is now shared with Letter Monster.
- Start the render tests one after the other: four `flutter test` runs started
  together raced on the shader build and one crashed.

**Why.** Every letter on screen from the first round. Today a letter game
shows a few at a time, or the alphabet sits behind levels.

**Play.** A castle at dusk with 26 dark windows, A to Z in order. Tap one:
the light comes on, a picture looks out, and the voice says "B. Buh, buh,
ball." (`letterClip`). When all 26 glow, the voice reads the alphabet as each
window hops in turn, and flags go up.

**Ladder.** 1: light every window in any order, nothing to get wrong → 2:
"Find the letter B" among three glowing windows → 3: among six, small letters
→ 4: anywhere on the castle → 5: "Which letter does ball start with?". From
level 2 the lit windows stay lit for the visit and every letter is asked once
before any repeats, so she still finishes the alphabet.

**Fit.** 7×4 on a wall, 4×7 on an upright phone, 9×3 on a phone on its side.
Flat fills; castle and night sky in `DStillPaint`.

**New lines.** One to start ("Everyone is asleep! Tap the windows to wake them
up!") and one for the end. The rest exist.

## Session 5: Caterpillar Count (id `caterpillar`, 🐛; done, 2026-12-22)

Built as designed below (`caterpillar.dart` in core and app, tests in
`toybox_caterpillar_test.dart` in both). What changed on the way:

- **The board is the caterpillar.** The numbers wait as green apples, the next
  is ripe, and each eaten one becomes a segment where it stood.
- **From level 2 the numbers ahead are blossoms**, and the three apples lie in
  a basket: with the numbers on the board, the next one was only the next place.
- **Level 3 walks**: it counts along the row by itself and stops at a gap.
- **A level up waits for the next caterpillar.** She climbs after three rounds,
  at thirty, and "what comes next?" would have started at 31. The rounds are
  recorded at the level they were played (`finishRound(level:)`).
- **`voice.py --check` earned its keep**: the first `caterpillar_missing` kept
  the end of the "Okay!" that is cut off its front ("K. Which number…").


**Why.** Counting to fifty from the first round, one tap a number.

**Play.** A 1–50 board in rows of ten. The caterpillar eats the next number
and grows a segment carrying it, colored by its ten, so fifty looks like five
tens. A round is ten numbers and the next carries on from there: five rounds
reach fifty, and it turns into a butterfly.

**Ladder.** 1: tap the next number, which glows, as the voice counts → 2: the
next number among three apples → 3: numbers missing from a row → 4: by tens to
fifty. A wrong tap says its own number and wiggles.

**Fit.** 10×5 on a wall, 5×10 on an upright phone.

**New lines.** A start, "What number comes next?", "Which number is
missing?", "Let's count by tens!", and the butterfly. `numberClip(1…50)`
exists. Hundred Square asks her to find a number; this one counts.

## Session 6: the voice again

**The request** (owner, 2026-12-22, after hearing session 3's clips): "The new
voices sound crackly, and I really want the voice to be very similar to
Ms Rachel, much more than it sounds."

**What we do with that.** The crackle is a defect: find it and fix it. The
style is the goal: what makes that kind of teacher work for a toddler is a
manner, and a manner can be designed. **Her voice is not copied**: she is a
real person and the clips ship in a public repo (AGENTS → Toybox and its
voice), so no recording of her goes into the reference, no description names
her, and no candidate is picked for sounding like her. The owner was told so.

**Found (2026-12-22, half one of this session).** Measured as the share of
vowel frames that aren't clearly periodic ("rough vowels"; the scripts are in
`~/.cache/dearth/voice-design/s6/`, `rough.py` first):

| Stage, same eight takes | Rough vowels |
|---|---|
| Model output; also in fp32, one at a time, or with 20–40 flow steps | 4.4–4.9 % |
| + watermark | 4.9 % |
| + the 3 kHz boost of `SHAPE` alone / its compressor alone | 7.9 % / 10.3 % |
| + all of `SHAPE` | 13.0 % |
| + MP3 at 48, 64 or 96 kbps | 12.6–13.4 % |
| Only `highpass=f=120:p=2` instead of `SHAPE` | 4.8 % |

- **The crackle is `SHAPE`**: the +5 dB at 3 kHz and the fast compressor lift
  the breath and creak in this voice. The old voice had the same `SHAPE` and
  measured 5–8 % in the clips, the new one 16–21 %. Ten shipped lines made
  again from their cached parts without it: 14.5 → 5.2 %.
- **Second source, fixed**: a line that interrupts another cut it dead
  mid-word. Both players now fade it out in 15 ms (`kVoiceFade`).
- **The candidates** (`s6/voices.html`): `sing_0`, `bright_3`, `sunny_1`,
  `play_2` in `s6/ref/`, descriptions in `s6/design.py`. They speak at about
  1.5 words a second, against 2.4 for the voice shipping now.

**Made (2026-12-22, half two).** The owner picked C, `sunny_1`. What later
sessions need to know:

- `voice_reference.flac`, its `VOWELS`, `SHAPE` (a highpass and nothing else)
  and the roughness check in `score()` are in; `voice_design.py` has all four
  descriptions and runs Maya-1 in 4 bits (3 minutes for sixteen takes).
- 1,907 clips took 65 minutes with `DEARTH_VOICE_BATCH=32` (6 GB of GPU), and
  about 15 more for the read-back and new takes of 27 weak parts (`s6/retake.py`
  says each 12 to 36 times and keeps the best).
- The set runs 19 % longer. One to ten still end within 0.83 s. Ten games ended a
  round on a fixed delay that would have cut a rhyme or a letter's sound: they
  use `afterVoice(clip, atLeast:)` now. Do the same in every new game.
- `voice_model.py` caps a take's length by its words: raised from 16 to 24
  tokens a word, or this voice is cut off while it counts.

The brief it came from:

**1. The crackle, first**, since a new voice through the same pipeline would
crackle too. Known so far:

- It isn't clipping: of 250 clips, none peaks above 0.99 (the median is 0.66).
- Suspects, in the order they're cheap to test: the MP3s (48 kbps at
  22.05 kHz); `SHAPE` in voice.py (+5 dB at 3 kHz, then a 3:1 compressor with a
  5 ms attack, which lifts breath and codec noise); the reference itself
  (Maya-1 speaks through the SNAC codec, and Chatterbox copies its grain along
  with the voice); the model's own vocoder and the bfloat16 half.
- Take the same five lines through each stage and listen to them side by side:
  raw model output, shaped, encoded at 48, 64 and 96 kbps, and the reference.
- The judge checks words, not sound: give it a check for crackle, so a bad take
  is thrown out like a wrong word.

**2. The manner.** `voice_design.py` with descriptions of a warm preschool
teacher: high, much slower, sing-song with long vowels ("Hiii! Can you find…
the *duck*?"), very clear consonants, a smile in the voice, a pause before the
word that matters. Keep the energy: the owner picked "Teacher 2", the excited
show host, over two calmer teachers. It's the pace and the melody that miss. Chatterbox's `EXAGGERATION`, `CFG` and pace matter as much
as the reference. Lines may need rewriting too ("Can you find the letter B?").

**3. The pick.** Four or so candidates on a page, as in session 3, each saying
the same ten lines cleanly. Remake the clips only after the owner has chosen:
it takes an hour or more and adds ~30 MB to the history for good. Longer clips
move the beats: check the games that count at 0.85 s (AGENTS, session 3).

## Session 7: Color Mixer (id `mixer`, 🌈; done, 2026-12-22)

The owner said yes. Pour two colors into a bowl and see what they make ("Red
and yellow make... orange!"); no other game mixes colors. `mixer.dart` in core
and app, tests in `toybox_mixer_test.dart` in both; the ladder is in SPEC
Appendix B. What it adds that later games can use:

- **A mistake that teaches**: the wrong two paints still make their color, and
  the voice names it. No game needs a "wrong" where the real result will do.
- **The picture to finish** (a rainbow missing three stripes) gives free mixing
  a goal, carries over between rounds and picks what's asked next.
- **A wish must not give the answer away**: the stripe asked for is tinted,
  except at the guessing level, where the first renders showed it did.
- **`Sfx.pour`**, a run of glugs (`synth.dart`).
