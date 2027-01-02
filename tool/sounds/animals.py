#!/usr/bin/env python3
"""Builds the Animal Farm sounds (SPEC FR-TOY-02, FR-TOY-07) from CC0 recordings.

Every source is a recording by Joseph Sardin on BigSoundBank.com, released
under CC0 1.0 (public domain: credit appreciated, not required). The script
fetches each original, cuts the animal's call by its loudness envelope, evens
out the loudness across animals, and writes short mono MP3s to
apps/dearth_app/assets/sounds/animals/. Run it again to rebuild them; the
originals are cached in ~/.cache/dearth/sounds/bsb.

Needs curl and ffmpeg (with libmp3lame). `animals.py beats` makes only the
Music Sequencer's short beats. The originals are pinned by SHA-256 (PINNED
below) so a replaced download cannot silently change the generated sounds.
"""
import array
import hashlib
import math
import pathlib
import subprocess
import sys
import tempfile
import wave

ROOT = pathlib.Path(__file__).resolve().parents[2]
OUT = ROOT / "apps/dearth_app/assets/sounds/animals"
CACHE = pathlib.Path.home() / ".cache/dearth/sounds/bsb"
RATE = 22050

# animal: (BigSoundBank sound id, calls to keep, longest clip in seconds)
SOURCES = {
    "cow": ("2384", 1, 2.2),  # "Cow moos 4"
    "pig": ("1658", 2, 1.3),  # "Grumpy pig 1"
    "sheep": ("2344", 1, 1.2),  # "Sheep 2"
    "rooster": ("0440", 3, 2.6),  # "Cock song 1"
    "chicken": ("0453", 4, 1.4),  # "Annoyed hen"
    "horse": ("1541", 1, 1.6),  # "Horse neighing 4"
    "dog": ("2954", 2, 1.0),  # "Barking dog 2"
    "cat": ("1472", 1, 1.2),  # "Little meow of a cat 2"
    "frog": ("0819", 2, 1.4),  # "One frog"
    "owl": ("1763", 1, 1.5),  # "Tawny owl 1"
}

# Music Sequencer's beats: one short call each, from the same recordings, so
# a step every 0.3 s never piles calls on top of each other.
BEATS = {
    "dogBeat": ("2954", 1, 0.4),
    "catBeat": ("1472", 1, 0.55),
    "frogBeat": ("0819", 1, 0.45),
    "chickenBeat": ("0453", 1, 0.35),
}


# SHA-256 of the exact BigSoundBank original used for each source (checked
# 2027-01-01 against the cached recordings that built the committed assets).
# Update only after listening to the new original and regenerating the clips.
PINNED = {
    "2384": ("flac", "821137766310d9d6fa207dc150d21685e64de4cb56ec94d990a6bde5b774d311"),  # Cow moos 4
    "1658": ("flac", "d0f3a57c011c098697674d44cdb4553e064220610b1672226367a34780d9a025"),  # Grumpy pig 1
    "2344": ("flac", "d61f7fa2e273a4adcda0c8e7f9080d03cd0780e7625a97a8cb97ea13afc64bff"),  # Sheep 2
    "0440": ("mp3", "b05c4e29c2f2d74f9f868352a338cfab2dc27d85cf10c74ce2d5a6b3adda8bee"),  # Cock song 1
    "0453": ("flac", "0b139a1a97295ce8ecadc59fdc21a337c27aa42be67a0031315a35b4adf0b43d"),  # Annoyed hen
    "1541": ("flac", "74c8076c200950410846bd549df5340f2ad00e5f8c0195af9c6ceb6c1e929f75"),  # Horse neighing 4
    "2954": ("flac", "3da92e8d26f2ded1fe9817e4af7cf15fe5c84e8cb05cff5d92f422e9d6eae119"),  # Barking dog 2
    "1472": ("flac", "fa18ace65e8db707f07f9e366863b3bfd95b817f18f24c7512a6eb7175107bea"),  # Little meow of a cat 2
    "0819": ("mp3", "95f80a9088c9900ec7362bfd25fc28de25b3cd5240db33dff62fcbf8093d9202"),  # One frog
    "1763": ("flac", "ce99e108db46331f94a4b3618b8641d94897f780d89f93f348c8e6c36b9d9323"),  # Tawny owl 1
}


