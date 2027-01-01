#!/usr/bin/env python3
"""Regression guards for the Toybox voice/animal generation tooling pins.

The clips and sounds are regenerated offline on the owner's machine. Upstream
package, model-revision or recording changes must not silently alter their
output, so this checks:
  * voice.py installs from the hash-locked voice-requirements.lock with
    --require-hashes, and every locked package has SHA-256 hashes;
  * every Hugging Face model download/load passes a pinned 40-hex commit;
  * animals.py pins a SHA-256 for every BigSoundBank source and verifies both
    cached and downloaded files (tested with fake files, no network).

    python3 tool/test_voice_tooling.py
"""
from __future__ import annotations

import ast
import hashlib
import importlib.util
import pathlib
import re
import tempfile
import types

ROOT = pathlib.Path(__file__).resolve().parent.parent
SOUNDS = ROOT / "tool/sounds"
REVISION = re.compile(r"^[0-9a-f]{40}$")
HASH = re.compile(r"^[0-9a-f]{64}$")


def check_lock() -> list[str]:
    problems: list[str] = []
    lock = SOUNDS / "voice-requirements.lock"
    if not lock.is_file():
        return ["voice-requirements.lock is missing"]
    text = lock.read_text(encoding="utf-8")
    entries: dict[str, str] = {}
    current: str | None = None
    hashes = 0
    for n, raw in enumerate(text.splitlines(), 1):
        line = raw.strip()
        if not line:
            continue
        if line.startswith("#"):
            continue
        if current is not None and line.startswith("--hash=sha256:"):
            digest = line.split(":", 1)[1].rstrip(" \\")
            if not HASH.match(digest):
                problems.append(f"voice-requirements.lock:{n}: bad hash {line}")
            hashes += 1
            continue
        if current is not None and not line.startswith("--"):
            if hashes == 0:
                problems.append(f"voice-requirements.lock: {current} has no hashes")
            current = None
        if line.startswith("--"):
            problems.append(f"voice-requirements.lock:{n}: unexpected option {line}")
            continue
        m = re.match(r"^([A-Za-z0-9_.-]+)==([^\s\\]+)\s*\\$", raw)
        if not m:
            problems.append(f"voice-requirements.lock:{n}: not an exact pin with hashes: {raw}")
            continue
        current = m.group(1)
        entries[current] = m.group(2)
        hashes = 0
    if current is not None and hashes == 0:
        problems.append(f"voice-requirements.lock: {current} has no hashes")
    if len(entries) < 100:
        problems.append(f"voice-requirements.lock: only {len(entries)} packages (expected the full closure)")
    expected = {
        "chatterbox-tts": "0.1.7",
        "accelerate": "1.15.0",
        "bitsandbytes": "0.51.0",
        "snac": "1.2.1",
        "soundfile": "0.14.0",
        "setuptools": "80.10.2",
    }
    for name, version in expected.items():
        if entries.get(name) != version:
            problems.append(f"voice-requirements.lock: expected {name}=={version}, got {entries.get(name)}")
    if "uv pip compile --generate-hashes" not in text:
        problems.append("voice-requirements.lock: document the uv regeneration command in its header")

    req_in = SOUNDS / "voice-requirements.in"
    if not req_in.is_file():
        problems.append("voice-requirements.in is missing")
    else:
        for n, raw in enumerate(req_in.read_text(encoding="utf-8").splitlines(), 1):
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            if not re.match(r"^[A-Za-z0-9_.-]+==[^\s]+$", line):
                problems.append(f"voice-requirements.in:{n}: direct dependency is not exact-pinned: {raw}")

    voice = (SOUNDS / "voice.py").read_text(encoding="utf-8")
    if "voice-requirements.lock" not in voice or "--require-hashes" not in voice or '"uv", "pip", "install"' not in voice:
        problems.append("voice.py: bootstrap must install with uv pip install --require-hashes -r voice-requirements.lock")
    if '"setuptools<81"' in voice or '"bitsandbytes"' in voice:
        problems.append("voice.py: bootstrap still contains an unpinned package list")
    return problems


