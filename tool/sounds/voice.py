#!/usr/bin/env python3
"""Builds the Toybox's voice clips (SPEC FR-TOY-03) with Chatterbox.

The kitchen frame has no text-to-speech, so every line the Toybox says is a
clip bundled with the app. The lines come from dearth_core (`kVoiceLines`,
printed by packages/dearth_core/tool/voice_lines.dart). Chatterbox (Resemble
AI, MIT) says them in the voice of tool/sounds/voice_reference.flac: an
original voice that Maya-1 designed from a written description
(voice_design.py). No real person's voice is cloned, and none may be.

Chatterbox gets sentences right and lone words wrong ("B." comes out as
"Core"), and the lone ones are what these games teach. So a line is made of
*parts*, and each part is asked for in the way that works:

- a lone word, letter or number is said inside a sentence ("Look! B!") or
  three times over, and cut out at the pauses;
- a letter sound is said the same way ("Buh! Buh! Buh!"); the short a, which
  no spelling gives, is the held vowel of "Laugh!" (this voice's "add" is
  nearly "ed");
- a line with a letter sound inside ("B. Buh, buh, ball.") is joined from its
  parts, so the sound is always one that passed;
- everything else is said whole, after an "Okay!" that is cut off: the first
  sound of a cold start is often lost ("Four more get on" as "Or more get on").
  The stories and the breathing lines start softly and don't need it.

Every part is said several times, voice_judge.py throws out the takes that say
something else, and the best of the rest is kept. Parts that never pass are
listed at the end: listen to those (`--doubts` prints the list again).
`--check` transcribes the finished clips, as the app plays them.

Only new or changed lines are made again: voice_index.json keeps a hash of
each clip's parts and settings. Clips that no line asks for any more are
deleted. `--all` remakes everything; naming clips (`voice.py letter_b find_b`)
remakes just those with new takes. Every run rewrites the clips' lengths into
dearth_core (voice_lengths.g.dart), which games use to let a line finish (a
new clip stops the one before). Takes that passed are kept in
~/.cache/dearth/voice-parts, so an interrupted run goes on where it stopped.

The first run builds ~/.cache/dearth/venv-voice from the hash-locked
voice-requirements.lock and downloads the pinned model revisions (~5 GB,
Hugging Face cache). Needs dart, uv, espeak-ng, ffmpeg (with libmp3lame) and
an NVIDIA GPU with 5 GB free; DEARTH_VOICE_BATCH=8 takes less.
"""
import concurrent.futures
import dataclasses
import hashlib
import json
import logging
import os
import pathlib
import re
import subprocess
import sys
import time
import warnings
import zlib

os.environ.setdefault("PYTORCH_CUDA_ALLOC_CONF", "expandable_segments:True")
os.environ.setdefault("HF_HUB_DISABLE_PROGRESS_BARS", "1")
os.environ.setdefault("TQDM_DISABLE", "1")

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[1]
VENV = pathlib.Path.home() / ".cache/dearth/venv-voice"
REQUIREMENTS = HERE / "voice-requirements.lock"


def bootstrap() -> None:
    """Builds the voice venv on first use, then runs the calling script again in it."""
    py = VENV / "bin/python"
    env = dict(os.environ, VIRTUAL_ENV=str(VENV))
    if not py.exists():
        subprocess.run(["uv", "venv", "--python", "3.12", str(VENV)], check=True)
    # Install the reviewed, hash-locked environment: unpinned packages could
    # change how clips sound between runs (see voice-requirements.lock).
    stamp = VENV / ".dearth-voice-requirements"
    digest = hashlib.sha256(REQUIREMENTS.read_bytes()).hexdigest()
    if not stamp.exists() or stamp.read_text(encoding="utf-8").strip() != digest:
        subprocess.run(["uv", "pip", "install", "--require-hashes", "-r", str(REQUIREMENTS)], check=True, env=env)
        stamp.write_text(digest + "\n", encoding="utf-8")
    os.environ["DEARTH_VOICE_BOOTSTRAPPED"] = "1"
    os.execv(str(py), [str(py), str(pathlib.Path(sys.argv[0]).resolve()), *sys.argv[1:]])


try:
    import chatterbox  # noqa: F401
    import numpy as np
    import soundfile as sf
    import torch
except ImportError:
    if os.environ.get("DEARTH_VOICE_BOOTSTRAPPED"):
        raise
    bootstrap()  # never returns

