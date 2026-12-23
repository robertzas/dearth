# ROADMAP

Everything worth doing next, in one list: bugs, speed, the web app, the Hub,
CI, tests, code and features. It replaced `SUGGESTIONS.md` and PROGRESS's
"Open items" on 2026-12-22, after a review of the whole tree.

**How to use it**

- Name an item by its id ("do BUG-1"). Ids are never reused or renumbered.
- One item at a time: finish it (docs, tests, green CI), then stop and report.
- A **package** (`TOY-1`…) is one item: work that shares files, sized for one
  session. Read the package, not the whole list.
- When an item is done, **delete it here** in the same commit; the git log
  keeps the history. Durable findings go to `AGENTS.md`, `SPEC.md` or `docs/`.
- New items need evidence: a file and line, a measurement, or steps to
  reproduce. Say what wasn't checked.
- 🔴 loses data or breaks a promise · 🟡 people notice it · ⚪ nice to have
- Size: **S** one small change · **M** one session · **L** several sessions,
  with a plan first
- *Reproduced*: seen happening on 2026-12-22 (a throwaway test or a local
  Hub). *Measured*: a number from that day. *Read*: follows from the code, not
  run. Line numbers are from commit `bfaae97`. The Toybox review is from
  2026-12-23, commit `af6d544`, and names functions instead.

## Next up (recommended order)

Nothing is picked: the calendar bugs of 2026-12-23 and Undo for a whole series are
done, and what comes next is the owner's call. *Recommended: BUG-26 to BUG-30 in one
session (five Toybox bugs in the same few files, found in the review of all 62 games
on 2026-12-23), then TOY-1 and TOY-2. BUG-25 (a repeat taken away on the wall stays in
Google) stands on its own.*

---

## Bugs

### BUG-8 ⚪ The Hub accepts changes to append-only tables (S)

*Read.* SPEC §8.4.4 says it rejects them. `_validate` never looks at the kind
of op, so a device could rewrite or delete a ledger entry.

- **Where:** `hub/dearth_hub/lib/src/kernel.dart`, `_validate`.
- **Fix:** for `appendOnly` tables, accept only `insertOnly` from devices.

### BUG-9 ⚪ Edits can lose to older ones after an offline restart (S)

*Read.* The clock that stamps edits starts from the wall time at each start. A
device whose clock is behind and that can't reach the Hub stamps new edits
older than its own last ones, and they don't take. The Hub has the same gap.

- **Where:** `hlcProvider` (`apps/dearth_app/lib/core/providers.dart:31`),
  `HubKernel`.
- **Fix:** start the clock from the newest stamp in the database.

### BUG-10 ⚪ On the web, a sound that failed to load once stays silent (S)

*Read.* The native player forgets a failed load and tries again; the web one
keeps the failure (`apps/dearth_app/lib/core/sound_web.dart:29`).

### BUG-11 ⚪ Discover shows the same feeds for as long as the app runs (S)

*Read.* `recipeFeedProvider` (`features/meals/meals_data.dart:246`) is never
refreshed. On a wall that stays up for weeks, "Popular this week" is from the
day it started. **Fix:** let a feed go some hours after it was last shown.

### BUG-25 🟡 "Never repeats" doesn't reach Google (S)

*Reproduced (2026-12-23, throwaway Hub test against the fake Google).* Give an event
in a Google calendar a repeat, let it sync, then take the repeat away on the wall:
Google keeps `RRULE:FREQ=WEEKLY`. *Read:* the next change made to it in Google brings
the repeat back to the wall. Undo of a repeat just added goes the same way.

- **Where:** `googleBodyFromEvent` in
  `packages/dearth_integrations/lib/src/calendar/google_calendar.dart`: it leaves
  `recurrence` out when there is no rule, and a patch keeps what it doesn't name.
- **Fix:** send it empty for an event that isn't a day of a series. Check first what
  Google takes for that, and that a series with only `RDATE`s, which the wall shows
  without a rule, keeps them.

### BUG-26 🟡 Weather Dress-Up stops for good after a double tap (S)

*Reproduced (2026-12-23, random double taps in a widget test).* At levels 2 and 3,
tapping the right thing twice within about a second moves on two parts instead of
one. `_pick` runs past the last part, `_current` throws a `RangeError`, and no round
ended in the two and a half minutes that followed: she has to leave the game.

