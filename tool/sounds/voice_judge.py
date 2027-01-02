"""Decides whether a take says what it should. Nobody listens to 1,900 clips.

Three instruments, each blind where another sees:
- a phone recognizer (wav2vec2 trained on espeak phones): is this take likelier
  the right letter or number than any other one? Good on consonants, can't
  tell a lone "uh" from "ah".
- Whisper: what does somebody who doesn't know the line write down?
- formants, the two resonances that make a vowel a vowel, against the
  voice's own vowels in plain words (VOWELS): for the letter sounds.
"""
import functools
import json
import re
import subprocess

import librosa
import numpy as np
import torch
import torch.nn.functional as F

from voice_model import RATE, patient

# Pinned commits: a model moving on the Hub must not silently change which
# takes pass. Bump deliberately and remake affected clips.
PHONES = "facebook/wav2vec2-lv-60-espeak-cv-ft"
PHONES_REVISION = "ae45363bf3413b374fecd9dc8bc1df0e24c3b7f4"
WHISPER = "openai/whisper-small.en"
WHISPER_REVISION = "e8727524f962ee844a7319d92be39ac1bd25655a"

# The voice's short vowels in laugh, bed, pig, dog, cup… (F1, F2 in Hz), from
# `voice_design.py --vowels`. A new reference voice needs its own.
VOWELS = {"a": (781, 1719), "e": (760, 2093), "i": (496, 2368), "o": (837, 1400), "u": (791, 1561)}

LETTERS = dict(
    a="eɪ", b="biː", c="siː", d="diː", e="iː", f="ɛf", g="dʒiː", h="eɪtʃ", i="aɪ", j="dʒeɪ", k="keɪ", l="ɛl", m="ɛm", n="ɛn", o="oʊ", p="piː",
    q="kjuː", r="ɑːɹ", s="ɛs", t="tiː", u="juː", v="viː", w="dʌbəljuː", x="ɛks", y="waɪ", z="ziː",
)  # fmt: skip
# How Whisper spells a letter's name when it doesn't write the letter.
LETTER_WORDS = dict(
    a="ay eh hey", b="bee be", c="see sea", d="dee", e="ee", f="eff", g="gee", h="aitch", i="eye aye", j="jay", k="kay", l="ell el", m="em", n="en", o="oh",
    p="pee", q="cue queue", r="are", s="ess", t="tea tee", u="you", v="vee", w="doubleyou", x="ex", y="why", z="zee",
)  # fmt: skip
CONSONANTS = dict(
    b="b", k="k", d="d", f="f", g="ɡ", h="h", j="dʒ", l="l", m="m", n="n", p="p", q="kw", r="ɹ", s="s", t="t", v="v", w="w", y="j", z="z", sh="ʃ", ch="tʃ", th="θ",
)  # fmt: skip
_OPEN = ("ʌ", "ə", "ɐ", "ɑ", "ɑː", "a", "aː")
# "the" is a rival of the th in "thumb".
SOUNDS = {k: [v + u for u in _OPEN] for k, v in CONSONANTS.items()} | {"dh": ["ð" + u for u in _OPEN], "a": ["æ", "æː"], "e": ["ɛ", "ɛː"], "i": ["ɪ"], "o": ["ɑː", "ɑ", "ɔ", "ɔː"], "u": ["ʌ", "ə", "ɐ"]}
# A lone short a against its neighbors.
OPEN_VOWELS = {"a": ["æ", "æː", "a", "aː"], "e": ["ɛ", "ɛː", "e", "eː", "eɪ"], "o": ["ɑ", "ɑː", "ɔ", "ɔː"], "u": ["ʌ", "ə"], "i": ["ɪ", "i", "iː"]}

_ONES = "zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen".split()
_TENS = "twenty thirty forty fifty sixty seventy eighty ninety".split()


