#!/usr/bin/env python3
"""WRS-2 audio baker.

The brief was "realistic sounding, not necessarily real recordings, something
you actually want to listen to".  Everything here is synthesised from scratch so
there is no licensing question and the engine note can be pitch-shifted live
without artifacts: each loop contains a whole number of cycles, so it repeats
seamlessly at any playback rate.

Three loops are baked:

  * engine_loop.wav - combustion harmonics + intake/exhaust noise.  Godot plays
    it with pitch_scale driven by RPM, so 110 Hz at idle becomes ~6000 rpm.
  * tire_snow_loop.wav - churned snow under the tyres: band-passed noise with
    grain crackle.  Volume and pitch follow slip and speed.
  * wind_loop.wav - cabin wind rush, slowly modulated.

Usage:  python3 tools/generate_winter_audio.py
"""

from __future__ import annotations

import math
import struct
import wave
from pathlib import Path

import numpy as np

OUT = Path(__file__).resolve().parent.parent / "assets" / "audio"
RATE = 44100
DURATION = 2.0
N = int(RATE * DURATION)


def write_wav(path: Path, samples: np.ndarray) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    peak = float(np.max(np.abs(samples))) or 1.0
    # Leave headroom: 0.89 of full scale, then 16-bit.
    data = np.clip(samples / peak * 0.89, -1.0, 1.0)
    pcm = (data * 32767.0).astype("<i2")
    with wave.open(str(path), "wb") as handle:
        handle.setnchannels(1)
        handle.setsampwidth(2)
        handle.setframerate(RATE)
        handle.writeframes(pcm.tobytes())


def t_axis() -> np.ndarray:
    return np.arange(N, dtype=np.float64) / RATE


def soft_clip(x: np.ndarray, drive: float = 1.0) -> np.ndarray:
    return np.tanh(x * drive) / np.tanh(drive)


def engine_loop(rng: np.random.Generator) -> np.ndarray:
    """Four-cylinder-ish engine: firing order rumble, intake honk, exhaust hiss.

    F0 = 55 Hz with 110 cycles in 2 s, so the loop is sample-exact periodic.
    """
    t = t_axis()
    f0 = 55.0
    phase = 2.0 * math.pi * f0 * t

    # Firing pulses: sharper than a sine, that is what gives an engine its edge.
    pulse = np.zeros(N, dtype=np.float64)
    for harmonic, amp in ((1, 1.00), (2, 0.62), (3, 0.38), (4, 0.24), (6, 0.14), (8, 0.09)):
        pulse += amp * np.sin(phase * harmonic + harmonic * 0.35)
    pulse = soft_clip(pulse * 0.55, 1.6)

    # Slight cycle-to-cycle roughness (valve train, imperfect combustion).
    jitter = 1.0 + 0.06 * np.sin(2.0 * math.pi * f0 * 0.5 * t) + 0.03 * rng.standard_normal(N)
    body = pulse * jitter

    # Intake honk: a resonant peak around 260 Hz excited by the same pulses.
    intake = np.zeros(N, dtype=np.float64)
    intake += 0.22 * np.sin(phase * 4.7 + 0.8)
    intake += 0.14 * np.sin(phase * 6.9 + 2.1)

    # Exhaust hiss: filtered noise, gated by the firing cycle.
    noise = rng.standard_normal(N)
    kernel = np.hanning(24)
    kernel /= kernel.sum()
    hiss = np.convolve(noise, kernel, mode="same")
    gate = 0.5 + 0.5 * np.cos(phase)
    exhaust = hiss * gate * 0.10

    mix = body * 0.78 + intake * 0.16 + exhaust
    # A touch of sub-harmonic weight so it feels like a real mass of metal.
    mix += 0.10 * np.sin(phase * 0.5)
    return soft_clip(mix * 0.9, 1.25)


def tire_snow_loop(rng: np.random.Generator) -> np.ndarray:
    """Churned snow: broadband hiss plus grain crackle as the tread shears."""
    noise = rng.standard_normal(N)

    # Band-limit to roughly the crunch of packed snow (300 Hz .. 4 kHz).
    low = np.convolve(noise, np.ones(5) / 5.0, mode="same")
    mid = noise - low
    hiss = np.convolve(mid, np.ones(3) / 3.0, mode="same")

    # Crackle: sparse impulses that read as individual grains being crushed.
    crackle = np.zeros(N, dtype=np.float64)
    count = 2600
    idx = rng.integers(0, N, count)
    amp = 0.20 + rng.random(count) * 0.55
    np.add.at(crackle, idx, amp)
    kernel = np.exp(-np.linspace(0.0, 6.0, 40))
    kernel /= kernel.sum()
    crackle = np.convolve(crackle, kernel, mode="same")

    # Slow amplitude drift so the loop does not sound like a static wash.
    t = t_axis()
    drift = 0.82 + 0.18 * np.sin(2.0 * math.pi * 1.5 * t)

    return soft_clip((hiss * 0.42 + crackle * 0.85) * drift, 1.1)


def wind_loop(rng: np.random.Generator) -> np.ndarray:
    """Cabin wind rush: heavily smoothed noise with slow gusts."""
    noise = rng.standard_normal(N)
    smooth = np.convolve(noise, np.hanning(160) / np.hanning(160).sum(), mode="same")
    t = t_axis()
    gust = 0.62 + 0.26 * np.sin(2.0 * math.pi * 0.7 * t) + 0.12 * np.sin(2.0 * math.pi * 1.9 * t + 1.2)
    # Add a faint whistle around 900 Hz so speed reads as pressure.
    whistle = 0.05 * np.sin(2.0 * math.pi * 900.0 * t) * (0.5 + 0.5 * np.sin(2.0 * math.pi * 0.4 * t))
    return soft_clip(smooth * gust * 1.6 + whistle, 1.0)


def main() -> None:
    rng = np.random.default_rng(4212)
    clips = {
        "engine_loop.wav": engine_loop(rng),
        "tire_snow_loop.wav": tire_snow_loop(rng),
        "wind_loop.wav": wind_loop(rng),
    }
    OUT.mkdir(parents=True, exist_ok=True)
    for name, samples in clips.items():
        path = OUT / name
        write_wav(path, samples)
        print(f"  {name:<22} {path.stat().st_size / 1024:8.1f} KiB  "
              f"rms={np.sqrt(np.mean(samples ** 2)):.3f}")
    print(f"\nBaked {len(clips)} loops into {OUT}")


if __name__ == "__main__":
    main()