import voice_judge as judge
import voice_model as speech

warnings.filterwarnings("ignore")
logging.disable(logging.WARNING)

OUT = ROOT / "apps/dearth_app/assets/voice"
INDEX = HERE / "voice_index.json"
REFERENCE = HERE / "voice_reference.flac"
# How long each clip runs, for games that wait for the voice before the next
# line (a new clip stops the one before).
LENGTHS = ROOT / "packages/dearth_core/lib/src/toybox/voice_lengths.g.dart"
PARTS = pathlib.Path.home() / ".cache/dearth/voice-parts"

RATE = 22050
# A small speaker can't move air below ~120 Hz: that energy only muddies. Nothing
# else is shaped: a boost at 3 kHz and a compressor (until 2026-12-22) lifted the
# breath and creak in the voice until it crackled (`roughness` 0.05 to 0.13).
SHAPE = "highpass=f=120:p=2"
# The loud part's RMS. Speech sits above the effects (-18 dBFS), so the
# words carry over them.
LEVEL_DB = -16
# Bump to remake every clip after changing how they're made, cut or encoded.
VERSION = 6
# Takes of each part, a round at a time: only what hasn't passed goes on.
ROUNDS = (2, 4, 8)

# [[ ]] spans in kVoiceLines that are plain words here. They were respelled
# for an older voice's British phonemes.
RESPELL = {
    "ˈeɪ": "A", "zˈiː": "Z",
    "zˈiːbɹə": "zebra", "bɐnˈanə": "banana", "təmˈeɪtəʊ": "tomato",
    "wˈʌn": "one", "ˈand": "and", "ˈɑːɹ": "are", "ˈat": "at",
    "fˈɔːɹ": "for", "fɹˈʌm": "from", "ˈɪz": "is", "ˈɪt": "it",
    "ʃˈiː": "she", "ðˈʌ": "the", "tˈuː": "to", "wˈʌz": "was",
    "wˈiː": "we", "wˈʌt": "what", "wˈɪð": "with", "jˈuː": "you",
}  # fmt: skip
# The spans that are letter sounds: which one, and the spelling that gets it
# said. Consonants carry a short "uh". Listen before changing one.
SOUNDS = {
    "bˈʌ": ("b", "Buh"), "kˈʌ": ("k", "Kuh"), "dˈʌ": ("d", "Duh"), "fˈʌ": ("f", "Fuh"), "ɡˈʌ": ("g", "Guh"),
    "hˈʌ": ("h", "Huh"), "dʒˈʌ": ("j", "Juh"), "lˈʌ": ("l", "Luh"), "mˈʌ": ("m", "Muh"), "nˈʌ": ("n", "Nuh"),
    "pˈʌ": ("p", "Puh"), "kwˈʌ": ("q", "Quh"), "ɹˈʌ": ("r", "Ruh"), "sˈʌ": ("s", "Suh"), "tˈʌ": ("t", "Tuh"),
    "vˈʌ": ("v", "Vuh"), "wˈʌ": ("w", "Wuh"), "jˈʌ": ("y", "Yuh"), "zˈʌ": ("z", "Zuh"),
    "ʃˈʌ": ("sh", "Shuh"), "tʃˈʌ": ("ch", "Chuh"), "θˈʌ": ("th", "Thuh"),
    "ˈa": ("a", "Laugh"), "ˈɛ": ("e", "Eh"), "ˈɪ": ("i", "Ih"), "ˈɒ": ("o", "Aw"), "ˈʌ": ("u", "Uhh"),
}  # fmt: skip


@dataclasses.dataclass(frozen=True)
class Part:
    """Something to say: a letter 'name', a letter 'sound', a 'number', a lone
    'word', a whole 'line', a 'calm' line, or a 'lead' (the words before a
    letter sound).

    [take] tells the two "buh"s of "Buh, buh, ball" apart."""

    kind: str
    text: str
    take: int = 0


# The pause after each part of a joined line, in seconds.
PAUSE = {"name": 0.20, "sound": 0.17, "word": 0.17, "lead": 0.10, "number": 0.17}


def voice_lines() -> dict:
    out = subprocess.run(["dart", "run", "tool/voice_lines.dart"], cwd=ROOT / "packages/dearth_core", check=True, capture_output=True, text=True).stdout
    return json.loads(out[out.index("{") :])