- **Where:** `_choose` in `features/toybox/games/dressup.dart`: only `_done` guards it.
- **Fix:** ignore picks from the right one until the next part is asked for.

### BUG-27 🟡 A second tap counts again in three games (S)

*Reproduced (2026-12-23, widget tests).* Little hands tap twice, and with several
fingers.

- **Animal Farm**, levels 2–3: every further tap on the right animal is another win
  (31 extra wins in 137 seconds of random double taps), and three are a level up.
- **Bubble Pop**: three fingers on the last bubbles recorded three wins for one round.
- **Letter Creatures**: the next part's choices appear under her finger at once, so all
  six double taps also answered a question she hadn't heard (three wrong, three right
  by chance).
- **Fix:** nothing counts between the answer and the next question: `_won` in
  `farm.dart`, `_pop` in `bubbles.dart`, `_pick` in `lettercreature.dart`.
- **Test:** one "toddler" test over every game and level: tap two or three times,
  130 ms apart, on random `tid`s. No exception, and never two rounds within 1.5 s. On
  2026-12-23 it caught Animal Farm and Weather Dress-Up, and nothing else crashed or
  doubled; games that need drags or a plan (jigsaws, tracing, dice) hardly ended a
  round in it. Bubble Pop and Letter Creatures need a test each. Add the rule to the
  skill's checklist.

### BUG-28 🟡 A game left open talks on, even under the screensaver (S)

*Measured (2026-12-23, every game left untouched for six minutes in a widget test).*
Nineteen games repeat their question for as long as they are open, about every 12
seconds: Big & Little Letters, Word Builder, Hear the Sound, Sight Words, Banana
Balance, Who's That?, Weather Dress-Up, Hundred Square, Tallies, Name Zoo (20 lines a
minute: it spells the name), Who Has More?, Cookie Count, Bus Stop, Creature Count,
Snack Snap, Finger Count, Animal Race, Bead Slider, Fair Share. Freeze Dance starts
song after song and records a win for each; Music Sequencer's beat never stops. All of
it goes on under the screensaver. *Read:* the open game also uses up the day's Toybox
minutes.

- **Fix:** `GameScreenState` (`features/toybox/game_host.dart`) watches the display's
  mode: when it leaves `active`, silence and close the game, and record time only up
  to the last touch. In the nineteen games, stop after two reminders, as `RoundVoice`
  does.
- **Test:** untouched for five minutes, no game says more than its question and two
  reminders; under the screensaver, nothing.

### BUG-29 🟡 Spot the Difference asks for differences nobody can see (S)

*Measured (4,000 rounds a level).* Levels 4 and 5 may turn a picture around, and ⭐, 🌟
and 🌕 look the same turned: 9 % and 11 % of rounds hold a difference that isn't there.
🌲 and 🌳 barely change either (7 % and 10 % of their pixels).

- **Where:** `differenceRound` in `packages/dearth_core/lib/src/toybox/expansion.dart`.
- **Fix:** turn only pictures with a clear left and right; a list and a test.

### BUG-30 ⚪ Odd One Out sometimes has two right answers (S)

*Counted over every possible round.* At level 1 (color), 82 of 216 have a second odd one
by kind: apple, strawberry, tomato and a banana (the banana by color, the tomato as the
only vegetable). At level 4 (use), 57 of 1,000: bird, butterfly, plane and a fish, where
the plane is the only one that isn't an animal. She is told no for a good answer.

- **Where:** `oddOneOut` in `expansion.dart`.
- **Fix:** tag each picture's kind and draw again when another one stands out too.

---

## The Toybox, game by game

All 62 games were reviewed on 2026-12-23: rules and code read, each one rendered at its
first and top level on a wall and at its top level on a phone, random double taps at
every level, and six minutes untouched. None is broken beyond BUG-26 to BUG-30, and
most are good. Nobody watched a child play them, nothing ran on a real display, and
the clips weren't listened to.

**How the packages work.** Each package is one session. Its games share a rules file
and a test file, so a session loads one set of files and tests them once. Read only
the package you do, plus `skills/toybox-game/SKILL.md`. Do BUG-26 to BUG-30 first (one
session), then TOY-1 and TOY-2, which the others build on; the rest go in any order.
Budgets are in requests (S ≈ 20, M ≈ 50, L ≈ 100). Split a package that outgrows its
session, and delete each game's line when it's done. Files are under
`apps/dearth_app/lib/features/toybox/games/` and
`packages/dearth_core/lib/src/toybox/`. 🔊 needs a line from TOY-2. Everything here was
*read* or seen in a render unless it says *measured*.

