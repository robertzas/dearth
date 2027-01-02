#!/usr/bin/env python3
"""Designs a voice for the Toybox from a written description, with Maya-1.

The clips are spoken by Chatterbox (voice.py), which needs a recording of the
voice it should speak in. That recording must not be of a real person, however
it is asked for: the clips ship in a public repo. So the voice is invented
here. Maya-1 (Maya Research, Apache-2.0) turns a description into a voice
nobody has; describe a manner ("bright, sing-song, slow"), never a person or a
character by name.

    voice_design.py                       # DESCRIPTIONS again: four takes of each
    voice_design.py "Female voice in ..." # another voice (several: one argument each)
    voice_design.py --vowels my_ref.wav   # its short vowels, for voice_judge.py

Takes land in ~/.cache/dearth/voice-design/ with their pitch, pace, melody,
roughness and what Whisper hears. To change the Toybox's voice: listen, turn the
best take into tool/sounds/voice_reference.flac (`ffmpeg -i take.wav
voice_reference.flac`), put its --vowels into VOWELS in voice_judge.py, and run
voice.py. Every clip is then made again (an hour or so), and 30 MB is added to the
repo for good.

Maya-1 runs in 4 bits, in about 4 GB of GPU: whole, it spills out of an 8 GB card
and takes minutes a take. Its weights (~7 GB) download on first use.
"""
import os
import pathlib
import sys

# One tensor at a time: many at once don't fit before they shrink to 4 bits.
os.environ.setdefault("HF_DEACTIVATE_ASYNC_LOAD", "1")

import voice  # builds and enters the voice venv

import librosa
import numpy as np
import soundfile as sf
import torch

import voice_judge as judge
import voice_model as speech

OUT = pathlib.Path.home() / ".cache/dearth/voice-design"

# The four the owner chose from on 2026-12-22, and what they picked: "sunny", the
# second of its four takes. All of them are said in one batch, so a change to any
# of these, SEED or TAKES changes every take.
# Pinned commits: a model or remote-code change on the Hub must not silently
# alter the designed reference voice. Bump deliberately and redo the design.
MAYA_REPO = "maya-research/maya1"
MAYA_REVISION = "b1b9b38ca9decbfcfd6c98ea93dd502bfd0f9572"
SNAC_REPO = "hubertsiuzdak/snac_24khz"
SNAC_REVISION = "d73ad176a12188fcf4f360ba3bf2c2fbbe8f58ec"

DESCRIPTIONS = {
    "sing": "Female voice in her 30s with an American accent, a warm preschool teacher talking to toddlers: high pitch, very slow pace, "
    "sing-song melodic intonation with long stretched vowels, smiling, crisp clear consonants, a pause between phrases",
    "bright": "Female voice in her 20s with an American accent, a joyful preschool teacher: bright, energetic and excited, high pitch, slow and "
    "deliberate, exaggerated up-and-down melody, smiling, every word very clear, little pauses before the important words",
    "play": "Female voice in her 20s with an American accent, a playful nursery teacher singing her words to a baby: very high pitch, lilting and "
    "bouncy, slow, long happy vowels, very clear pronunciation, full of wonder",
    "sunny": "Female voice in her 30s with an American accent, an enthusiastic children's music teacher: sunny, sparkling, high pitch, slow pace, "
    "big melodic swoops up and down, clear articulation, warm smile",
}
SEED, TAKES = 1, 4
# Chatterbox listens to the first ten seconds and speaks at their pace: a
# question, praise, and the lone numbers and letters the games are full of.
TEXT = "Hello! Can you find... the duck? Yes! You found it! Hooray! One... two... three! A... B... C! Good job!"

# Maya-1's audio tokens: seven a frame, for three SNAC codebooks (the model card's reference code).
CODE_START, CODE_END, CODE_OFFSET = 128257, 128258, 128266
SNAC_MIN, SNAC_MAX = 128266, 156937
SOH, EOH, SOA, TEXT_EOT = 128259, 128260, 128261, 128009


