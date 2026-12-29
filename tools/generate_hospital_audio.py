#!/usr/bin/env python3
"""Synthesize the Animal Hospital UI/chime sounds as OGG Vorbis files.

Requires numpy and ffmpeg (libvorbis). The generated sounds are original and have no
attribution requirements. The voiced ouch.ogg is sourced separately (see ATTRIBUTION.md).
"""

from __future__ import annotations

import math
import subprocess
import tempfile
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "apps/animal-hospital/project/assets/audio"
SR = 44100


def envelope(n: int, attack: float = 0.005, release: float = 0.03) -> np.ndarray:
    t = np.arange(n) / SR
    env = np.minimum(1.0, t / max(attack, 1e-4))
    env *= np.minimum(1.0, (n / SR - t) / max(release, 1e-4))
    return np.clip(env, 0.0, 1.0)


def tone(freq: float, duration: float, amp: float = 0.5, decay: float = 0.0) -> np.ndarray:
    n = int(duration * SR)
    t = np.arange(n) / SR
    wave = np.sin(2 * math.pi * freq * t)
    if decay > 0:
        wave *= np.exp(-t / decay)
    else:
        wave *= envelope(n)
    return wave * amp


def sequence(parts: list[tuple[np.ndarray, float]], tail: float = 0.05) -> np.ndarray:
    total = max(int(offset * SR) + len(part) for part, offset in parts) + int(tail * SR)
    out = np.zeros(total, dtype=np.float64)
    for part, offset in parts:
        start = int(offset * SR)
        out[start : start + len(part)] += part
    peak = np.max(np.abs(out))
    if peak > 0.98:
        out *= 0.98 / peak
    return out


def chime() -> np.ndarray:
    notes = [523.25, 659.25, 783.99, 1046.50]
    parts: list[tuple[np.ndarray, float]] = []
    for i, freq in enumerate(notes):
        n = int(0.9 * SR)
        t = np.arange(n) / SR
        tone_a = np.sin(2 * math.pi * freq * t) * np.exp(-t / 0.32)
        tone_b = 0.35 * np.sin(2 * math.pi * freq * 2.01 * t) * np.exp(-t / 0.16)
        parts.append(((tone_a + tone_b) * 0.28, i * 0.16))
    return sequence(parts, tail=0.15)


def reception_beep() -> np.ndarray:
    return sequence([(tone(740.0, 0.075, 0.35), 0.0), (tone(988.0, 0.095, 0.35), 0.085)], tail=0.03)


def computer_beep() -> np.ndarray:
    n = int(0.18 * SR)
    t = np.arange(n) / SR
    freq = np.linspace(880.0, 1100.0, n)
    wave = np.sin(2 * math.pi * np.cumsum(freq) / SR) * envelope(n, 0.004, 0.05)
    return wave * 0.38


def dna_beep() -> np.ndarray:
    return sequence([
        (tone(392.0, 0.07, 0.34), 0.0),
        (tone(523.25, 0.07, 0.34), 0.09),
        (tone(392.0, 0.07, 0.34), 0.18),
    ], tail=0.03)


def dna_complete() -> np.ndarray:
    return sequence([
        (tone(659.25, 0.10, 0.34), 0.0),
        (tone(783.99, 0.10, 0.34), 0.10),
        (tone(1046.50, 0.18, 0.38), 0.20),
    ], tail=0.05)


SOUNDS = {
    "hospital_chime": chime(),
    "reception_beep": reception_beep(),
    "computer_beep": computer_beep(),
    "dna_beep": dna_beep(),
    "dna_complete": dna_complete(),
}


def write_ogg(name: str, samples: np.ndarray) -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    pcm = np.clip(samples, -1.0, 1.0)
    pcm = (pcm * 32767.0).astype(np.int16)
    with tempfile.TemporaryDirectory() as tmp:
        wav = Path(tmp) / f"{name}.wav"
        # Minimal mono 16-bit PCM WAV writer.
        import wave

        with wave.open(str(wav), "wb") as handle:
            handle.setnchannels(1)
            handle.setsampwidth(2)
            handle.setframerate(SR)
            handle.writeframes(pcm.tobytes())
        target = OUT / f"{name}.ogg"
        subprocess.run(
            ["ffmpeg", "-y", "-loglevel", "error", "-i", str(wav), "-c:a", "libvorbis", "-q:a", "4", str(target)],
            check=True,
        )
        print(f"wrote {target}")


def main() -> None:
    for name, samples in SOUNDS.items():
        write_ogg(name, samples)


if __name__ == "__main__":
    main()