def parts_of(line: str) -> list:
    """The parts a line is made of."""
    missing = [s for s in re.findall(r"\[\[(.*?)\]\]", line) if s not in RESPELL and s not in SOUNDS]
    if missing:
        sys.exit("no RESPELL or SOUNDS entry for " + " ".join(f"[[{s}]]" for s in missing) + ": hear it, pick a spelling, add it to voice.py")
    line = re.sub(r"\[\[(.*?)\]\]", lambda m: RESPELL.get(m[1], m[0]), line)
    if "[[" not in line:
        return [_plain(line)]
    out, said = [], {}
    for text in re.split(r"(\[\[.*?\]\])", line):
        if text.startswith("[["):
            key = SOUNDS[text[2:-2]][0]
            out.append(Part("sound", key, said.get(key, 0)))
            said[key] = said.get(key, 0) + 1
        elif re.search("[A-Za-z]", text):
            text = text.strip(" ,.!?")
            if re.fullmatch(r"[A-Z](, [A-Z])*", text):  # "S, H."
                out += [Part("name", x) for x in text.split(", ")]
            else:
                out.append(_plain(text) if not said else Part("word", text.lower())) if len(text.split()) == 1 else out.append(Part("lead", text))
    return out


def _plain(line: str) -> Part:
    bare = line.strip(" .!?")
    if re.fullmatch("[A-Z]", bare):
        return Part("name", bare)
    if bare.lower() in judge.NUMBERS:
        return Part("number", bare.lower())
    if re.fullmatch(r"[A-Za-z'-]+", bare):
        return Part("word", bare.lower())
    # A full stop is flat for a toddler: short lines end brightly. The breathing
    # lines and the stories stay calm.
    return Part("line", line)


def bright(clip: str, parts: list) -> list:
    if clip.startswith(("breathe_", "story_", "stories_")) and clip != "story_pick":  # "Pick a story!" is a prompt
        return [dataclasses.replace(p, kind="calm") if p.kind == "line" else p for p in parts]
    return [dataclasses.replace(p, text=re.sub(r"\.$", "!", p.text)) if p.kind == "line" else p for p in parts]


# --- making parts -----------------------------------------------------------


def ways(p: Part) -> list:
    """The ways to ask for a part: (what to say, which pieces of it to try)."""
    if p.kind == "line":
        say = p.text[0].upper() + p.text[1:]
        return [(f"Okay! {say}", "rest"), (f"Look! {say}", "rest")]
    if p.kind == "calm":
        return [(p.text, "whole")]
    if p.kind == "lead":
        # The sound it leads to, so the voice stays up; a b, which cuts cleanly.
        return [(f"Okay! {p.text}, buh!", "middle"), (f"Okay! {p.text}... buh!", "middle")]
    if p.kind == "sound":
        say = next(s for k, s in SOUNDS.values() if k == p.text)
        if p.text == "a":
            return [(f"{w}! {w}! {w}!", "vowel") for w in ("Laugh", "Half", "Pass")]
        if p.text == "th":  # "Thuh" comes out as "the": this is "thud" without its d
            return [("Thud! Thud! Thud!", "opening"), ("Thud. Thud. Thud!", "opening")]
        return [(f"{say}! {say}! {say}!", "each"), (f"Yes! It says, {say}!", "last"), (f"{say}. {say}. {say}!", "each")]
    say = p.text[0].upper() + p.text[1:]
    out = [(f"Look! {say}!", "last"), (f"{say}! {say}! {say}!", "each")]
    return [(f"This is the letter, {say}!", "last"), *out] if p.kind == "name" else out


def tries(wav, how: str) -> list:
    if how == "whole":
        return judge.pieces(wav, gap=9)
    if how in ("vowel", "opening"):
        return judge.pieces(wav, gap=0.3)
    at = judge.spans(wav)
    if how == "rest":  # all but the first piece, with the pauses in it
        return [wav[at[1][0] : at[-1][1]]] if len(at) > 1 else []
    if how == "middle":  # all but the first and the last
        return [wav[at[1][0] : at[-2][1]]] if len(at) > 2 else []
    found = [wav[a:b] for a, b in at]
    return found[-1:] if how == "last" else found


