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
| 3 | The Chatterbox voice, every clip | 🟡 auditioned, tool not written | Decisions A and B |
| 4 | Alphabet Castle (all 26 letters) | ⬜ designed below | Session 3 shipped |
| 5 | Caterpillar Count (1–50) | ⬜ designed below | Session 3 shipped |
| 6 | Color Mixer (extra, for fun) | ⬜ idea only | Session 3 shipped; the owner's yes |

**Owner decisions still open** (nobody has answered these yet):

- **A. How the clips ship.** The LFS budget is spent until 2027-01-01, and a
  test fails when a voice line has no clip, so sessions 3–6 can't be pushed
  through LFS before then. Recommended: move `assets/voice/*.mp3` to plain
  git (a block at the end of `.gitattributes`, like the app icons). It costs
  about 31 MB of history per full voice remake; LFS costs a 31 MB download
  for each CI job that misses the cache. The alternative is to wait for
  January.
- **B. Which voice.** Session 3 makes new samples first (see "The
  character"). The ones in `~/.cache/dearth/voice-design/` (`ref_*.wav` the
  designed voices, `cb_<ref>_*.wav` Chatterbox speaking with them) are the
  puppet voice from before the owner asked for Ms. Rachel's tone and style.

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

## Session 3: the Chatterbox voice

**The character.** The owner's latest word (2026-12-22, after the plan was
written): "similar tone and style to miss rachel". That sets the delivery.
They had first asked for "friendly clear voice similar to elmo", and haven't
said whether the puppet sound should stay, so offer both to choose from:

- **Teacher** (lead with this one): a warm, bright woman who talks to toddlers
  the way a good preschool teacher does: slow, very clear, a big sing-song
  melody, key words stretched a little, delighted by everything.
- **Puppet**: the high, giggly fuzzy character, speaking in that same slow,
  melodic way.

Both are original voices. Copy the manner, never the person: AGENTS.md forbids
cloning a real person's voice even if asked, and the clips ship in a public
repo. So no recordings of Ms. Rachel or Elmo as a reference, and neither name
in a voice description. Maya-1 designs each voice from words and Chatterbox
speaks with it as its reference; `~/.cache/dearth/voice-design/refs.py` shows
how, with the puppet descriptions. The voice shipping today is already
described as a "warm and sunny preschool teacher", so the new one has to be
clearly livelier and more musical, or the change won't be heard.

**Slow has a limit.** Some games start the next clip on a fixed beat, and a
new clip cuts off the one before: Number Tracing counts about 1.3 s apart,
Alphabet Train reads its letters 0.75 s apart. Keep lone numbers and letter
names shorter than that, or move those games to `afterVoice(clip)`. Stretch
the prompts and the praise instead.

**What's installed.** `chatterbox-tts` 0.1.7 and its weights are in
`~/.cache/dearth/venv-voice`, beside Maya-1; `openai/whisper-small.en` is
downloaded for checking. Upstream retired Chatterbox in August 2026: MIT, no
more updates.

**Findings** (exaggeration 0.7, cfg 0.4, temperature 0.7, one seed):

- The seven references measured have a median pitch of 288–342 Hz, and
  Whisper transcribed the six it was given word for word.
- Full lines come out right: "Find the letter G.", "I want five cookies!",
  "Let's make a silly creature!".
- **Very short lines fail, and that is the main risk.** "B." was heard as
  "Y-I", "Core" and "Go!"; "Thirty-four." with `fuzzy_1` as "Erty 4";
  "B. Buh, buh, ball." with `fuzzy_1` as "yi ba ba ball". `fuzzy_4` and
  `kid_0` did best of the three tried (only "B." failed). Letter names, letter sounds and
  numbers are what these games are for. Try next: several seeds with the best
  kept; the letter in a carrier sentence, cut out; other spellings ("Bee.");
  Chatterbox Turbo or Multilingual V3.
- 1–4 s per clip on the RTX 3070, so one take of all 1,914 is roughly
  80 minutes; retries add to that.

**The work.**

1. Fix short lines first, on the 26 letter names, the letter sounds and the
   numbers 0–100. Don't start the full run before that.
2. Rewrite `tool/sounds/voice.py` for Chatterbox. Keep the index, trimming,
   levelling, `voice_lengths.g.dart` and `--just`. Keep the design step as its
   own script, and check in the chosen reference (mind decision A: `.wav` and
   `.flac` are LFS too).
3. Check every clip with Whisper and retry the bad ones. A lone letter can't
   be judged by transcription alone: score the expected letter against the
   other 25. Print what still fails for the owner to hear.
4. Give the owner two or three teacher voices and one puppet to compare, on
   the same few lines (a prompt, praise, a letter, a number), before the full
   run.
5. Include the lines sessions 4 and 5 need, but only once their games ask for
   them: a guard test fails on a line nothing says.
6. Update AGENTS.md (Toybox voice), `references/voice.md`, `SKILL.md`,
   `preview.py`, and the Maya-1 comments in `voice.dart` and `sound.dart`.

## Session 4: Alphabet Castle (id `castle`, 🏰)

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

## Session 5: Caterpillar Count (id `caterpillar`, 🐛)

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

## Session 6: Color Mixer (id `mixer`)

Pour two colors into a pot and see what they make ("Red and yellow make
orange!"). No other game mixes colors. The owner asked for "better games for
a 3 year old" but hasn't seen this idea: ask before building it.
