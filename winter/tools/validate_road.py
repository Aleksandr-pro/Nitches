#!/usr/bin/env python3
"""Validate the endless road's geometry invariants.

The Godot tests can only run inside the editor, which needs a Godot install and
a 6-minute CI round trip. But the road is pure maths, so its invariants can be
checked here in under a second, from the same constants the GDScript uses.

This file is the source of truth for the road's *shape*; road_network.gd mirrors
its constants. tools/validate_road.py runs in CI on every commit, and fails the
build if the road ever becomes un-drivable.

Invariants:
  * forward/backward integration is exactly invertible (so the road behind the
    player is the same road when they turn around);
  * no corner tighter than MIN_RADIUS;
  * no gradient above 10% (a ploughed winter road cannot exceed this);
  * elevation stays inside a fixed band over 120 km (no drift);
  * distant sections never come close to each other (no self-crossing, so the
    world can never fold onto itself).

Usage: python3 winter/tools/validate_road.py
"""

from __future__ import annotations

import math
import sys

SECTION_LENGTH = 600.0
POINT_SPACING = 10.0
INTERVALS = 60
MIN_RADIUS = 55.0
MAX_GRADIENT = 0.10
SECTIONS_TO_CHECK = 200


def make_noise(seed: int, frequency: float, octaves: int) -> list[tuple[float, float, float]]:
    """Deterministic stand-in for FastNoiseLite's octave sum."""
    import random

    rng = random.Random(seed)
    terms: list[tuple[float, float, float]] = []
    for octave in range(octaves):
        f = frequency * (2**octave) * 2 * math.pi
        amplitude = 0.45**octave
        terms.append((f, rng.random() * 2 * math.pi, amplitude))
    return terms


class Noise:
    def __init__(self, seed: int, frequency: float, octaves: int) -> None:
        self.terms = make_noise(seed, frequency, octaves)
        self.total = sum(amplitude for _, _, amplitude in self.terms) or 1.0

    def at(self, x: float) -> float:
        return sum(math.sin(x * f + phase) * a for f, phase, a in self.terms) / self.total


CURVE = Noise(20260124 + 11, 0.055, 3)
HEIGHT_A = Noise(20260124 + 22, 0.00014, 2)
HEIGHT_B = Noise(20260124 + 33, 0.00045, 2)


def curvature(s: float) -> float:
    return CURVE.at(s) / MIN_RADIUS


def height(s: float) -> float:
    return HEIGHT_A.at(s) * 42.0 + HEIGHT_B.at(s) * 11.0


def advance(pos: tuple[float, float], heading: float, index: int) -> tuple[tuple[float, float], float]:
    s0 = index * SECTION_LENGTH
    for step in range(INTERVALS):
        mid = s0 + (step + 0.5) * POINT_SPACING
        heading += curvature(mid) * POINT_SPACING
        pos = (pos[0] + math.sin(heading) * POINT_SPACING,
               pos[1] + math.cos(heading) * POINT_SPACING)
    return pos, heading


def retreat(pos: tuple[float, float], heading: float, index: int) -> tuple[tuple[float, float], float]:
    s0 = index * SECTION_LENGTH
    for step in range(INTERVALS - 1, -1, -1):
        mid = s0 + (step + 0.5) * POINT_SPACING
        pos = (pos[0] - math.sin(heading) * POINT_SPACING,
               pos[1] - math.cos(heading) * POINT_SPACING)
        heading -= curvature(mid) * POINT_SPACING
    return pos, heading


def main() -> int:
    failures: list[str] = []

    # --- integrate forward, then back, and require exact return -----------
    pos = (0.0, 0.0)
    heading = 0.0
    centres: list[tuple[float, float]] = [pos]
    states: list[tuple[tuple[float, float], float]] = [(pos, heading)]
    for index in range(SECTIONS_TO_CHECK):
        pos, heading = advance(pos, heading, index)
        states.append((pos, heading))
        centres.append(pos)

    back_pos, back_heading = states[-1]
    for index in range(SECTIONS_TO_CHECK - 1, -1, -1):
        back_pos, back_heading = retreat(back_pos, back_heading, index)
    position_error = math.hypot(back_pos[0] - states[0][0][0], back_pos[1] - states[0][0][1])
    heading_error = abs(back_heading - states[0][1])
    print(f"reversibility over {SECTIONS_TO_CHECK * SECTION_LENGTH / 1000:.0f} km: "
          f"{position_error:.6f} m, {heading_error:.6f} rad")
    if position_error > 0.01 or heading_error > 0.001:
        failures.append("forward/backward integration is not invertible")

    # --- curvature ---------------------------------------------------------
    worst_curvature = max(abs(curvature(i * 0.5)) for i in range(60_000))
    radius = 1.0 / worst_curvature if worst_curvature else float("inf")
    print(f"tightest corner: radius {radius:.1f} m (limit {MIN_RADIUS:.0f} m)")
    if radius < MIN_RADIUS - 0.5:
        failures.append(f"corner radius {radius:.1f} m is tighter than {MIN_RADIUS:.0f} m")

    # --- gradient ----------------------------------------------------------
    worst_gradient = 0.0
    worst_at = 0.0
    for i in range(120_000):
        s = i * 0.5
        gradient = abs(height(s + 0.5) - height(s)) / 0.5
        if gradient > worst_gradient:
            worst_gradient = gradient
            worst_at = s
    print(f"steepest gradient: {worst_gradient * 100:.1f}% at s={worst_at / 1000:.1f} km "
          f"(limit {MAX_GRADIENT * 100:.0f}%)")
    if worst_gradient > MAX_GRADIENT:
        failures.append(f"gradient {worst_gradient * 100:.1f}% exceeds {MAX_GRADIENT * 100:.0f}%")

    # --- elevation drift ---------------------------------------------------
    heights = [height(s) for s in (i * 10.0 for i in range(12_000))]
    print(f"elevation band over 120 km: {min(heights):.1f} .. {max(heights):.1f} m "
          f"(relief {max(heights) - min(heights):.1f} m)")
    if max(abs(min(heights)), abs(max(heights))) > 400.0:
        failures.append("elevation drifts outside a plausible mountain band")
    if max(heights) - min(heights) < 40.0:
        failures.append("relief is too flat to read as a mountain road")

    # --- self-crossing -----------------------------------------------------
    minimum = float("inf")
    for i in range(0, SECTIONS_TO_CHECK, 3):
        for j in range(i + 12, SECTIONS_TO_CHECK, 3):
            distance = math.hypot(centres[i][0] - centres[j][0],
                                  centres[i][1] - centres[j][1])
            minimum = min(minimum, distance)
    print(f"closest distant sections: {minimum:.0f} m")
    if minimum < 150.0:
        failures.append(f"road comes within {minimum:.0f} m of itself")

    if failures:
        for reason in failures:
            print(f"FAIL: {reason}", file=sys.stderr)
        return 1
    print("road geometry: all invariants hold")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