def design(descriptions: dict) -> dict:
    from snac import SNAC
    from transformers import AutoModelForCausalLM, AutoTokenizer, BitsAndBytesConfig

    four_bits = BitsAndBytesConfig(load_in_4bit=True, bnb_4bit_quant_type="nf4", bnb_4bit_compute_dtype=torch.bfloat16)
    model = AutoModelForCausalLM.from_pretrained(MAYA_REPO, revision=MAYA_REVISION, quantization_config=four_bits, device_map={"": 0}, trust_remote_code=True)
    tok = AutoTokenizer.from_pretrained(MAYA_REPO, revision=MAYA_REVISION, trust_remote_code=True, padding_side="left")
    tok.pad_token = tok.pad_token or tok.eos_token
    snac = SNAC.from_pretrained(SNAC_REPO, revision=SNAC_REVISION).eval()
    before, after = tok.decode([SOH]) + tok.bos_token, "".join(tok.decode([c]) for c in (TEXT_EOT, EOH, SOA, CODE_START))
    asks = [f'{before}<description="{d}"> {TEXT}{after}' for d in descriptions.values()]
    inputs = {k: v.to("cuda") for k, v in tok(asks, return_tensors="pt", padding=True, add_special_tokens=False).items()}
    torch.manual_seed(SEED)
    out = {}
    with torch.inference_mode():
        said = model.generate(
            **inputs, max_new_tokens=1190, temperature=0.5, top_p=0.9, repetition_penalty=1.1, do_sample=True, num_return_sequences=TAKES, eos_token_id=CODE_END, pad_token_id=tok.pad_token_id
        )
        for n, row in enumerate(said[:, inputs["input_ids"].shape[1] :].tolist()):
            row = row[: row.index(CODE_END)] if CODE_END in row else row
            t = [x for x in row if SNAC_MIN <= x <= SNAC_MAX]
            t = t[: len(t) // 7 * 7]
            if len(t) < 70:
                continue  # under a second: it gave up
            books = [[(x - CODE_OFFSET) % 4096 for i, x in enumerate(t) if i % 7 in at] for at in ((0,), (1, 4), (2, 3, 5, 6))]
            codes = snac.quantizer.from_codes([torch.tensor(b)[None] for b in books])
            out[f"{list(descriptions)[n // TAKES]}_{n % TAKES}"] = snac.decoder(codes)[0, 0].numpy()[2048:]
    return out


def vowels(reference: str) -> None:
    """The voice's short vowels, measured in plain words said by Chatterbox."""
    speech.model(reference)
    torch.manual_seed(4)
    words = {"a": ("Laugh", "Half", "Pass", "Hat"), "e": ("Bed", "Pet", "Red", "Ten"), "i": ("Pig", "Sit", "Big", "Pin"), "o": ("Dog", "Hot", "Box", "Mop"), "u": ("Cup", "Bus", "Bug", "Sun")}
    out = {}
    for v, some in words.items():
        found = [judge.formants(p) for wav in speech.speak([f"{w}! {w}! {w}!" for w in some for _ in range(2)]) for p in judge.pieces(wav)]
        out[v] = tuple(int(round(float(f))) for f in np.median([f for f in found if f[0]], 0))
    print("VOWELS =", out)


def main(args: list) -> None:
    if args[:1] == ["--vowels"]:
        return vowels(args[1])
    OUT.mkdir(parents=True, exist_ok=True)
    takes = design({f"take{i or ''}": d for i, d in enumerate(args)} if args else DESCRIPTIONS)
    torch.cuda.empty_cache()
    for (name, x), wrote in zip(takes.items(), judge.heard(list(takes.values()))):
        f = OUT / f"{name}.wav"
        sf.write(f, x, speech.RATE)
        pitch, voiced, _ = librosa.pyin(x.astype(float), fmin=100, fmax=900, sr=speech.RATE)
        talking = sum(b - a for a, b in judge.spans(x)) / speech.RATE
        print(
            f"{f}  {len(x) / speech.RATE:.1f} s, {len(judge.plain(wrote).split()) / max(talking, 0.1):.1f} words a second, {np.median(pitch[voiced]):.0f} Hz, "
            f"melody {judge.melody(x):.0f} semitones, rough {100 * judge.roughness(x):.0f} %: {wrote}"
        )


if __name__ == "__main__":
    main(sys.argv[1:])