def check_model_pins() -> list[str]:
    problems: list[str] = []
    for name in ("voice_model.py", "voice_judge.py", "voice_design.py"):
        path = SOUNDS / name
        source = path.read_text(encoding="utf-8")
        tree = ast.parse(source, filename=str(path))
        revisions: dict[str, str] = {}
        for node in ast.walk(tree):
            if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
                target = node.targets[0].id
                if target.endswith("_REVISION") and isinstance(node.value, ast.Constant) and isinstance(node.value.value, str):
                    revisions[target] = node.value.value
        for target, value in revisions.items():
            if not REVISION.match(value):
                problems.append(f"{name}: {target} is not a full 40-hex model commit: {value!r}")
        if not revisions:
            problems.append(f"{name}: no pinned model revision constants found")
        saw_model_call = False
        for node in ast.walk(tree):
            if not isinstance(node, ast.Call):
                continue
            func = node.func
            func_name = func.attr if isinstance(func, ast.Attribute) else (func.id if isinstance(func, ast.Name) else "")
            if func_name not in ("from_pretrained", "hf_hub_download", "snapshot_download"):
                continue
            saw_model_call = True
            kwargs = {kw.arg: kw.value for kw in node.keywords if kw.arg is not None}
            rev = kwargs.get("revision")
            if rev is None:
                problems.append(f"{name}:{node.lineno}: {func_name} without revision= pin")
            elif not isinstance(rev, ast.Name) or rev.id not in revisions:
                problems.append(f"{name}:{node.lineno}: {func_name} revision= must name a pinned *_REVISION constant")
        if not saw_model_call:
            problems.append(f"{name}: no Hugging Face model call found to check")
    model_source = (SOUNDS / "voice_model.py").read_text(encoding="utf-8")
    if "ChatterboxTTS.from_local" not in model_source or "snapshot_download(CHATTERBOX_REPO, revision=CHATTERBOX_REVISION)" not in model_source:
        problems.append("voice_model.py: Chatterbox must load the pinned snapshot via snapshot_download(revision=...) + from_local")
    return problems


def _load_animals():
    spec = importlib.util.spec_from_file_location("dearth_animals_tool", SOUNDS / "animals.py")
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


def check_animals() -> list[str]:
    problems: list[str] = []
    mod = _load_animals()
    pinned = getattr(mod, "PINNED", None)
    if not isinstance(pinned, dict):
        return ["animals.py: PINNED hash map is missing"]
    ids = {sound_id for sound_id, *_ in mod.SOURCES.values()} | {sound_id for sound_id, *_ in mod.BEATS.values()}
    if ids - set(pinned):
        problems.append(f"animals.py: sources without pinned hashes: {sorted(ids - set(pinned))}")
    for sound_id, entry in pinned.items():
        if not (isinstance(entry, tuple) and len(entry) == 2 and entry[0] in ("flac", "mp3") and HASH.match(entry[1])):
            problems.append(f"animals.py: bad PINNED entry for {sound_id}: {entry!r}")

    # Fake cache/network checks: no real download or ffmpeg.
    with tempfile.TemporaryDirectory() as tmp:
        cache = pathlib.Path(tmp)
        mod.CACHE = cache
        good = b"pinned bytes"
        mod.PINNED = {"9999": ("flac", hashlib.sha256(good).hexdigest())}
        cached = cache / "9999.flac"
        cached.write_bytes(good)
        if mod.fetch("9999") != cached:
            problems.append("animals.py: fetch did not accept a cache file matching its pinned hash")
        cached.write_bytes(b"tampered")
        try:
            mod.fetch("9999")
            problems.append("animals.py: fetch accepted a tampered cache file")
        except SystemExit as exc:
            if "expected" not in str(exc):
                problems.append(f"animals.py: tampered-cache error is unclear: {exc}")

        real_run = mod.subprocess.run

        def fake_download(content: bytes):
            def run(cmd, **kwargs):
                out = pathlib.Path(cmd[cmd.index("-o") + 1])
                out.write_bytes(content)
                return types.SimpleNamespace(returncode=0)
            return run

        mod.CACHE = cache / "download"
        mod.subprocess.run = fake_download(b"wrong bytes")
        try:
            mod.fetch("9999")
            problems.append("animals.py: fetch accepted a download with the wrong hash")
        except SystemExit as exc:
            if "expected" not in str(exc):
                problems.append(f"animals.py: wrong-download error is unclear: {exc}")
        if mod.CACHE.exists() and any(mod.CACHE.iterdir()):
            problems.append("animals.py: failed download left files behind")
        mod.subprocess.run = lambda cmd, **kwargs: types.SimpleNamespace(returncode=22)
        try:
            mod.fetch("9999")
            problems.append("animals.py: fetch accepted a failed curl")
        except SystemExit:
            pass
        mod.subprocess.run = real_run
    return problems


def main() -> int:
    problems = check_lock() + check_model_pins() + check_animals()
    if problems:
        print("\n".join(problems))
        return 1
    print("voice tooling pins: ok")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
