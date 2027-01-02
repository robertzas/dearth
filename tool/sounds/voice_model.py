"""Chatterbox (Resemble AI, MIT), many takes at a time.

Upstream speaks one line per call. The Toybox needs a few takes of each of
~1,900 lines, so this runs its two halves in batches: the language half
(text to speech tokens; prompts of different lengths padded on the left) and
the sound half (tokens to audio). In bfloat16 both fit in about 4 GB of GPU.
"""
import functools
import os
import time

import numpy as np
import torch
import torch.nn.functional as F

# Pinned commits: a model moving on the Hub must not silently change how
# clips sound. Bump deliberately and remake affected clips.
CHATTERBOX_REPO = "ResembleAI/chatterbox"
CHATTERBOX_REVISION = "5bb1f6ee58e50c3b8d408bc82a6d3740c2db6e18"

RATE = 24000
# How it speaks: chosen with the voice (2026-12-22). Higher exaggeration is
# livelier; lower cfg is slower and freer.
EXAGGERATION, CFG, TEMPERATURE = 0.7, 0.4, 0.7
MIN_P, REPETITION = 0.05, 1.2
# Takes per batch: smaller when something else is using the GPU.
SPEAK_BATCH = int(os.environ.get("DEARTH_VOICE_BATCH", 16))

_MODEL = None


def patient(work):
    """Something else may be using the GPU: when it is full, wait and try again (up to 15 minutes)."""

    @functools.wraps(work)
    def run(*args, **kwargs):
        for _ in range(60):
            try:
                return work(*args, **kwargs)
            except torch.OutOfMemoryError:
                pass
            torch.cuda.empty_cache()
            time.sleep(15)
        return work(*args, **kwargs)

    return run


@patient
def model(reference=None):
    """Loads Chatterbox once, speaking in [reference]'s voice."""
    global _MODEL
    if _MODEL is None:
        from chatterbox.tts import ChatterboxTTS
        from huggingface_hub import snapshot_download

        # ChatterboxTTS.from_pretrained() follows HF "main"; load the pinned
        # snapshot directly instead.
        snapshot = snapshot_download(CHATTERBOX_REPO, revision=CHATTERBOX_REVISION)
        made = ChatterboxTTS.from_local(snapshot, "cpu")
        made.t3.tfmr.config._attn_implementation = "sdpa"
        made.t3.tfmr.to(torch.bfloat16)
        for half in (made.t3, made.s3gen, made.ve):
            half.to("cuda")
        made.device = "cuda"
        made.prepare_conditionals(str(reference), exaggeration=EXAGGERATION)
        torch.cuda.empty_cache()
        _MODEL = made
    return _MODEL


