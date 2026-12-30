#!/usr/bin/env python3
"""Curate the CC0 Ninja Adventure OGG audio set shipped by Wickhaven's Last Light.

The active game art was replaced by the ArMM1998 kit, but the compact OGG Vorbis music/SFX
set remains sourced from the Ninja Adventure pack. This script touches only audio files and
the `audio` section of `curation_manifest.json`; it never rewrites the ArMM1998 art outputs.

Usage:
    python3 apps/wickhaven/tools/curate_audio.py <path-to-Ninja-Adventure-Asset-Pack> [--out DIR]

Reads only the selected music/SFX files from the full pack (never committed), transcodes
them deterministically to compact mono 32 kHz OGG Vorbis, and records source paths/hashes
and output sizes/hashes in `curation_manifest.json`.

Source pack: "Ninja Adventure - Asset Pack" by Pixel-Boy + AAA, CC0 1.0
https://pixel-boy.itch.io/ninja-adventure-asset-pack
"""
from __future__ import annotations

import hashlib
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def build_audio(pack: Path, audio_out: Path) -> dict[str, dict[str, object]]:
    """Transcode selected music and SFX to compact OGG Vorbis; return manifest entries."""
    audio_out.mkdir(parents=True, exist_ok=True)
    music_src = {
        "music_title": "Audio/Musics/26 - Lost Village.ogg",
        "music_village": "Audio/Musics/4 - Village.ogg",
        "music_field": "Audio/Musics/23 - Road.ogg",
        "music_dungeon": "Audio/Musics/21 - Dungeon.ogg",
        "music_boss": "Audio/Musics/17 - Fight.ogg",
        "music_ending": "Audio/Musics/8 - End Theme.ogg",
    }
    sfx_src = {
        "sfx_sword": "Audio/Sounds/Whoosh & Slash/Slash2.wav",
        "sfx_spin": "Audio/Sounds/Whoosh & Slash/Sword2.wav",
        "sfx_hit": "Audio/Sounds/Hit & Impact/Hit1.wav",
        "sfx_hurt": "Audio/Sounds/Hit & Impact/Hit3.wav",
        "sfx_break": "Audio/Sounds/Hit & Impact/Impact.wav",
        "sfx_shield_block": "Audio/Sounds/Hit & Impact/Hit5.wav",
        "sfx_parry": "Audio/Sounds/Hit & Impact/Hit6.wav",
        "sfx_pickup": "Audio/Sounds/Bonus/Coin.wav",
        "sfx_chest": "Audio/Sounds/Bonus/Bonus2.wav",
        "sfx_door": "Audio/Sounds/Menu/Accept3.wav",
        "sfx_locked": "Audio/Sounds/Menu/Cancel.wav",
        "sfx_menu": "Audio/Sounds/Menu/Menu6.wav",
        "sfx_flare_toss": "Audio/Sounds/Jump & Bounce/Bounce.wav",
        "sfx_flare_bounce": "Audio/Sounds/Jump & Bounce/Bounce2.wav",
        "sfx_flare_explode": "Audio/Sounds/Elemental/Explosion.wav",
        "sfx_brazier": "Audio/Sounds/Elemental/Fire2.wav",
        "sfx_heal": "Audio/Sounds/Magic & Skill/Heal.wav",
        "sfx_secret": "Audio/Jingles/Secret1.wav",
        "sfx_boss_defeat": "Audio/Sounds/Elemental/Explosion2.wav",
        "sfx_victory": "Audio/Jingles/Success1.wav",
        "sfx_alert": "Audio/Sounds/Alert/Alert.wav",
        "sfx_splash": "Audio/Sounds/Elemental/WaterDrop.wav",
        "sfx_gameover": "Audio/Jingles/GameOver.wav",
    }
    entries: dict[str, dict[str, object]] = {}
    for name, rel in music_src.items():
        src = pack / rel
        if not src.exists():
            raise FileNotFoundError(rel)
        dst = audio_out / f"{name}.ogg"
        # Loop-friendly compact mono OGG: 32 kHz, Vorbis q1. Mono keeps six loops ~1.4 MB.
        subprocess.run([
            "ffmpeg", "-y", "-loglevel", "error", "-i", str(src),
            "-map_metadata", "-1", "-fflags", "+bitexact", "-flags:a", "+bitexact",
            "-ac", "1", "-ar", "32000", "-c:a", "libvorbis", "-q:a", "1",
            "-serial_offset", "1", str(dst),
        ], check=True)
        entries[name] = {
            "source": rel,
            "source_sha256": sha256(src),
            "bytes": dst.stat().st_size,
            "sha256": sha256(dst),
        }
    for name, rel in sfx_src.items():
        src = pack / rel
        if not src.exists():
            raise FileNotFoundError(rel)
        dst = audio_out / f"{name}.ogg"
        args = [
            "ffmpeg", "-y", "-loglevel", "error", "-i", str(src),
            "-map_metadata", "-1", "-fflags", "+bitexact", "-flags:a", "+bitexact",
        ]
        # Trim over-long brazier/secret/game-over stings to keep loops short and tiny.
        if name == "sfx_brazier":
            args += ["-t", "0.75"]
        elif name in ("sfx_secret", "sfx_gameover"):
            args += ["-t", "1.4"]
        args += [
            "-ac", "1", "-ar", "32000", "-c:a", "libvorbis", "-q:a", "1",
            "-serial_offset", "1", str(dst),
        ]
        subprocess.run(args, check=True)
        entries[name] = {
            "source": rel,
            "source_sha256": sha256(src),
            "bytes": dst.stat().st_size,
            "sha256": sha256(dst),
        }
    return entries


def main() -> None:
    if len(sys.argv) < 2:
        print(__doc__)
        raise SystemExit(2)
    pack = Path(sys.argv[1]).resolve()
    out_root = ROOT / "project" / "assets"
    if "--out" in sys.argv:
        out_root = Path(sys.argv[sys.argv.index("--out") + 1]).resolve()
    out_root.mkdir(parents=True, exist_ok=True)

    audio_entries = build_audio(pack, out_root / "audio")
    manifest_path = out_root / "curation_manifest.json"
    manifest: dict[str, object] = {}
    if manifest_path.exists():
        manifest = json.loads(manifest_path.read_text())
    manifest["audio"] = audio_entries
    manifest["audio_pack"] = {
        "pack": "Ninja Adventure - Asset Pack",
        "authors": "Pixel-Boy + AAA",
        "license": "CC0 1.0 Universal",
        "source_url": "https://pixel-boy.itch.io/ninja-adventure-asset-pack",
    }
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n")
    total = sum(int(e["bytes"]) for e in audio_entries.values())
    print(f"curated {len(audio_entries)} OGG audio files to {out_root / 'audio'} ({total/1024:.0f} KiB)")


if __name__ == "__main__":
    main()
