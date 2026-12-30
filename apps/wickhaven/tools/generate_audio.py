#!/usr/bin/env python3
"""Generate original placeholder SFX/music assets for the Wickhaven slice.

Run from anywhere:
    python3 apps/wickhaven/tools/generate_audio.py
Uses only the Python standard library plus ffmpeg for WAV->OGG music encoding.
"""
from __future__ import annotations

import math
import struct
import subprocess
import wave
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
AUDIO = ROOT / "project" / "assets" / "audio"
RATE = 22050


def write_wav(path: Path, samples: list[float], rate: int = RATE) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(path), "wb") as wav:
        wav.setnchannels(1)
        wav.setsampwidth(2)
        wav.setframerate(rate)
        frames = bytearray()
        for s in samples:
            v = max(-1.0, min(1.0, s))
            frames += struct.pack("<h", int(v * 32767))
        wav.writeframes(bytes(frames))


def tone(freq: float, seconds: float, amp: float = 0.35, decay: float = 4.0, slide: float = 0.0, rate: int = RATE) -> list[float]:
    n = int(seconds * rate)
    out = []
    for i in range(n):
        t = i / rate
        f = freq + slide * t
        env = math.exp(-decay * t) if decay > 0 else 1.0
        # soft square-ish blend for chiptune character
        wave_val = 0.65 * math.sin(2 * math.pi * f * t) + 0.35 * math.copysign(1.0, math.sin(2 * math.pi * f * t))
        out.append(amp * env * wave_val)
    return out


def silence(seconds: float, rate: int = RATE) -> list[float]:
    return [0.0] * int(seconds * rate)


def notes(seq: list[tuple[float, float]], amp: float = 0.28, rate: int = RATE) -> list[float]:
    out: list[float] = []
    for freq, seconds in seq:
        out.extend(tone(freq, seconds, amp, decay=1.5, rate=rate))
    return out


def loop_music(seq: list[tuple[float, float]]) -> list[float]:
    first = notes(seq)
    out = first + first
    # short fade edges to avoid clicks
    fade = int(0.01 * RATE)
    for i in range(min(fade, len(out))):
        g = i / fade
        out[i] *= g
        out[-1 - i] *= g
    return out


def write_ogg(path: Path, wav_path: Path) -> None:
    subprocess.run(
        ["ffmpeg", "-y", "-loglevel", "error", "-i", str(wav_path), "-c:a", "libvorbis", "-q:a", "4", str(path)],
        check=True,
    )
    wav_path.unlink(missing_ok=True)


def main() -> None:
    AUDIO.mkdir(parents=True, exist_ok=True)
    # Music loops (simple original arpeggios, converted to OGG).
    tracks = {
        "music_overworld": [(392, 0.16), (523, 0.16), (659, 0.16), (784, 0.24), (659, 0.16), (523, 0.24)],
        "music_dungeon": [(220, 0.22), (261, 0.22), (196, 0.22), (233, 0.34), (174, 0.22), (196, 0.34)],
        "music_boss": [(330, 0.12), (392, 0.12), (494, 0.12), (587, 0.18), (494, 0.12), (392, 0.18)],
    }
    for name, seq in tracks.items():
        write_wav(AUDIO / f"{name}.wav", loop_music(seq))

    # SFX (short WAV blips).
    sfx: dict[str, list[float]] = {
        "sfx_sword": tone(880, 0.10, 0.35, decay=18, slide=-2200),
        "sfx_hit": tone(220, 0.09, 0.35, decay=22, slide=-500),
        "sfx_hurt": tone(160, 0.22, 0.38, decay=9, slide=-240),
        "sfx_pickup": tone(660, 0.08, 0.3, decay=10) + tone(990, 0.10, 0.3, decay=10),
        "sfx_chest": tone(330, 0.12, 0.3, decay=10) + tone(440, 0.14, 0.3, decay=8),
        "sfx_door": tone(180, 0.16, 0.3, decay=8, slide=-120),
        "sfx_menu": tone(700, 0.05, 0.24, decay=16),
        "sfx_locked": tone(140, 0.16, 0.3, decay=14),
        "sfx_bomb_place": tone(500, 0.06, 0.25, decay=20),
        "sfx_bomb_explode": tone(90, 0.30, 0.42, decay=8, slide=-60),
        "sfx_shield_block": tone(520, 0.10, 0.32, decay=20),
        "sfx_heal": tone(520, 0.10, 0.25, decay=10) + tone(780, 0.14, 0.25, decay=8),
        "sfx_boss_defeat": tone(300, 0.25, 0.32, decay=6, slide=-500) + tone(160, 0.35, 0.3, decay=5, slide=-160),
    }
    for name, samples in sfx.items():
        write_wav(AUDIO / f"{name}.wav", samples)
    print(f"wrote 3 music loops (WAV) and {len(sfx)} SFX to {AUDIO}")


if __name__ == "__main__":
    main()