@patient
@torch.inference_mode()
def _tokens(texts: list) -> list:
    """One take of each text, in one batch: text to speech tokens."""
    from chatterbox.models.t3.modules.cond_enc import T3Cond
    from chatterbox.tts import punc_norm

    m = model()
    t3, n, c = m.t3, len(texts), m.conds.t3
    cond = T3Cond(speaker_emb=c.speaker_emb, cond_prompt_speech_tokens=c.cond_prompt_speech_tokens, emotion_adv=EXAGGERATION * torch.ones(1, 1, 1)).to(device="cuda")
    voice = t3.prepare_conditioning(cond)[0]
    start = torch.tensor([[t3.hp.start_speech_token]], device="cuda")
    # Upstream feeds the start token twice: once in the prompt, once as the first input.
    begin = torch.cat([t3.speech_emb(start) + t3.speech_pos_emb(start), t3.speech_emb(start) + t3.speech_pos_emb.get_fixed_embedding(0)], 1)[0]
    asked, blank = [], []
    for text in texts:
        ids = m.tokenizer.text_to_tokens(punc_norm(text)).long().to("cuda")
        ids = F.pad(F.pad(ids, (1, 0), value=t3.hp.start_text_token), (0, 1), value=t3.hp.stop_text_token)
        words, places = t3.text_emb(ids)[0], t3.text_pos_emb(ids)
        asked.append(torch.cat([voice, words + places, begin]))
        blank.append(torch.cat([voice, words * 0 + places, begin]))  # what classifier-free guidance steers away from
    rows = asked + blank
    length = max(map(len, rows))
    x = torch.stack([F.pad(r, (0, 0, length - len(r), 0)) for r in rows])
    mask = torch.stack([(torch.arange(length) >= length - len(r)).long() for r in rows]).to("cuda")
    pos = (mask.cumsum(1) - 1).clamp(min=0)
    stop = t3.hp.stop_speech_token
    seen = torch.zeros(n, t3.speech_head.out_features, dtype=torch.bool, device="cuda")
    seen[:, t3.hp.start_speech_token] = True
    done = torch.zeros(n, dtype=torch.bool, device="cuda")
    # A take that won't stop is a bad take: about 25 tokens a second. This voice
    # takes its time: at 16 a word, counting to nine was cut off at seven.
    caps = torch.tensor([50 + 24 * len(t.split()) for t in texts], device="cuda")
    out, past, every = [], None, torch.arange(n)
    for i in range(int(caps.max())):
        o = t3.tfmr(inputs_embeds=x.to(torch.bfloat16), attention_mask=mask, position_ids=pos, past_key_values=past, use_cache=True)
        past = o.past_key_values
        logits = t3.speech_head(o.last_hidden_state[:, -1].float())
        logits = logits[:n] + CFG * (logits[:n] - logits[n:])
        logits = torch.where(seen, torch.where(logits < 0, logits * REPETITION, logits / REPETITION), logits) / TEMPERATURE
        p = logits.softmax(-1)
        p = p.masked_fill(p < MIN_P * p.max(-1, keepdim=True).values, 0)
        nxt = torch.multinomial(p, 1)[:, 0]
        done |= i >= caps
        nxt = torch.where(done, torch.full_like(nxt, stop), nxt)
        done |= nxt == stop
        out.append(nxt)
        seen[every, nxt] = True
        if i % 8 == 7 and bool(done.all()):
            break
        e = t3.speech_emb(nxt[:, None]) + t3.speech_pos_emb.get_fixed_embedding(i + 1)
        x = torch.cat([e, e])
        mask = F.pad(mask, (0, 1), value=1)
        pos = pos[:, -1:] + 1
    return [r[r < 6561] for r in torch.stack(out, 1)]


@patient
@torch.inference_mode()
def _audio(takes: list) -> list:
    """Speech tokens to audio."""
    m = model()
    gen, out = m.s3gen, [np.zeros(RATE // 10, np.float32)] * len(takes)
    order = sorted((i for i, t in enumerate(takes) if len(t) >= 3), key=lambda i: len(takes[i]))
    batch = max(1, SPEAK_BATCH // 2)
    for k in range(0, len(order), batch):
        part = order[k : k + batch]
        lens = torch.tensor([len(takes[i]) for i in part], device="cuda")
        tokens = torch.nn.utils.rnn.pad_sequence([takes[i] for i in part], batch_first=True)
        with torch.autocast("cuda", torch.float16):
            mel = gen.flow_inference(tokens, speech_token_lens=lens, ref_dict=m.conds.gen, finalize=True).float()
        for j, i in enumerate(part):
            wav, _ = gen.hift_inference(mel[j : j + 1, :, : 2 * lens[j]], None)
            wav[:, : len(gen.trim_fade)] *= gen.trim_fade
            out[i] = wav.squeeze(0).float().cpu().numpy()
    return out


def speak(texts: list) -> list:
    """One take of each text (24 kHz mono). A text listed twice gets two different takes."""
    order = sorted(range(len(texts)), key=lambda i: len(texts[i]))
    out = [None] * len(texts)
    for k in range(0, len(order), SPEAK_BATCH):
        part = order[k : k + SPEAK_BATCH]
        for i, wav in zip(part, _audio(_tokens([texts[i] for i in part]))):
            out[i] = wav
        torch.cuda.empty_cache()
    return out


def likeness(wav) -> float:
    """How much a take sounds like the reference (1 is the same voice)."""
    import librosa

    m = model()
    e = m.ve.embeds_from_wavs([librosa.resample(wav, orig_sr=RATE, target_sr=16000)], sample_rate=16000)[0]
    r = m.conds.t3.speaker_emb[0].float().cpu().numpy()
    return float(e @ r / np.linalg.norm(e) / np.linalg.norm(r))


def watermark(wav):
    """Resemble's inaudible mark for generated speech, which every Chatterbox output carries."""
    return model().watermarker.apply_watermark(wav, sample_rate=RATE)
