#!/usr/bin/env python3
"""Shows (and with --say, speaks) how the Toybox voice will say lines.

tool/sounds/voice.py splits a line into parts and asks Chatterbox for each in
the way that works (its docstring says why). This prints those parts; --say
makes the clip in /tmp/voice-preview/<name>.mp3, with what Whisper heard, and
leaves the app's clips alone.

    python3 skills/toybox-game/scripts/preview.py "Find the letter Z." "One, two, three!"
    python3 skills/toybox-game/scripts/preview.py --ids creature_    # every voice line whose id starts with creature_
    python3 skills/toybox-game/scripts/preview.py --say "B. [[bˈʌ]], [[bˈʌ]], ball."

A [[ ]] span that voice.py doesn't know stops here with its name: add it to
SOUNDS (a letter sound) or RESPELL (a word) there.

Needs the voice venv: `python3 tool/sounds/voice.py` builds it.
"""
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tool/sounds"))
import voice  # noqa: E402


def main() -> int:
    args = [a for a in sys.argv[1:] if a != "--say"]
    say = "--say" in sys.argv
    if not args or args[0] in ("-h", "--help"):
        print(__doc__.strip())
        return 0 if args else 2
    if args[0] == "--ids":
        if len(args) != 2:
            print("usage: preview.py --ids <prefix>", file=sys.stderr)
            return 2
        items = [(k, v) for k, v in sorted(voice.voice_lines().items()) if k.startswith(args[1])]
        if not items:
            print(f"No voice line's id starts with {args[1]!r}.", file=sys.stderr)
            return 1
    else:
        items = [(f"line{i}", a) for i, a in enumerate(args)]
    plan = {name: voice.bright(name, voice.parts_of(line)) for name, line in items}
    for name, line in items:
        print(f"{name}: {line}  ->  " + " + ".join(f"{p.text!r} ({p.kind})" for p in plan[name]))
    if say:
        out = pathlib.Path("/tmp/voice-preview")
        out.mkdir(exist_ok=True)
        todo = [p for p in dict.fromkeys(p for parts in plan.values() for p in parts) if not voice.part_file(p).exists()]
        if todo:
            voice.make_parts(todo, seed=0)
        for name, parts in plan.items():
            seconds = voice.finish(voice.joined(parts), out / f"{name}.mp3")
            notes = [json.loads(voice.part_file(p).with_suffix(".json").read_text()) for p in parts]
            print(f"{out / name}.mp3  {seconds:.2f} s  " + ", ".join(f"heard {n['heard']!r}" + ("" if n["ok"] else " (NOT RIGHT)") for n in notes))
    return 0


if __name__ == "__main__":
    sys.exit(main())