def fetch(sound_id: str) -> pathlib.Path:
    ext, want = PINNED[sound_id]
    path = CACHE / f"{sound_id}.{ext}"
    if path.exists():
        got = hashlib.sha256(path.read_bytes()).hexdigest()
        if got != want:
            sys.exit(f"BigSoundBank cache {path} has SHA-256 {got}; expected {want} (delete it to re-download)")
        return path
    CACHE.mkdir(parents=True, exist_ok=True)
    url = f"https://bigsoundbank.com/UPLOAD/{ext}/{sound_id}.{ext}"
    tmp = path.with_name(path.name + ".part")
    tmp.unlink(missing_ok=True)
    if subprocess.run(["curl", "-sfL", "-m", "60", url, "-o", str(tmp)]).returncode != 0:
        tmp.unlink(missing_ok=True)
        sys.exit(f"couldn't download BigSoundBank sound {sound_id}")
    got = hashlib.sha256(tmp.read_bytes()).hexdigest()
    if got != want:
        tmp.unlink(missing_ok=True)
        sys.exit(f"BigSoundBank sound {sound_id} has SHA-256 {got}; expected {want}. Verify the new source and update PINNED in animals.py")
    tmp.replace(path)
    return path


def decode(path: pathlib.Path) -> array.array:
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-ac", "1", "-ar", str(RATE), "-f", "s16le", "-"], check=True, capture_output=True).stdout
    samples = array.array("h")
    samples.frombytes(raw)
    return samples


def calls(samples: array.array, hop: int = RATE // 100) -> list[tuple[int, int]]:
    """Loud stretches (start, end) in samples: frames over 15% of the peak
    level, gaps under 60 ms merged, blips under 30 ms dropped."""
    levels = []
    for i in range(0, len(samples) - hop, hop):
        frame = samples[i : i + hop]
        levels.append(math.sqrt(sum(s * s for s in frame) / hop))
    threshold = 0.15 * max(levels)
    runs, start = [], None
    for i, level in enumerate(levels + [0]):
        if level > threshold and start is None:
            start = i
        elif level <= threshold and start is not None:
            runs.append([start, i])
            start = None
    merged = []
    for run in runs:
        if merged and run[0] - merged[-1][1] < 6:
            merged[-1][1] = run[1]
        else:
            merged.append(run)
    return [(a * hop, b * hop) for a, b in merged if b - a >= 3]


def build(animal: str, sound_id: str, keep: int, longest: float) -> None:
    samples = decode(fetch(sound_id))
    found = calls(samples)
    if len(found) < keep:
        sys.exit(f"{animal}: found {len(found)} calls in {sound_id}, wanted {keep}")
    start = max(0, found[0][0] - int(0.03 * RATE))
    end = min(len(samples), found[keep - 1][1] + int(0.15 * RATE), start + int(longest * RATE))
    clip = [float(s) for s in samples[start:end]]
    # Even loudness: the loud part at -18 dBFS RMS, peaks no higher than -1 dBFS.
    loud = [s for s in clip if abs(s) > 0.05 * 32767] or clip
    rms = math.sqrt(sum(s * s for s in loud) / len(loud))
    gain = min(32767 * 10 ** (-18 / 20) / rms, 32767 * 10 ** (-1 / 20) / max(abs(s) for s in clip))
    fade_in, fade_out = int(0.008 * RATE), int(0.08 * RATE)
    out = array.array("h")
    for i, s in enumerate(clip):
        g = gain * min(1.0, i / fade_in, (len(clip) - i) / fade_out)
        out.append(max(-32767, min(32767, int(s * g))))
    with tempfile.NamedTemporaryFile(suffix=".wav") as tmp:
        with wave.open(tmp.name, "wb") as w:
            w.setnchannels(1)
            w.setsampwidth(2)
            w.setframerate(RATE)
            w.writeframes(out.tobytes())
        target = OUT / f"{animal}.mp3"
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", tmp.name, "-codec:a", "libmp3lame", "-b:a", "64k", str(target)], check=True)
    print(f"{animal:8} {sound_id}  {len(clip) / RATE:.2f} s  {target.stat().st_size // 1024} KB")


if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    # `animals.py beats` makes only the sequencer's beats.
    todo = BEATS if sys.argv[1:] == ["beats"] else {**SOURCES, **BEATS}
    for name, (sid, keep, longest) in todo.items():
        build(name, sid, keep, longest)
