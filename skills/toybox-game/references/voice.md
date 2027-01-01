# The Toybox voice

The kitchen frame has no text-to-speech engine (SPEC §6), so everything the
Toybox says is a clip made offline and bundled with the app. **Chatterbox**
(Resemble AI, MIT) speaks the lines in the voice of
`tool/sounds/voice_reference.flac`: a sunny, unhurried music teacher (the
owner's pick, 2026-12-22) that Maya-1 *designed* from a written description
(`tool/sounds/voice_design.py`). It is an original voice, not a clone of a real
person, and none may be used, even if asked. You can't hear the clips you make,
so correctness comes from three things: lines written in a way the model reads
reliably, `voice_judge.py`, which checks every take by machine, and the owner
listening.

## How it fits together

1. `packages/dearth_core/lib/src/toybox/voice.dart` builds `kVoiceLines`
   (clip id → words) in `_lines()`. Games ask for clips by id through small
   functions in `voice_clips.dart`: `letterClip('B')`, `findLetterClip`,
   `letterNameClip`, `numberClip(n)`, `countClip(n)`, `colorClip`,
   `PictureWord.clip`, `creatureClip`… One-off lines are `VoiceLine`
   constants (`voice_line.dart`).
2. `packages/dearth_core/tool/voice_lines.dart` prints `kVoiceLines` as
   JSON.
3. `tool/sounds/voice.py` splits every new or changed line into parts, says
   each part several times, keeps the best take that passes, trims and levels
   the clip (−16 dBFS RMS, above the effects) and writes
   `apps/dearth_app/assets/voice/<id>.mp3` (MP3, 48 kbps, mono).
   `tool/sounds/voice_index.json` remembers a hash of each clip's parts and
   settings, so unchanged lines are kept, and clips no line needs any more
   are deleted.
4. The game calls `c.say(id)`. One voice plays at a time: a new clip stops
   the one before.

## Writing lines

- **Reuse first.** Numbers ("Three."), counting ("One, two, three."),
  letter names ("B."), "Can you find... the letter B?", letter sounds ("B. Buh, buh,
  ball."), picture words ("Zebra."), colors ("Purple!") already exist.
- **Counting things on screen: one number clip per thing.** Pop each thing
  with its own `numberClip(i)`, a beat (~1.3 s) apart. A single "One, two,
  three." clip runs ahead of the things appearing.
- **Let a line finish.** A new clip stops the one before, so a timer that
  starts the next line waits `afterVoice(clip)` (the clip's measured length
  plus a breath; `atLeast:` for a floor). Never guess a clip's length: they
  change when the voice settings change.
- **Short and warm**: one idea, 1–3 seconds, words a 3-year-old knows.
  "It's a star!" "Can you find... the letter B?"
- **A pause before the word that matters**: write "..." in front of it ("I
  want... five cookies!"). It gives a toddler time to listen for the answer.
- **Write full sentences with punctuation.** Chatterbox takes its
  intonation from it: an exclamation lifts, commas pause. voice.py turns a
  line's last full stop into an exclamation mark (a flat ending is dull for
  a toddler), except in the stories and the breathing game, which stay calm.
- **Ids are file names**: `[a-z0-9_]+`, prefixed by the game or kind
  (`creature_body_2`, `breathe_in`). Build them with `voiceSlug()` from
  words.
- **Numbers as words** for anything spoken ("Can you find... the number seven?");
  digits work but words are unambiguous.

## Parts, and why a lone word is special

Chatterbox says sentences right and lone words wrong: "B." came out as "Core",
"Y-I" and "Go!". So `voice.py` makes a line from parts:

| Part | Asked for as | Checked by |
|---|---|---|
| a letter's name, a number, a lone word | "Look! B!", "B! B! B!", cut out at the pauses | the phone recognizer ranks it over every other letter or number; Whisper writes it down |
| a letter sound (`[[ ]]`) | "Buh! Buh! Buh!", cut out | the recognizer for the consonant, formants for the vowel |
| the words before a sound ("Which letter says…") | with a "buh" after them, cut off | Whisper |
| any other line | "Okay! Four more get on!", without the "Okay!" | Whisper, the first sound, and the voice still sounding like itself |
| the stories and the breathing lines | whole: they start softly | the same |

The "Okay!" is there because a cold start loses its first sound ("Or more get
on"), and Whisper guesses past the loss: the first sound has its own check.

A line with a letter sound in it ("B. Buh, buh, ball.") is joined from its
parts, so a sound is the same everywhere and always one that passed.

Text inside `[[ ]]` is a sound spelled in espeak-style IPA: a letter sound
that no spelling gives reliably ("buh", a short "a"). `SOUNDS` in `voice.py`
says how to ask for each one, and a span with no entry stops the run. `RESPELL`
has the spans that only fixed an older voice's British words ("zebra", "one").

- **Consonants** are sound + "uh" (`[[bˈʌ]]`, `[[ʃˈʌ]]`): a bare "sss" gets a
  vowel slipped in front of it.
- **The short a** has no spelling: "Aa", "Aah" and "Ahh" all come out "ah". It
  is cut from "Laugh!".
- **A letter's name in a sentence** is just the capital: "Start at A."

Check a new line before making clips:

```bash
python3 skills/toybox-game/scripts/preview.py "Find the letter Z." "One, two, three!"
python3 skills/toybox-game/scripts/preview.py --say "Find the letter Z."   # writes the clip to /tmp/voice-preview/
python3 skills/toybox-game/scripts/preview.py --ids creature_              # every line whose id starts with creature_
```

## Making clips

```bash
python3 tool/sounds/voice.py                 # new and changed lines only
python3 tool/sounds/voice.py letter_b find_b # new takes of these clips (and all stale ones)
python3 tool/sounds/voice.py --just letter_b # ONLY the named clips
python3 tool/sounds/voice.py --doubts        # the clips with a part that never passed
python3 tool/sounds/voice.py --check         # reads every finished clip back (or name some)
```

The first run builds `~/.cache/dearth/venv-voice` from the hash-locked
`tool/sounds/voice-requirements.lock` and downloads the pinned model revisions
(~5 GB, Hugging Face cache). Package/model pins keep the voice reproducible:
bump them deliberately (regenerate with uv as the lock header says) and remake
affected clips. It needs `dart`, `uv`, `espeak-ng`, `ffmpeg` (with libmp3lame)
and an NVIDIA GPU with 4–5 GB free; when something else fills the GPU it waits.
New lines take a minute or two, mostly loading. Passed parts are kept in
`~/.cache/dearth/voice-parts`, so an interrupted run goes on where it stopped.

A clip in the list of doubts never got a take the judge believes. It may still
be fine (Whisper doesn't know "Wobblebug"): say so in the report, or reword the
line. `--all` and a new reference voice remake everything and add ~30 MB to the
repo for good: only on the owner's word.

**Check every new clip**: `voice.py --check <ids>`. It finds what the checks on
single takes miss (the end of a cut-off "Okay!" left on the front of a line).
A clip it flags that sounds right is a close call, not a fault: "thumb" is
flagged every time.

A full run is 65 minutes for 1,900 clips on an RTX 3070 with
`DEARTH_VOICE_BATCH=32` (6 GB). `voice_model.py` caps a take at 24 tokens a
word; lower, and this slow voice is cut off while it counts.

## How long clips run

- One to ten end within 0.83 s, letter names within 0.86 s (W takes a second),
  bigger numbers within 1.5 s.
- A game that counts on a fixed beat uses 0.85 s or more. Anything else waits
  with `afterVoice(clip)`: ten games once cut a rhyme or a letter's sound short
  on a guessed delay. `breath:` shortens the pause when a list is read in one
  go; the alphabet takes about 22 s.

## Don't shape the sound

`SHAPE` in `voice.py` is a plain highpass, and stays one. A 3 kHz boost and a
compressor lifted the voice's breath and creak until it crackled. Measured as
the share of vowels without a clear pitch, on the same eight takes:

| Stage | Rough vowels |
|---|---|
| The model's output | 4.4–4.9 % |
| + the boost / + the compressor | 7.9 % / 10.3 % |
| + both | 13.0 % |
| Highpass only | 4.8 % |

MP3 bitrate, bfloat16 and the watermark made no difference. Every take is now
checked for it (`roughness` in `voice_judge.py`).

## The guards

Two tests keep lines, ids and files in step; update both:

- Core, `packages/dearth_core/test/toybox_voice_test.dart`, "every clip a
  game asks for has a line, and every id is a file name": add every clip
  your game asks for to its `asked` list. It fails both ways, so a line no
  game says is an error too ("no line nothing says").
- App, `apps/dearth_app/test/toybox_voice_test.dart`, "every voice line is
  a bundled clip, and every clip is a line": fails until `voice.py` has
  made the clips, and if a clip is left over.

Widget tests check what was said with `RecordingSound.said` (clip ids in
order).

## Shipping clips

- They're in plain git, by an exception at the end of `.gitattributes` (owner,
  2026-12-22). Commit `tool/sounds/voice_index.json` and
  `voice_lengths.g.dart` with them.
- In the report, list the new clip ids for the owner to listen to on the
  frame, and say how to remake one: `python3 tool/sounds/voice.py <id>`.