def number(n: int) -> str:
    if n == 100:
        return "one hundred"
    return _ONES[n] if n < 20 else _TENS[n // 10 - 2] + ("-" + _ONES[n % 10] if n % 10 else "")


NUMBERS = {number(n): n for n in range(101)}


# --- cutting ----------------------------------------------------------------


def spans(x, gap=0.12) -> list:
    """Where the speech is, between silences of at least [gap] seconds: (from, to) samples, with a little air."""
    hop = RATE // 100
    f = x[: len(x) // hop * hop].reshape(-1, hop)
    r = np.sqrt((f**2).mean(1))
    on = np.nonzero(r > max(0.002, 0.012 * r.max()))[0] if len(r) else []  # low: an "f" is quiet
    if not len(on):
        return []
    cuts = np.nonzero(np.diff(on) > gap * 100)[0]
    starts, ends = np.r_[on[0], on[cuts + 1]], np.r_[on[cuts], on[-1]] + 1
    out = []
    for i, (a, b) in enumerate(zip(starts, ends)):
        low = 0 if i == 0 else (ends[i - 1] + a) // 2
        high = len(r) if i == len(starts) - 1 else (b + starts[i + 1]) // 2
        a, b = max(low, a - 5), min(high, b + 14)
        if b - a >= 12:
            out.append((a * hop, b * hop))
    return out


def pieces(x, gap=0.12) -> list:
    return [x[a:b] for a, b in spans(x, gap)]


def held_vowel(x, opening=False):
    """The held vowel of "Laugh!", faded out before the consonant; None if it's too short.

    With [opening], what comes before it too: the "thuh" of "Thud!"."""
    hop = 120
    r = np.sqrt((x[: len(x) // hop * hop].reshape(-1, hop) ** 2).mean(1))
    loud, top = r > 0.3 * r.max(), int(r.argmax())
    a = b = top
    while a > 0 and loud[a - 1]:
        a -= 1
    while b < len(loud) - 1 and loud[b + 1]:
        b += 1
    a, b = a * hop, (b + 1) * hop - int(0.03 * RATE)
    if b - a < (0.12 if opening else 0.2) * RATE:
        return None
    v = x[0 if opening else max(0, a - 480) : b].copy()
    n = int(0.09 * RATE)
    v[-n:] *= np.cos(np.linspace(0, np.pi / 2, n)) ** 2
    return np.pad(v, (0, 1200))


# --- the phone recognizer ---------------------------------------------------


@functools.lru_cache(None)
@patient
def _phone_model():
    from huggingface_hub import hf_hub_download
    from transformers import Wav2Vec2ForCTC

    vocab = json.load(open(hf_hub_download(PHONES, "vocab.json", revision=PHONES_REVISION)))
    return Wav2Vec2ForCTC.from_pretrained(PHONES, revision=PHONES_REVISION, dtype=torch.float16).to("cuda").eval(), vocab


@functools.lru_cache(None)
def ipa(words: str) -> str:
    return subprocess.run(["espeak-ng", "-q", "-v", "en-us", "--ipa", words], capture_output=True, text=True, check=True).stdout.strip()


@functools.lru_cache(None)
def _ids(phones: str) -> tuple:
    """The recognizer's ids for an IPA string, longest units first, none across a stress mark ("ti|eɪt")."""
    vocab = _phone_model()[1]

    def go(s):
        if not s:
            return []
        for n in (4, 3, 2, 1):
            if len(s) >= n and s[:n] in vocab and (rest := go(s[n:])) is not None:
                return [vocab[s[:n]], *rest]
        return None

    parts = [go(re.sub(r"[\s_\-]", "", p)) for p in re.split("[ˈˌ]", phones)]
    if None in parts:
        raise KeyError(phones)
    return tuple(i for p in parts for i in p)


def _16k(x):
    y = librosa.resample(np.asarray(x, np.float32), orig_sr=RATE, target_sr=16000)
    return np.pad(y / (np.abs(y).max() + 1e-6) * 0.7, 4800)


@patient
@torch.inference_mode()
def _likelihoods(x, spoken: list):
    """log P(phones | take) for each list of phone ids, and the take's frames."""
    y = _16k(x)
    y = (y - y.mean()) / (y.std() + 1e-6)
    lp = _phone_model()[0](torch.tensor(y, dtype=torch.float16, device="cuda")[None]).logits[0].float().log_softmax(-1)
    seqs = spoken
    t = torch.zeros(len(seqs), max(map(len, seqs)), dtype=torch.long)
    for i, s in enumerate(seqs):
        t[i, : len(s)] = torch.tensor(s)
    loss = F.ctc_loss(lp[:, None].expand(-1, len(seqs), -1), t.to("cuda"), torch.full((len(seqs),), len(lp)), torch.tensor([len(s) for s in seqs]), blank=0, reduction="none")
    return -loss.cpu().numpy(), len(lp)


def likelihoods(x, spoken: list):
    """log P(phones | take) for each IPA string of [spoken], and the take's frames."""
    return _likelihoods(x, [_ids(s) for s in spoken])


def rank(x, family: dict, want: str) -> tuple:
    """How far ahead of its best rival [want] is, and how well it fits at all."""
    names = [k for k, v in family.items() for _ in v]
    scores, frames = likelihoods(x, [p for v in family.values() for p in v])
    best = {}
    for n, s in zip(names, scores):
        best[n] = max(best.get(n, -1e9), float(s))
    return best[want] - max(v for k, v in best.items() if k != want), best[want] / frames


# --- Whisper ----------------------------------------------------------------


@functools.lru_cache(None)
@patient
def _whisper():
    from transformers import WhisperForConditionalGeneration, WhisperProcessor

    return (
        WhisperProcessor.from_pretrained(WHISPER, revision=WHISPER_REVISION),
        WhisperForConditionalGeneration.from_pretrained(WHISPER, revision=WHISPER_REVISION, dtype=torch.float16).to("cuda").eval(),
    )


@patient
@torch.inference_mode()
def heard(takes: list) -> list:
    """What Whisper writes down for each take."""
    proc, model = _whisper()
    out = []
    for k in range(0, len(takes), 12):
        f = proc([_16k(x) for x in takes[k : k + 12]], sampling_rate=16000, return_tensors="pt").input_features.to("cuda", torch.float16)
        out += [t.strip() for t in proc.batch_decode(model.generate(f, max_new_tokens=60), skip_special_tokens=True)]
    return out


def plain(s: str) -> str:
    """Words only: lower case, digits spelled out."""
    s = re.sub(r"([a-z])\1{2,}", r"\1\1", s.lower().replace("’", "'"))  # "Brrr", "Wheeee"
    s = re.sub(r"\d+", lambda m: f" {number(int(m[0]))} " if int(m[0]) <= 100 else m[0], s)
    return " ".join(re.sub(r"[^a-z' ]", " ", s).split())


def _sounds_of(s: str) -> str:
    return re.sub(r"[ˈˌ\s_\-ː]", "", ipa(s)).replace("ɚ", "əɹ").replace("ɜɹ", "əɹ").replace("ɾ", "t").replace("ᵻ", "ɪ").replace("ɐ", "ə")


def same_words(wrote: str, words: str) -> bool:
    """The same words, or words that sound the same (to/two, bee/B)."""
    a, b = plain(wrote), plain(words)
    return a.replace(" ", "") == b.replace(" ", "") or _sounds_of(a) == _sounds_of(b)


def _apart(a: str, b: str) -> int:
    """Edit distance."""
    row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        last, row[0] = row[0], i
        for j, y in enumerate(b, 1):
            last, row[j] = row[j], min(row[j] + 1, row[j - 1] + 1, last + (x != y))
    return row[-1]


def near_miss(x, wrote: str, words: str) -> bool:
    """What Whisper wrote is only a sound or two off, and the take fits [words] better."""
    a, b = plain(wrote), plain(words)
    if not a or _apart(_sounds_of(a), _sounds_of(b)) > 2:
        return False
    (heard_, meant), _ = likelihoods(x, [ipa(a), ipa(b)])
    return bool(meant > heard_)


_FIRST = ["b", "p", "d", "t", "ɡ", "k", "f", "v", "s", "z", "ʃ", "tʃ", "dʒ", "θ", "h", "m", "n", "l", "ɹ", "w", "j"]


def clean_start(x, words: str) -> float:
    """How sure the first sound is the right one: ahead of any other, and of none.

    Whisper guesses past a lost one ("ind the letter B"), so it can't be asked."""
    vocab = _phone_model()[1]
    said = list(_ids(ipa(words)))
    names = {i: k for k, i in vocab.items()}
    first = names[said[0]]
    if first in _FIRST:
        others = [said[1:]] + [[vocab[c], *said[1:]] for c in _FIRST if c != first and {c, first} != {"ð", "d"}]
    elif first == "ð":  # "the": a d or a th is an accent, not a mistake
        others = [said[1:]] + [[vocab[c], *said[1:]] for c in _FIRST if c not in "dθ"]
    else:
        others = [[vocab[c], *said] for c in _FIRST if c != "h"]
    scores, _ = _likelihoods(x, [said, *others])
    return float(scores[0] - scores[1:].max())


def is_letter(wrote: str, letter: str) -> bool:
    return re.sub("[^a-z]", "", wrote.lower()) in [letter, *LETTER_WORDS[letter].split()]


# --- vowels and melody ------------------------------------------------------


def formants(x) -> tuple:
    """Median F1 and F2 (Hz) of the loud part, or (0, 0)."""
    y = librosa.resample(np.asarray(x, np.float32), orig_sr=RATE, target_sr=11000)
    n, hop, rng, out = 330, 110, np.random.default_rng(1), []
    if len(y) < 2 * n:
        return 0, 0
    y = np.append(y[0], y[1:] - 0.95 * y[:-1])
    frames = np.lib.stride_tricks.sliding_window_view(y, n)[::hop]
    energy = (frames**2).mean(1)
    for f in frames[energy > 0.25 * energy.max()]:
        try:
            roots = np.roots(librosa.lpc(f * np.hamming(n) + 1e-6 * rng.standard_normal(n), order=11))
        except (FloatingPointError, np.linalg.LinAlgError):
            continue
        roots = roots[roots.imag > 0]
        hz, width = np.angle(roots) * 11000 / 2 / np.pi, -np.log(np.abs(roots)) * 11000 / np.pi
        k = np.sort(hz[(hz > 250) & (width < 500)])
        if len(k) >= 2 and k[0] < 1300:
            out.append(k[:2])
    return tuple(np.median(out, 0)) if len(out) > 3 else (0, 0)


def vowel_distance(x) -> dict:
    """How far a take's vowel is from each short vowel (about 1 = as far as the voice itself wanders)."""
    f1, f2 = formants(x)
    if not f1:
        return dict.fromkeys(VOWELS, 9.0)
    return {v: float(np.hypot(np.log(f1 / a) / 0.13, np.log(f2 / b) / 0.10)) for v, (a, b) in VOWELS.items()}


_N = 960  # 40 ms at 24 kHz
_WINDOW = np.hanning(_N)
_WINDOW_FADE = np.fft.irfft(np.abs(np.fft.rfft(_WINDOW, 2 * _N)) ** 2)[:_N]
_HZ = np.fft.rfftfreq(2 * _N, 1 / RATE)


def roughness(x) -> float:
    """The share of vowel frames (0 to 1) with no clear pitch: creak and breath, heard as a crackle.

    A clean voice has 0.01 to 0.05. The clips the owner called crackly had 0.16 to 0.21."""
    x = np.asarray(x, np.float64)
    if len(x) < _N:
        return 0.0
    f = np.lib.stride_tricks.sliding_window_view(x, _N)[::240] * _WINDOW
    energy, power = (f**2).sum(1), np.abs(np.fft.rfft(f, 2 * _N)) ** 2
    again = np.fft.irfft(power)[:, :_N]  # how alike the frame is to itself a pitch period later (120 to 600 Hz)
    pitched = (again / (again[:, :1] + 1e-12) / (_WINDOW_FADE / _WINDOW_FADE[0] + 1e-9))[:, 40:200].max(1)
    center = (power * _HZ).sum(1) / (power.sum(1) + 1e-12)
    vowel = (energy > 0.05 * np.percentile(energy, 95)) & (center < 2200)
    return float((pitched[vowel] < 0.7).mean()) if vowel.any() else 0.0


def melody(x) -> float:
    """How far the pitch travels, in semitones (10th to 90th percentile)."""
    f = librosa.yin(np.asarray(x, np.float32), fmin=120, fmax=800, sr=RATE, frame_length=1024, hop_length=480)
    r = librosa.feature.rms(y=np.asarray(x, np.float32), frame_length=1024, hop_length=480)[0][: len(f)]
    f = f[: len(r)][r > 0.25 * r.max()]
    return float(12 * np.log2(np.percentile(f, 90) / np.percentile(f, 10))) if len(f) > 5 else 0.0