# Seconds a lone one may run: some games start the next on a fixed beat. One to
# ten are counted along with, 0.85 s apart (Peekaboo Pals, Drum Count…).
COUNTED = (0.35, 0.80)
LENGTH = {"name": (0.40, 0.76), "number": (0.45, 1.05), "sound": (0.30, 0.85), "word": (0.35, 1.05)}


def _counted(p: Part) -> bool:
    return 1 <= judge.NUMBERS.get(p.text, 99) <= 10


def _length_penalty(p: Part, seconds: float) -> float:
    if p.kind in LENGTH:
        low, high = COUNTED if _counted(p) else LENGTH[p.kind]
        phones = len(re.sub(r"[ˈˌ\s_\-ː]", "", judge.ipa(p.text))) if p.kind != "sound" else 0
        high += 0.3 if p.text == "W" else 0.06 * max(0, phones - 5)
    else:
        phones = len(re.sub(r"[ˈˌ\s_\-ː]", "", judge.ipa(p.text)))
        low, high = 0.045 * phones, 0.7 + 0.14 * phones + 0.3 * len(re.findall("[,.!?] ", p.text))
    return max(0.0, low - seconds, seconds - high)


def _rivals(text: str) -> tuple:
    """A line's phones with its letter or number swapped for every other one:
    "Find the letter B" must be likelier than "Find the letter D"."""
    text = text.strip(" .!?")
    if m := re.search(r"(?<=letter )[A-Z]$|(?<=with )[A-Z]$|(?<=word: )[a-z]$", text):
        return {k: [judge.ipa(text[: m.start()].strip() or " ") + "ˈ" + v] for k, v in judge.LETTERS.items()}, m[0].lower()
    if (m := re.search(r"(?<=number )[a-z -]+$", text)) and m[0] in judge.NUMBERS:
        return {k: [judge.ipa(text[: m.start()].strip()) + "ˈ" + judge.ipa(k).lstrip("ˈ")] for k in judge.NUMBERS}, m[0]
    return None, None


# A take with more creak than this is thrown out (voice_judge.roughness).
ROUGH = 0.14


def score(p: Part, x, wrote: str, uncut) -> tuple:
    """(does it say it cleanly, how good a take it is). [uncut] is the word a sound was cut from."""
    good, points = _says(p, x, wrote, uncut)
    rough = judge.roughness(x)
    return good and (rough < ROUGH or p.kind == "calm"), points - 7 * rough


def _says(p: Part, x, wrote: str, uncut) -> tuple:
    seconds = len(x) / speech.RATE
    late = _length_penalty(p, seconds)
    if late > (0.05 if _counted(p) else 0.45):
        return False, -9 - late
    if p.kind == "sound":
        d = judge.vowel_distance(x)
        if p.text == "a":  # cut from a word that Whisper heard right, and clear of "eh" and "ah"
            ahead, _ = judge.rank(np.pad(x, 1200), judge.OPEN_VOWELS, "a")
            return re.sub("[^a-z]", "", wrote.lower()) in ("laugh", "half", "pass") and ahead > 1 and d["a"] < 1.5, 1 - d["a"] - 4 * late
        if p.text in "eiou":
            near = min("eiou", key=d.get)
            return near == p.text and d[near] < 1.7, 1 - d[p.text] - 4 * late
        open_ = min(d["u"], 0.8 + d["o"], 0.8 + d["a"])
        if p.text == "th":  # alone it can't be told from "s" or "f"; "thud" can, from "sud" and "fud"
            ahead, _ = judge.rank(uncut, {k: [v + "d" for v in judge.SOUNDS[k]] for k in [*judge.CONSONANTS, "dh"]}, "th")
            return re.sub("[^a-z]", "", wrote.lower()) == "thud" and ahead > 0.5 and open_ < 1.9, min(ahead, 6) / 3 - 0.4 * open_ - 4 * late
        ahead, _ = judge.rank(x, judge.SOUNDS, p.text)
        return ahead > 1 and open_ < 1.9, min(ahead, 6) / 3 - 0.4 * open_ - 4 * late
    if p.kind == "name":
        ahead, fit = judge.rank(x, {k: [v] for k, v in judge.LETTERS.items()}, p.text.lower())
        return ahead > 1 and judge.is_letter(wrote, p.text.lower()), min(ahead, 6) / 6 + 2 * max(fit, -1) - 6 * late
    if p.kind == "number":
        ahead, fit = judge.rank(x, {k: [judge.ipa(k)] for k in judge.NUMBERS}, p.text)
        return ahead > 1 and judge.same_words(wrote, p.text) and judge.clean_start(x, p.text) > 0, min(ahead, 6) / 6 + 2 * max(fit, -1) - 4 * late
    s, frames = judge.likelihoods(x, [judge.ipa(p.text)])
    fit = float(s[0]) / frames
    good = judge.same_words(wrote, p.text)
    if p.kind == "word":
        return good and fit > -0.9 and judge.clean_start(x, p.text) > 0, 2 * max(fit, -2) - 4 * late
    if not good and p.kind in ("line", "calm"):
        # Whisper spells "Mum" as "mom" and "Boingomoo" its own way: a sound or
        # two apart, the phone recognizer decides.
        good = judge.near_miss(x, wrote, p.text)
    family, want = _rivals(p.text)
    if good and family:
        good = judge.rank(x, family, want)[0] > 0.5
    good = good and judge.clean_start(x, p.text) > 0
    if good and seconds > 1.2:
        good = speech.likeness(x) > 0.72  # it wandered into somebody else's voice
    return good, 2 * max(fit, -2) + min(judge.melody(x), 14) / 14 - 1.5 * late