### TOY-1 🟡 What every game shares (M, ~50 requests, after BUG-26…30)

Files: `voice_widgets.dart` (`RoundVoice`), `game_host.dart`, core `games.dart` and
`rounds.dart`.

- **Guessing climbs the ladder.** *Simulated with the real rules:* where there are two
  answers a slip is only "helped", never a miss, so 99 % of random tappers leave level
  1 within 20 rounds. It affects the first levels of Counting Garden, Patterns (1 and
  2), Rhyme Time, Letter Sounds (2), Hear the Sound and Drum Count. **Fix:** with two
  answers, a slip is a miss. Random tappers then leave about as often as with three
  answers (56 % against 54 %), and a child who is right 85 % of the time still climbs
  (98 % within ten rounds).
- **Ask again.** *Measured:* these ask once, then stay silent however long she waits: Letter
  Sounds, Rhyme Time, I Spy, both tracings, Jigsaw, Memory Match, Bubble Pop's color
  call, Magic Coloring. Move them to `RoundVoice`, with its hint.
- **A 🔊 to hear it again** is missing from Shape Sorter, Shadow Match, Jigsaw, Memory
  Match and Magic Coloring. In What Happens Next it goes silent after the first card.
- **Say the number she picked.** Counting Garden, Drum Count and Peekaboo Pals only
  play the "try again" sound; the other number games say it. The clips exist.
- **Bedtime is only written.** "The Toybox is sleeping" and "2 more minutes" are text,
  for a child who can't read. 🔊
- **Animal Race, level 4** asks for five places but scores like one question: one slip
  is "helped", two are a miss. Use `resultFor(slips, allowed: 1)`.
- *Done when* the untouched test from BUG-28 also checks that every game asks again,
  and a test runs the ladder with random taps.

### TOY-2 ⚪ New voice lines, in one batch (S, ~25 requests)

The voice tool and its guide are a big load, so make every new line at once (about 55
clips, ~0.6 MB in plain git, AGENTS rule 13). Read
`skills/toybox-game/references/voice.md`. The owner listens afterwards.

- **Openings** for games that start silent: Letter Sounds 1 ("Tap a letter, and hear its
  sound!"), Breathing Buddy ("Tap the balloon, and let's breathe!"), Xylophone & Drums
  ("Let's make music!").
- **Host:** "Two more minutes!", "The Toybox is sleeping. See you next time!"
- **Animal Farm:** "Where's the cow?" for its ten animals (SPEC Appendix B has it; the
  game only plays the sound).
- **Feed the Monster:** the words kiwi, pepper, cherries, donut and cupcake.
- **Who's That?:** "That's Daddy!" for the 16 family words, the doggy and the kitty.
- **Banana Balance:** "Which side has fewer?", "Put on bananas until it balances!", "It
  balances!"
- **Picture Sudoku:** "What goes in the empty box?", "Every row needs one of each."
- **Small to Big:** "Tap the biggest one first!"
- **Xylophone songs:** "Follow the lights!"
- **What Happens Next:** one telling for each new story in TOY-4.

### TOY-3 🟡 The first games (L, ~80 requests)

Files: `rounds.dart`; tests `toybox_games`, `toybox_puzzles`, `toybox_learning`;
`toybox.spec.ts`.

- **Bubble Pop:** when she's asked for blue, a red bubble only boings. Say "Red!" (the
  clip exists), ring the right ones in gold after two slips, as Word Pop does, and
  don't call the same color twice in a row.
- **Animal Farm:** small floating heads beside whole animals, a tenth of the screen
  high. Use the whole ones (🐄 🐖 🐎 🐕 🐈) and make them bigger; never ask for the same
  one twice running; level 2 asks by name 🔊, level 3 by sound.
- **Shape Sorter:** level 1 is always the circle and the square, level 2 adds the
  triangle, and so on: rounds differ only in order, and the oval and diamond appear
  only at the top. Draw from all eight, keeping look-alikes apart (circle and oval,
  square and diamond) until level 4.
