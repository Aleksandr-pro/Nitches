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
    world can never fold onto itself);
  * the ruts are grooves a car of this track actually fits into, on every road
    width the biomes use, and the ruts are not deeper than the wheel radius -
    a groove deeper than that is a trench.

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

# Ruts, mirroring road_network.gd and vehicle.gd.
BIOME_HALF_WIDTH = [4.6, 4.2, 5.6, 5.6, 5.0]
BIOME_NAMES = ["forest", "pass", "fields", "lake", "village"]
RUT_DEPTH = [0.034, 0.052, 0.006, 0.030, 0.004]
RUT_WHEEL_HALF = 0.81          # half the car's 1.62 m track
RUT_WIDTH = 0.34               # half width of a groove at the top
RUT_DRIFT = 0.16
WHEEL_RADIUS = 0.335
CAR_HALF_WIDTH = 0.90          # a car's mirrors are the widest thing on it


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

    # --- ruts ---------------------------------------------------------------
    # Four grooves per carriageway: two lanes, each with its own pair of wheel
    # tracks. The thing that must hold is that a car's 1.62 m track matches a
    # lane's pair, so its wheels sit in the grooves rather than straddling them.
    for biome, half_width in enumerate(BIOME_HALF_WIDTH):
        lane = half_width * 0.5
        grooves = sorted(
            lane_side * lane + wheel_side * RUT_WHEEL_HALF
            for lane_side in (-1.0, 1.0)
            for wheel_side in (-1.0, 1.0)
        )
        within_lane = grooves[1] - grooves[0]          # one lane's pair
        across_centre = grooves[2] - grooves[1]        # the two lanes' inner grooves
        name = BIOME_NAMES[biome]
        print(f"ruts {name:8s}: {grooves[0]:+.2f} {grooves[1]:+.2f} "
              f"{grooves[2]:+.2f} {grooves[3]:+.2f} m, "
              f"wheel track {within_lane:.2f} m, lanes {across_centre:.2f} m apart")
        if abs(within_lane - RUT_WHEEL_HALF * 2.0) > 0.01:
            failures.append(
                f"{name}: a lane's grooves are {within_lane:.2f} m apart, not the "
                f"{RUT_WHEEL_HALF * 2.0:.2f} m of the car's track")
        # The car has to fit its lane at all: mirror to mirror, inside the edge.
        if lane + CAR_HALF_WIDTH > half_width + 0.01:
            failures.append(
                f"{name}: a {CAR_HALF_WIDTH * 2:.1f} m car does not fit a "
                f"{half_width * 2:.1f} m road")
        # Nothing forces the two lanes' grooves together, but if they land close
        # enough the four grooves read as one wide smear rather than two lanes.
        if across_centre < 2.0:
            failures.append(
                f"{name}: the two lanes are only {across_centre:.2f} m apart")
    # A rut deeper than half the wheel radius would swallow the tyre.
    for biome, depth in enumerate(RUT_DEPTH):
        if depth >= WHEEL_RADIUS * 0.5:
            failures.append(
                f"{BIOME_NAMES[biome]}: ruts {depth * 100:.1f} cm deep against a "
                f"{WHEEL_RADIUS * 100:.0f} cm wheel")
    # The wander must stay well inside the gap to the neighbouring groove. The
    # gap is one wheel track (1.62 m) between a lane's pair and two half widths
    # minus that across the centre; the tighter of the two is the lane's, so
    # anything up to a quarter of it keeps the grooves distinct and a wheel
    # following a rut inside its own lane.
    if RUT_DRIFT > RUT_WHEEL_HALF * 0.5:
        failures.append(
            f"rut wander of {RUT_DRIFT:.2f} m moves a groove towards the next one")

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