def part_file(p: Part) -> pathlib.Path:
    return PARTS / f"{_hash('part', p.kind, p.text, _settings(p))}.{p.take}.wav"


def _settings(p: Part) -> str:
    return repr((ways(p), speech.EXAGGERATION, speech.CFG, speech.TEMPERATURE, speech.MIN_P, speech.REPETITION))


def _hash(*what) -> str:
    return hashlib.sha1("|".join(map(str, (VERSION, _reference_hash(), *what))).encode()).hexdigest()[:16]


def _reference_hash() -> str:
    return hashlib.sha1(REFERENCE.read_bytes()).hexdigest()[:16]


def make_parts(todo: list, seed: int) -> None:
    """Says every part of [todo] until it passes, and keeps the best takes in PARTS."""
    PARTS.mkdir(parents=True, exist_ok=True)
    speech.model(REFERENCE)
    wanted = {}  # a sound said twice in a line needs two takes
    for p in todo:
        q = dataclasses.replace(p, take=0)
        wanted[q] = max(wanted.get(q, 0), p.take + 1)
    found = {p: [] for p in wanted}  # (passed, score, audio, what Whisper wrote)
    begun = time.time()
    for n, takes in enumerate(ROUNDS):
        left = [p for p in wanted if sum(f[0] for f in found[p]) < wanted[p]]
        if not left:
            break
        left.sort(key=lambda p: len(p.text))
        print(f"round {n + 1}: {len(left)} parts", flush=True)
        for k in range(0, len(left), 48):
            some = left[k : k + 48]
            torch.manual_seed(zlib.crc32(f"{seed}|{n}|{some[0]}".encode()))
            asks = [(p, *way) for p in some for i in range(takes) for way in [ways(p)[(i + n) % len(ways(p))]]]
            cands = [(p, how, x) for (p, _, how), wav in zip(asks, speech.speak([a[1] for a in asks])) for x in tries(wav, how)]
            wrote = judge.heard([x for *_, x in cands])
            for (p, how, uncut), w in zip(cands, wrote):
                x = uncut
                if how in ("vowel", "opening"):
                    x = judge.held_vowel(x, opening=how == "opening")
                    if x is None:
                        continue
                found[p].append((*score(p, x, w, uncut), x, w))
            for p in some:
                found[p] = sorted(found[p], key=lambda f: f[:2], reverse=True)[: wanted[p] + 1]
                if sum(f[0] for f in found[p]) >= wanted[p]:
                    _keep(p, found[p], wanted[p])
            if (k // 48) % 5 == 4:
                done = k + len(some)
                print(f"  {done} of {len(left)}, {time.time() - begun:.0f} s", flush=True)
    for p in wanted:
        if sum(f[0] for f in found[p]) < wanted[p]:
            _keep(p, found[p], wanted[p])


def _keep(p: Part, found: list, n: int) -> None:
    if not found:
        raise RuntimeError(f"nothing usable for {p}")
    for i in range(n):
        good, points, x, wrote = found[min(i, len(found) - 1)]
        f = part_file(dataclasses.replace(p, take=i))
        sf.write(f, x, speech.RATE)
        f.with_suffix(".json").write_text(json.dumps({"kind": p.kind, "text": p.text, "ok": bool(good), "heard": wrote, "score": round(float(points), 2)}, ensure_ascii=False))


# --- making clips -----------------------------------------------------------


def joined(parts: list) -> np.ndarray:
    """A clip's parts, one after another, each as loud as the last."""
    if len(parts) == 1:
        return sf.read(part_file(parts[0]), dtype="float32")[0]
    out = []
    for i, p in enumerate(parts):
        x = sf.read(part_file(p), dtype="float32")[0]
        hop = speech.RATE // 100
        rms = np.sqrt((x[: len(x) // hop * hop].reshape(-1, hop) ** 2).mean(1))
        on = np.nonzero(rms > 0.02 * rms.max())[0]
        x = x[max(0, on[0] - 2) * hop : (on[-1] + 3) * hop].copy()
        x *= 0.1 / np.sqrt((rms[rms > 0.1 * rms.max()] ** 2).mean())
        n = hop // 2
        x[:n] *= np.linspace(0, 1, n)
        x[-n:] *= np.linspace(1, 0, n)
        out += [x, np.zeros(int(PAUSE[p.kind] * speech.RATE), np.float32)] if i < len(parts) - 1 else [x]
    return np.concatenate(out)


def finish(x: np.ndarray, target: pathlib.Path) -> float:
    """Trims, evens out and encodes one clip (24 kHz in); returns its length in seconds."""
    raw = np.asarray(x, "<f4").tobytes()
    shaped = subprocess.run(
        ["ffmpeg", "-v", "error", "-f", "f32le", "-ar", str(speech.RATE), "-ac", "1", "-i", "-", "-af", SHAPE, "-f", "f32le", "-ac", "1", "-ar", str(RATE), "-"], input=raw, check=True, capture_output=True
    ).stdout
    x = np.frombuffer(shaped, "<f4").astype(np.float64)
    hop = RATE // 100
    rms = np.sqrt((x[: len(x) // hop * hop].reshape(-1, hop) ** 2).mean(axis=1))
    voiced = np.nonzero(rms > 0.008)[0]
    start = max(0, voiced[0] * hop - int(0.04 * RATE))
    end = min(len(x), (voiced[-1] + 1) * hop + int(0.12 * RATE))
    clip = x[start:end]
    # The loud part at LEVEL_DB RMS, peaks under -1 dBFS.
    loud = rms[rms > 0.1 * rms.max()]
    gain = min(10 ** (LEVEL_DB / 20) / np.sqrt((loud**2).mean()), 10 ** (-1 / 20) / np.abs(clip).max())
    ramp = np.minimum(1, np.minimum(np.arange(len(clip)) / (0.005 * RATE), (len(clip) - np.arange(len(clip))) / (0.02 * RATE)))
    pcm = np.clip(clip * gain * ramp * 32767, -32767, 32767).astype("<i2")
    subprocess.run(
        ["ffmpeg", "-v", "error", "-y", "-f", "s16le", "-ar", str(RATE), "-ac", "1", "-i", "-", "-codec:a", "libmp3lame", "-b:a", "48k", str(target)], input=pcm.tobytes(), check=True
    )
    return len(clip) / RATE


def key(parts: list) -> str:
    return _hash(SHAPE, LEVEL_DB, PAUSE, *((p, _settings(p)) for p in parts))


def length_ms(mp3: pathlib.Path) -> int:
    out = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(mp3)], check=True, capture_output=True, text=True)
    return round(float(out.stdout) * 1000)


def write_lengths(clips: list) -> None:
    with concurrent.futures.ThreadPoolExecutor(6) as pool:
        ms = list(pool.map(lambda c: length_ms(OUT / f"{c}.mp3"), clips))
    body = "".join(f"  '{c}': {n},\n" for c, n in zip(clips, ms))
    LENGTHS.write_text(
        "// GENERATED by tool/sounds/voice.py. Do not edit.\n"
        "// How long each Toybox voice clip runs, in milliseconds.\n\n"
        f"const Map<String, int> kVoiceMs = {{\n{body}}};\n"
    )


def doubts(plan: dict) -> list:
    """The clips with a part no take of which passed, and what Whisper heard."""
    out = []
    for clip, parts in plan.items():
        for p in parts:
            note = part_file(p).with_suffix(".json")
            if note.exists() and not (d := json.loads(note.read_text()))["ok"]:
                out.append(f"{clip:26} {p.kind} {p.text!r}: heard {d['heard']!r}")
    return out


def check(plan: dict) -> None:
    """Reads the finished clips back: are the words there, and the first sound?"""
    import librosa

    clips, wrong = [c for c in plan if any(p.kind != "sound" for p in plan[c])], 0
    for k in range(0, len(clips), 96):
        some = clips[k : k + 96]
        with concurrent.futures.ThreadPoolExecutor(6) as pool:
            takes = list(pool.map(lambda c: librosa.load(OUT / f"{c}.mp3", sr=speech.RATE)[0], some))
        for c, x, wrote in zip(some, takes, judge.heard(takes)):
            parts, first = plan[c], plan[c][0]
            if len(parts) > 1:  # Whisper writes the sounds its own way: ask for the words around them
                there = judge.plain(wrote).split()
                good = all(any(judge.same_words(a, w) for a in there) for p in parts if p.kind in ("word", "lead") for w in judge.plain(p.text).split())
            else:
                good = judge.is_letter(wrote, first.text.lower()) if first.kind == "name" else judge.same_words(wrote, first.text) or judge.near_miss(x, wrote, first.text)
                good = good and (first.kind == "name" or judge.clean_start(x, first.text) > 0)
            if not good:
                wrong += 1
                print(f"{c:26} {' + '.join(p.text for p in parts)!r}: heard {wrote!r}", flush=True)
    print(f"{len(clips) - wrong} of {len(clips)} read back right")


def main(args: list) -> None:
    lines = voice_lines()
    plan = {clip: bright(clip, parts_of(line)) for clip, line in lines.items()}
    if "--doubts" in args:
        print("\n".join(doubts(plan)) or "none")
        return
    named = [a for a in args if not a.startswith("--")]
    if unknown := [a for a in named if a not in lines]:
        sys.exit(f"no such clips: {' '.join(unknown)}")
    if "--check" in args:
        return check({c: plan[c] for c in named or plan})
    index = json.loads(INDEX.read_text()) if INDEX.exists() else {}
    OUT.mkdir(parents=True, exist_ok=True)
    # "--just" limits a run to the named clips, whatever the index says: for
    # auditioning a handful after a change before the rest follows.
    just = "--just" in args
    todo = [c for c, p in plan.items() if (c in named if just else ("--all" in args or c in named or index.get(c) != key(p) or not (OUT / f"{c}.mp3").exists()))]
    # Naming a clip asks for new takes; a stale one uses the parts at hand.
    fresh = {p for c in (named or (todo if "--all" in args else [])) for p in plan[c]}
    parts = list(dict.fromkeys(p for c in todo for p in plan[c] if p in fresh or not part_file(p).exists()))
    if todo:
        print(f"{len(todo)} of {len(lines)} clips to make, {len(parts)} parts to say", flush=True)
    if parts:
        make_parts(parts, seed=int(time.time()) if named else 0)
    speech.model(REFERENCE) if todo else None

    def clip(c: str) -> tuple:
        return c, finish(marked[c], OUT / f"{c}.mp3")

    for k in range(0, len(todo), 100):
        marked = {c: speech.watermark(joined(plan[c])) for c in todo[k : k + 100]}
        with concurrent.futures.ThreadPoolExecutor(6) as pool:
            for c, seconds in pool.map(clip, marked):
                index[c] = key(plan[c])
                if len(todo) <= 40:
                    print(f"{c:28} {seconds:4.2f} s  {' + '.join(p.text for p in plan[c])}")
        INDEX.write_text(json.dumps({c: index[c] for c in sorted(index)}, indent=1) + "\n")
    stale = [f for f in OUT.glob("*.mp3") if f.stem not in lines]
    for f in stale:
        f.unlink()
    INDEX.write_text(json.dumps({c: index[c] for c in sorted(lines) if c in index}, indent=1) + "\n")
    write_lengths(sorted(lines))
    total = sum(f.stat().st_size for f in OUT.glob("*.mp3"))
    print(f"{len(todo)} made, {len(lines) - len(todo)} kept, {len(stale)} removed; {len(lines)} clips, {total / 1e6:.1f} MB")
    if left := doubts({c: plan[c] for c in todo}):
        print(f"\nListen to these {len(left)}; no take passed:\n" + "\n".join(left))


if __name__ == "__main__":
    main(sys.argv[1:])