- **Xylophone & Drums:** the parrot plays three random notes out of eight, and a wrong
  one starts it all over, with no hint. Start with two neighboring bars and light the
  next bar after two slips. Add songs she knows with the bars lighting up: Mary Had a
  Little Lamb and Old MacDonald fit the bars it has. 🔊
- **Jigsaw:** nothing helps a piece she can't place. Light its place after two slips or
  15 seconds, and don't deal the same picture twice (eight drawn ones, or photos).
- **Memory Match:** SPEC promises family faces and there are none. Use the household's
  photos when enough people have one, as Who's That? does; otherwise the animals.
- **Feed the Monster:** a wrong food gets "No, thank you!", which doesn't teach the rule.
  Name the food first 🔊. At level 4 about half the rounds have a single food to find:
  ask for two or more. Grapes don't count as round: leave them out of "round" rounds.
- **Counting Garden:** often the same number twice in a row; it stops at ten. Add no
  repeats, a count together after a slip, and a level of 11–15 in a ten-frame and some
  more, the teens the owner asked for.

### TOY-4 🟡 Picture puzzles (L, ~80 requests, after BUG-29 and BUG-30)

Files: `expansion.dart`; test `toybox_expansion`; `toybox_expansion.spec.ts`.

- **Patterns:** the growing towers of level 4 are the smallest pictures in the Toybox (70
  px on a 1080p wall): fill the width. Say the row aloud as each picture hops ("apple,
  banana, apple, banana…"; most clips exist): that is how a pattern is heard. Leave a
  gap in the middle at a new level, and don't repeat a set.
- **Odd One Out:** four small cards on an empty screen: make them half again as big.
  After a slip, hop the three that go together.
- **Shadow Match:** good. Pictures can be bigger, and a level with the shadows turned is
  the next step after six.
- **Small to Big:** every level is the same task with one more item. Alternate with
  "biggest first" 🔊 from level 3.
- **Finger Mazes:** always from the bottom left to the top right, and level 1 is six
  squares. Change the corners, and put two or three things to pick up on the way,
  counted aloud.
- **What Happens Next:** levels 2 and 3 have three stories each and can repeat at once.
  Add at least four to each 🔊, never the last one again. A chestnut grows into an
  apple tree (🌰 🌱 🌳 🍎): start from 🌱 and 🌿 instead. Say each picture as it is placed.
- **Picture Sudoku:** the same four fruits forever. Rotate sets (animals, vehicles) 🔊,
  and on a slip light the one that is already in that row or box.
- **Spot the Difference:** after BUG-29, only this: a tap that finds nothing makes a puff
  but no sound.

### TOY-5 🟡 Listening for sounds (M, ~50 requests)

Files: `words.dart`, `hear.dart`, `tracing.dart`; test `toybox_voice` (Hear the Sound is
in `toybox_letters_numbers`); `toybox_voice.spec.ts`.

- **Rhyme Time:** the choices aren't named until she taps one, and a tap is her answer. Say
  each one as it hops, before asking. The clips exist.
- **I Spy:** four to six pictures float on an empty meadow, so there is nothing to search.
  Put them in Story Time's painted scenes, more of them and partly hidden, and say why
  on a find.
- **Letter Sounds:** level 1 opens silent 🔊. Level 2 can show B beside D or O beside Q:
  use `lookAlike`, as Alphabet Castle does.
- **Hear the Sound:** the top level only ever asks sh, ch and th. Mix in level 3's pairs.
- **Letter & Name Tracing**, **Number Tracing:** the best in the set: only TOY-1.

### TOY-6 ⚪ Letters and words (L, ~80 requests)

Tests `toybox_letters_numbers`, `toybox_more`, `toybox_alphabet`, `toybox_creative`;
`toybox_letters_numbers.spec.ts`, `toybox_more.spec.ts`.

- **Alphabet Castle:** a round of level 1 is all 26 windows, so the first question comes
  after three castles, 78 windows. Go up after the first.
- **Big & Little Letters:** the top level is b, d, p and q every time, forever. Add one
  that draws from the whole alphabet with one of those pairs in it.
- **Word Pop:** the words are small in big bubbles (under a quarter of the height): nearly
  double them. Level 4 is level 3's words, only faster: mix the lists.
- **Letter Creatures:** after BUG-27, nothing. It teaches first sounds well.
- **Name Zoo:** level 1 asks for her own name every round; after the first find, ask for
  another family name every third round.
- **Who's That?:** a wrong face says nothing. "That's Daddy!" 🔊 teaches the name, and a
  tap after the round should answer too.
- **Word Builder:** good. Let level 2 ask for the middle sound too.
- **Sight Words:** good, for four and up. After the find, hop the sign's word once more.
- **Letter Monster:** good. No change.
- **Alphabet Train:** good. Give it its 🔊 from the start, not only once it has asked.

### TOY-7 ⚪ Numbers in order, more and fewer (L, ~80 requests)

Tests `toybox_letters_numbers`, `toybox_more`, `toybox_count`, `toybox_fun`,
`toybox_caterpillar`.

- **Banana Balance:** all four levels ask "which has more?", a coin toss. Use the scale:
  "fewer" from level 2, and a new top level where she adds bananas until it balances.
  🔊
- **Who Has More?:** also a coin toss until level 4. Bring the third bus to level 3.
- **Frog Hop:** on "three and two more" the frog hops to bare notes. Count the hops aloud,
  and add a level to 20.
- **Hundred Square:** from 20 straight to 50. Add 1–30 between them.
- **Tallies:** a tap while a bunny hops away is a slip, which counts against a quick child.
  Ignore it. Add numbers to 15.
- **Number Fishing:** "make five" comes with bare numerals. Put that many dots on each
  fish there.
- **Rocket Countdown:** the 🔊 always says where to start; mid-count it should say the next
  number.
- **Caterpillar Count:** its head is cut off by the left edge before the first apple (wall
  and phone): `_kFace` is narrower than the head.
- **Animal Race:** only the scoring in TOY-1.
- **Dot-to-Dot**, **Bus Stop**, **Dice Dash:** good. No change, but see TOY-10 for the dots.

### TOY-8 ⚪ Making a number (M, ~40 requests)

Tests `toybox_count`, `toybox_more`, `toybox_fun`.

- **Drum Count:** at level 3 her turn ends 1.6 seconds after a beat, and each beat is also
  spoken. Wait 2.5 (`kDrumDoneAfter`).
- **Creature Count:** the creature has no face unless eyes are asked for: a blank shape. Give
  it one, and make the two buttons bigger on a wall.
- **Finger Count:** one hand fills a third of a wall. Make it bigger, so each finger is an
  easier target.
- **Cookie Count:** the first cookie's place lies across the plate's rim. Use a tray with
  straight sides: it is a ten-frame.
- **Peekaboo Pals:** only TOY-1.
- **Snack Snap**, **Bead Slider**, **Fair Share**, **Block Tower:** good. No change.

### TOY-9 🟡 Making and pretending (L, ~100 requests)

Tests `toybox_art`, `toybox_creative`, `toybox_mixer`, `toybox_voice`;
`toybox_creative.spec.ts`.

- **Weather Dress-Up:** it uses the real forecast every round, so all day the answer is the
  same coat. Use today's weather for the first round, then pretend another day. Let
  Buddy's skin and hair vary.
- **Story Time:** SPEC has the shelf show the newest two sets, so after six visits or
  finished books her first three are gone. Keep all nine, newest first (change SPEC).
  More books when there is time.
- **Paint Studio:** her picture is gone when she leaves, though SPEC promises an art
  gallery. Keep the last few for each child and show them first. With FEAT-8's proud
  wall.
- **Build-a-Creature:** also gone. Keep her last one, and let it be the dancer in Freeze
  Dance and the first friend next time.
- **Magic Coloring:** two pictures each at levels 4 and 5, against four below. Draw three
  more for each. Every finished picture is a win, so three always move her on to smaller
  regions and nothing brings her back: count a picture she leaves unfinished as a miss.
- **Freeze Dance:** one tune at one speed. Three tunes, one slow and one fast, make the
  stop harder to guess.
- **Music Sequencer:** good. Keep her last pattern.
- **Breathing Buddy:** opens silent and waits for a tap nobody mentions 🔊.
- **Color Mixer:** good. No change.

### TOY-10 ⚪ Small screens (S, ~25 requests)

*Measured in renders at 390 × 844.* The walls are fine; on an upright phone these fall
far below the 64 px a small finger needs.

- **Dot-to-Dot**, A to Z: 21 px dots with 9 px letters. Stop at M on a phone, or let the
  paper fill the screen. On a wall they are 50 px: use the whole height.
- **Hundred Square:** 31 px squares. Show the 50 around the number.
- **Music Sequencer:** 34 px squares and most of the screen empty. Two rows of four steps.
- **Finger Mazes:** a wide maze on a tall screen, using a third of it. Turn it.

---

## Speed on the displays

What was measured so far, and how, is in `docs/performance.md`.

### PERF-4 ⚪ Ten database round trips before the first frame (S)

*Read.* `main.dart` and `SessionStore.load` read keys one at a time, each a trip
to the database worker (slow on the web, AGENTS rule 11). Read them in one query.

### PERF-5 ⚪ A weak display starts at full effects, then rebuilds (S)

*Read.* `perfTierProvider` (`app/display_state.dart:176`) says t3 until Android
answers, then the whole theme changes. Remember the last tier and start with it.

### PERF-7 ⚪ Weather and sync messages are decoded on the UI thread (S)

*Measured on a desktop:* 0.55 ms for a 9 KB report. A real 10-day report is
about 34 KB and the frame's CPU is many times slower, so expect a dropped frame
or two at each refresh. SPEC §12.7 wants large payloads in an isolate: use
`compute` past some size on native.

### PERF-8 ⚪ Memory pressure clears only one of three image caches (S)

*Read.* `didHaveMemoryPressure` (`app/app.dart:98`) leaves `DEmoji`'s 24 MB and
`DStillPaint`'s 16 MB. Clear them too, and let the emoji on screen redraw.

### PERF-9 ⚪ Per-day data is kept for as long as the app runs (S)

*Read.* The providers for meals, chores, routine runs and the kid's day are
keyed by date and never let go: one more set per day and per week paged, on a
display meant to run for 30 days. Use `autoDispose` with `keepFor`, as the
calendar windows do. `core/data/household_data.dart:79`, 113, 129;
`features/kids/kids_data.dart:63`; `features/calendar/kid_day.dart:52`.

### PERF-10 ⚪ Drawing that breaks our own rules (M)

*Read, none measured: measure before changing.*

- `Opacity` over a moving pill in `features/kids/celebration.dart:170`, and over
  emoji in `kid_widgets.dart:108` and `kid_timeline.dart:369` (give `DEmoji` an
  opacity).
- Full-screen gradient boxes behind moving games: Bubble Pop, Music, Feed the
  Monster, Shape Sorter, Word Pop and the shared `Backdrop`. Use `DStillPaint`.
- The weather chart's gradient, and the blurred text shadow on the art titles
  in `photos_screen.dart`.
- Three launcher icons still drawn live on every frame of its scroll: Who Has
  More?, Letter Monster and Word Pop (a radial gradient).

### PERF-11 ⚪ Home's agenda is rebuilt every minute (S)

*Read.* Every row is rebuilt to move the "now" line
(`features/home/agenda_card.dart:35`). Give the line its own widget.

### PERF-12 ⚪ Each finished Toybox round reads a child's whole history (M)

*Read.* The ladder query (`features/toybox/toybox_data.dart:168`) ranks every
round ever played, on every new round, and the table only grows. Not slow
today. Measure with a year of play (about 30,000 rows) before deciding.

---

## The web app

### WEB-3 🟡 The faster renderer and database are switched off (M)

*Read.* SPEC §12.10 wants skwasm and the isolation headers. CI builds without
`--wasm` and the Hub sends no COOP/COEP. Without them Chrome can't use the fast
file storage either, and the database runs on IndexedDB. Send the headers
(`credentialless`, so recipe photos from other sites still load), build with
`--wasm`, and compare with `tool/web_perf.sh`.

### WEB-4 ⚪ The splash still shows the old "D" (S)

`apps/dearth_app/web/index.html` draws a purple square with a letter; the icon
has been the family under a roof since 2026-12-07.

---

## The Hub

### HUB-1 🟡 Thirty days of weather fill the log and every backup (M)

*Estimated.* Each refresh stores a whole report as an op, about 34 KB, 144 times
a day. That is some 150 MB in the 30-day log, against a few MB of family data,
and it is copied into each of up to 22 backups. A device that was away for a
day receives every one. Check first on the real Hub:
`SELECT tbl, COUNT(*), SUM(LENGTH(op_json)) FROM op_log GROUP BY tbl`.

- **Fix:** for rows only the Hub writes (weather, integration status), keep only
  the newest op when compacting, and skip older ones when a device catches up.

### HUB-4 🟡 Downloaded pictures are never cleaned up (M)

*Read.* The clean-up skips every blob that came from a web address
(`blobs.dart:178`): all recipe pictures ever shown, and an album's photos after
the album is removed. Looking one up by its address also reads the whole table.
**Fix:** remember when a blob was last read; remove those nothing points at and
nobody has opened for 90 days; add an index on `origin` (schema version 4).

### HUB-5 🟡 Forty recipe cards start forty downloads at once (S)

*Read.* `/api/img` has no limit: each new picture is a download and up to four
`vips` processes, and two displays asking for one picture fetch it twice.
**Fix:** a queue of four, one fetch per address, and one `vipsheader` call
instead of two (`blobs.dart:151`, 162).

### HUB-6 ⚪ The admin password costs 0.6 s of CPU on every request (S)

*Measured:* 0.63 s a call on a desktop. Moving a household sends it with every
picture, so 1,000 photos add about ten minutes. Remember a checked password's
hash in memory (`api/http_utils.dart:77`).

### HUB-7 ⚪ Some ICS feeds are rewritten every six hours (S)

*Read.* A feed without `LAST-MODIFIED` that stamps the time of download looks
changed every time, so every event is written again (`basic_jobs.dart:112`).
Compare the fields before writing.

### HUB-8 ⚪ The Hub writes ops one at a time (M)

*Read.* `HubKernel.write` and `accept` run several statements per op, while
devices use `applyOpsBulk`. It matters when a household is imported, above all
into the Hub inside a wall display. `kernel.dart:48`.

### HUB-9 ⚪ A slow device that is already live isn't limited (M)

The buffer of a device catching up is capped since 2026-12-22. The socket
doesn't say how much it hasn't sent, so a live one that reads slowly can still
grow. Not seen in practice; it would need acks from the device.

### HUB-10 ⚪ The Hub image is 411 MB (M)

`libvips-tools` and what it brings are most of it. The web build also carries
4.9 MB of `flutter_soloud` files the web never loads.

---

## CI and releases

### CI-2 ⚪ Old releases pile up (S)

105 on the page, about 450 MB each. Prune past an age or a count, never the
newest ones. The number is OWN-5.

### CI-3 ⚪ One run in five fails (S)

10 of the 54 finished among the last 60. Most came with a new feature. The
causes weren't read: list them, and see whether running just the new test file
first would have caught them.

---

## Tests

Every bug above gets a test with its fix. These are gaps on their own.

### TEST-1 🟡 The weather and ICS jobs have almost no tests (M)

Nothing in `hub/dearth_hub/test` covers `WeatherJob` or `IcsJob` beyond a few
runs in `hub_test.dart`. HUB-7 lives there: do this before it. The photo job
has `photos_job_test.dart` since 2026-12-23, but Immich and the Google picker
aren't in it.

### TEST-2 ⚪ Journeys nobody walks (M)

Playwright covers most of the app, but not: curating photos (favorite, hide,
sources), notes, opening the reward jar, and asking for a reward and approving
it. One happy path each.

### TEST-3 ⚪ Design-system pieces without tests (S)

The toast queue, the PIN pad's lockout and the stepper (`dearth_ui`).

---

## Code

### CODE-1 ⚪ Two copies of the same helper (S)

- `_forKid` in `features/kids/kids_data.dart:94` and
  `features/calendar/kid_day.dart:102`.
- `blobSha` (`core/sync/hub_api.dart:321`) and `blobShaOf`
  (`hub/…/jobs/basic_jobs.dart:192`): one in `dearth_core`.
- Two classes named `EventDraft`, one in the app's `event_ops.dart` and one in
  `dearth_integrations`. Rename one.

---

## Docs

### DOC-1 ⚪ The wiki is behind (S)

*Building from source* says Flutter 3.50.1 and Node 24; the repo needs 3.50.3
and Node 26. The wiki is its own repository, so this is a separate push.

### DOC-2 ⚪ Read SPEC against the code, section by section (M)

This review corrected what it ran into (snapshots, the API table, the media
pipeline, the test tools, the web build). §9, §10 and §13 were not checked
line by line.

---

## Features not built yet

The requirement ids point into SPEC §10. Milestones are §17's.

### Meals

- **FEAT-1 ⚪ Copy last week, and planner templates** (FR-MEAL-04, S). Used every
  week; the most wanted.
- **FEAT-2** Shopping per period, with sources and checked state
  (FR-SHOP-02…05).
- **FEAT-3** Hard filters for allergies and diets (FR-RCP-03).
- **FEAT-4** Leftovers that link to their meal (FR-MEAL-03); dragging meals in
  the planner.
- **FEAT-5** Cuisine passport, seasonal and "haven't had in a while" feeds
  (FR-RCP-04).

### Kids

- **FEAT-6** Boards (FR-KID-09/10): her real things as pictures, and a board made on
  a phone showing itself on the wall.
- **FEAT-7** Spoken prompts on the chart and routines.
- **FEAT-8** Feelings check-in (FR-KID-23), kindness hearts (16), growing garden
  (17), potty chart (18), proud wall (19).
- **FEAT-9** Adult rotation and fairness (FR-KID-05); approval notifications
  (§10.14).

### Toybox

- **FEAT-16** Insights by item ("counts to 7", "knows B"): needs results per item,
  which rounds don't record (FR-TOY-06).

### Everything else

- **FEAT-10** Edit Home's widgets (FR-HOME-03); list templates (FR-LIST-02); bin
  day (FR-HH-01).
- **FEAT-11** Home Assistant beyond the doorbell: tiles, unlock from the
  popup, who's home (FR-HA-01, 02, 05…07).
- **FEAT-12** Web Push, share targets and photo collections (FR-CMP-03,
  FR-PHO-08).
- **FEAT-13** A diagnostics page in Settings.
- **FEAT-14** The forecast for events far from home, which needs a Hub job
  (FR-CAL-19).
- **FEAT-15** The Fluent emoji set (SPEC §11.3).
- **Deferred:** the Music box (owner, 2026-10-05; SPEC §10.9, §13.7).

---

## Decisions for the owner

- **OWN-1 Keep every visited screen alive on weak displays?** Switching gets
  about three times faster for 105 MB more memory (259 → 365 MB, measured
  2026-12-08). What is left of opening Calendar is mostly the screen around the
  days, which this would save (`docs/performance.md`). *Recommended: keep Calendar
  alive as well as Home, and measure that alone.*
- **OWN-2 What is the weak display now?** The budgets and baseline are from a
  32-bit Android 10 frame that has left, and the same model now runs Android
  17 on 64 bits. *Recommended: keep 32-bit T1 as the target and CI's web check
  as the gate, and take a new baseline when a display is at hand.* That also
  settles the baseline waiting since 2026-12-07.
- **OWN-3 Give up on Postgres?** SQLite with nightly backups serves one
  household, and Postgres needs a second SQL dialect in the sync store.
  *Recommended: yes; trim SPEC §7.4 and the setting.*
- **OWN-4 The app is 57 MB against a 35 MB budget** (SPEC §12.1); the voice is
  30 MB of it. *Recommended: raise the budget to 65 MB.*
- **OWN-5 How many releases to keep?** *Recommended: the newest 30.*
- **OWN-6 Sixty-two games on one shelf?** The launcher is eleven rows on a wall, and a
  child who can't read finds a game by its picture. *Recommended: the new ones, her
  favorites and a dozen others that change each day, with everything else behind a "More
  toys" tile.* You chose to have every game on (2026-10-07), so it stays until you say.

---

## Decided against

So they aren't suggested again.

- Purging tombstones: devices keep theirs, and a long-offline outbox could
  bring a purged row back.
- Switching `DPressable`'s press feedback off inside scrollables: the press
  timeout already spares flings.
- CI `concurrency:` instead of the job that cancels older runs (owner,
  2026-10-05).
- Paid or third-party CI runners (owner, 2026-10-08).
- The Skia renderer, or a lower resolution, on the frame (owner, 2026-10-05).
- Presence wake (FR-HA-04): no presence sensor in the house (owner,
  2026-12-07).
- Photos sent by family through a per-person upload link (owner, 2026-12-07).
- An isolate for repeating events: the walk now starts near the window, and a
  hop would cost more than it saves (2026-12-09).
