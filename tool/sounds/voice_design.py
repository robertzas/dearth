#!/usr/bin/env python3
"""Designs a voice for the Toybox from a written description, with Maya-1.

The clips are spoken by Chatterbox (voice.py), which needs a recording of the
voice it should speak in. That recording must not be of a real person, however
it is asked for: the clips ship in a public repo. So the voice is invented
here. Maya-1 (Maya Research, Apache-2.0) turns a description into a voice
nobody has; describe a manner ("bright, sing-song, slow"), never a person or a
character by name.

    voice_design.py                       # DESCRIPTION again: three takes
    voice_design.py "Female voice in ..." # another voice
    voice_design.py --vowels my_ref.wav   # its short vowels, for voice_judge.py

Takes land in ~/.cache/dearth/voice-design/ with their pitch, melody and what
Whisper hears. To change the Toybox's voice: listen, turn the best take into
tool/sounds/voice_reference.flac (`ffmpeg -i take.wav voice_reference.flac`),
put its --vowels into VOWELS in voice_judge.py, and run voice.py. Every clip is
then made again (an hour or more), and 30 MB is added to the repo for good.

Needs 7 GB of GPU for Maya-1; its weights (~7 GB) download on first use.
"""
import pathlib
import sys

import voice  # builds and enters the voice venv

import librosa
import numpy as np
import soundfile as sf
import torch

import voice_judge as judge
import voice_model as speech

OUT = pathlib.Path.home() / ".cache/dearth/voice-design"

# The Toybox's voice (the owner's pick of four, 2026-12-22): this description,
# seed 1, the second of three takes.
DESCRIPTION = (
    "Female voice in her 20s with an American accent, an enthusiastic children's show host: excited, sparkling and playful, "
    "high pitch, exaggerated up-and-down intonation, very clear pronunciation, unhurried pace with little pauses"
)
SEED, TAKES = 1, 3
# Chatterbox listens to the first ten seconds: a question, praise, and the lone
# numbers and letters the games are full of.
TEXT = "Hello, hello! It is so good to see you! Can you find the yellow duck? Yes! You found it! Wow! One, two, three! A, B, C! That was wonderful!"

# Maya-1's audio tokens: seven a frame, for three SNAC codebooks (the model card's reference code).
CODE_START, CODE_END, CODE_OFFSET = 128257, 128258, 128266
SNAC_MIN, SNAC_MAX = 128266, 156937
SOH, EOH, SOA, TEXT_EOT = 128259, 128260, 128261, 128009


def design(description: str) -> list:
    from snac import SNAC
    from transformers import AutoModelForCausalLM, AutoTokenizer

    model = AutoModelForCausalLM.from_pretrained("maya-research/maya1", dtype=torch.bfloat16, device_map="auto", trust_remote_code=True)
    tok = AutoTokenizer.from_pretrained("maya-research/maya1", trust_remote_code=True)
    snac = SNAC.from_pretrained("hubertsiuzdak/snac_24khz").eval().to("cuda")
    ask = (
        tok.decode([SOH]) + tok.bos_token + f'<description="{description}"> {TEXT}'
        + tok.decode([TEXT_EOT]) + tok.decode([EOH]) + tok.decode([SOA]) + tok.decode([CODE_START])
    )  # fmt: skip
    inputs = {k: v.to("cuda") for k, v in tok(ask, return_tensors="pt", add_special_tokens=False).items()}
    torch.manual_seed(SEED)
    out = []
    with torch.inference_mode():
        said = model.generate(
            **inputs, max_new_tokens=1500, temperature=0.5, top_p=0.9, repetition_penalty=1.1, do_sample=True, num_return_sequences=TAKES, eos_token_id=CODE_END, pad_token_id=tok.pad_token_id
        )
        for row in said[:, inputs["input_ids"].shape[1] :].tolist():
            row = row[: row.index(CODE_END)] if CODE_END in row else row
            t = [x for x in row if SNAC_MIN <= x <= SNAC_MAX]
            t = t[: len(t) // 7 * 7]
            books = [[(x - CODE_OFFSET) % 4096 for i, x in enumerate(t) if i % 7 in at] for at in ((0,), (1, 4), (2, 3, 5, 6))]
            codes = snac.quantizer.from_codes([torch.tensor(b, device="cuda")[None] for b in books])
            out.append(snac.decoder(codes)[0, 0].cpu().numpy()[2048:])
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
    takes = design(args[0] if args else DESCRIPTION)
    torch.cuda.empty_cache()
    for i, (x, wrote) in enumerate(zip(takes, judge.heard(takes))):
        f = OUT / f"take_{i}.wav"
        sf.write(f, x, speech.RATE)
        pitch, voiced, _ = librosa.pyin(x.astype(float), fmin=100, fmax=900, sr=speech.RATE)
        print(f"{f}  {len(x) / speech.RATE:.1f} s, {np.median(pitch[voiced]):.0f} Hz, melody {judge.melody(x):.0f} semitones: {wrote}")


if __name__ == "__main__":
    main(sys.argv[1:])
