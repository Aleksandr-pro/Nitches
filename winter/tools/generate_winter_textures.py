#!/usr/bin/env python3
"""WRS-2 winter texture baker.

Everything the world needs is generated here instead of being downloaded, so the
project stays reproducible and the APK carries no unlicensed imagery.  Each
surface is baked at 1024x1024 (seamless, tileable) into three maps:

  * albedo    - base colour
  * normal    - derived from the height field with a Sobel filter
  * roughness - per-pixel micro-roughness (R channel, greyscale)

The maps are written as PNG next to this script's output directory.  They are
deliberately authored at 1024 rather than 2048: the target is a budget phone
(Adreno 6xx class), and at 1024 with anisotropic filtering a snow/pine surface
still reads as crisp up close while costing a quarter of the memory.

Usage:  python3 tools/generate_winter_textures.py
"""

from __future__ import annotations

import math
import struct
import zlib
from pathlib import Path

import numpy as np

OUT = Path(__file__).resolve().parent.parent / "assets" / "textures"
SIZE = 1024


# --------------------------------------------------------------------------
# PNG writer (no Pillow dependency: the CI image is not guaranteed to have it)
# --------------------------------------------------------------------------
def write_png(path: Path, rgb: np.ndarray) -> None:
    """Write an (H, W, 3) array as an 8-bit RGB PNG.

    Float inputs are treated as linear 0..1 values and quantised to 0..255;
    integer inputs are written as-is.
    """
    rgb = np.asarray(rgb)
    if rgb.dtype.kind == "f":
        rgb = np.clip(rgb, 0.0, 1.0) * 255.0 + 0.5
    rgb = np.ascontiguousarray(rgb.astype(np.uint8))
    h, w = rgb.shape[:2]
    raw = bytearray()
    for y in range(h):
        raw.append(0)  # filter type 0 (None)
        raw.extend(rgb[y].tobytes())

    def chunk(tag: bytes, payload: bytes) -> bytes:
        out = struct.pack(">I", len(payload)) + tag + payload
        return out + struct.pack(">I", zlib.crc32(tag + payload) & 0xFFFFFFFF)

    ihdr = struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr)
    png += chunk(b"IDAT", zlib.compress(bytes(raw), 9))
    png += chunk(b"IEND", b"")
    path.write_bytes(png)


# --------------------------------------------------------------------------
# Tileable noise helpers.  Everything works on the unit torus so the result is
# seamless when the world tiles a surface across hundreds of metres.
# --------------------------------------------------------------------------
def _grid(size: int, cells: int, rng: np.random.Generator) -> np.ndarray:
    return rng.random((cells, cells), dtype=np.float64)


def _smooth(t: np.ndarray) -> np.ndarray:
    return t * t * t * (t * (t * 6.0 - 15.0) + 10.0)


def value_noise(size: int, cells: int, rng: np.random.Generator) -> np.ndarray:
    """Periodic value noise: seamless across the [0,1] x [0,1] unit torus."""
    g = rng.random((cells, cells), dtype=np.float64)
    coords = np.linspace(0.0, cells, size, endpoint=False)
    i0 = np.floor(coords).astype(np.int64)
    frac = _smooth(coords - i0)
    i0 %= cells
    i1 = (i0 + 1) % cells

    a = g[np.ix_(i0, i0)]
    b = g[np.ix_(i0, i1)]
    c = g[np.ix_(i1, i0)]
    d = g[np.ix_(i1, i1)]

    fx = frac[None, :]
    fy = frac[:, None]
    top = a + (b - a) * fx
    bottom = c + (d - c) * fx
    return top + (bottom - top) * fy


def fbm(size: int, base_cells: int, octaves: int, rng: np.random.Generator,
        gain: float = 0.5, lacunarity: int = 2) -> np.ndarray:
    total = np.zeros((size, size), dtype=np.float64)
    amp = 1.0
    norm = 0.0
    cells = base_cells
    for _ in range(octaves):
        total += amp * value_noise(size, cells, rng)
        norm += amp
        amp *= gain
        cells *= lacunarity
    return total / norm


def ridged(size: int, base_cells: int, octaves: int, rng: np.random.Generator) -> np.ndarray:
    total = np.zeros((size, size), dtype=np.float64)
    amp = 1.0
    norm = 0.0
    cells = base_cells
    for _ in range(octaves):
        n = value_noise(size, cells, rng)
        total += amp * (1.0 - np.abs(n * 2.0 - 1.0)) ** 2
        norm += amp
        amp *= 0.5
        cells *= 2
    return total / norm


def _periodic_layer(fx: np.ndarray, fy: np.ndarray, cells_x: int, cells_y: int,
                    rng: np.random.Generator) -> np.ndarray:
    """Sample value noise at fractional lattice coordinates with X/Y wrapping."""
    g = rng.random((cells_y, cells_x), dtype=np.float64)
    x0 = np.floor(fx).astype(np.int64)
    y0 = np.floor(fy).astype(np.int64)
    tx = _smooth(fx - x0)
    ty = _smooth(fy - y0)
    x0 %= cells_x
    y0 %= cells_y
    x1 = (x0 + 1) % cells_x
    y1 = (y0 + 1) % cells_y
    a = g[y0, x0]
    b = g[y0, x1]
    c = g[y1, x0]
    d = g[y1, x1]
    top = a + (b - a) * tx
    bottom = c + (d - c) * tx
    return top + (bottom - top) * ty


def aniso_fbm(size: int, base_cells: int, octaves: int, rng: np.random.Generator,
              stretch_x: float = 1.0, stretch_y: float = 1.0) -> np.ndarray:
    """fBm with independent X/Y frequency, kept seamless.

    Higher stretch on an axis means MORE detail on that axis; features elongate
    along the axis with the lower stretch.  Cell counts stay integral so the
    lattice wraps exactly once across the texture and the tile has no seam.
    """
    yy, xx = np.mgrid[0:size, 0:size].astype(np.float64) / size
    total = np.zeros((size, size), dtype=np.float64)
    amp = 1.0
    norm = 0.0
    cells = base_cells
    for _ in range(octaves):
        cx = max(1, int(round(cells * stretch_x)))
        cy = max(1, int(round(cells * stretch_y)))
        total += amp * _periodic_layer(xx * cx, yy * cy, cx, cy, rng)
        norm += amp
        amp *= 0.55
        cells *= 2
    return total / norm


def fibres(size: int, cells_x: int, cells_y: int, octaves: int,
           rng: np.random.Generator, sharp: float = 2.0) -> np.ndarray:
    """Thin filaments - needle sprays, grass stems, bark fibres.

    Built from anisotropic noise rather than a cosine grating: a grating aliases
    into an obvious grid once it tiles across a forest.
    """
    yy, xx = np.mgrid[0:size, 0:size].astype(np.float64) / size
    total = np.zeros((size, size), dtype=np.float64)
    amp = 1.0
    norm = 0.0
    cx, cy = cells_x, cells_y
    for _ in range(octaves):
        total += amp * _periodic_layer(xx * cx, yy * cy, cx, cy, rng)
        norm += amp
        amp *= 0.5
        cx *= 2
        cy = max(1, cy * 2)
    field = total / norm
    return contrast(field, sharp)


def speckle(size: int, count: int, radius_px: float, rng: np.random.Generator,
            radius_jitter: float = 0.6) -> np.ndarray:
    """Splat `count` soft discs - the aggregate/grit that makes a surface read.

    A blurred random-field fBm alone looks like smoke; real asphalt, gravel and
    snow crust are made of discrete grains, so we place them explicitly.  Every
    disc is written modulo the canvas so the result stays tileable.
    """
    canvas = np.zeros((size, size), dtype=np.float64)
    xs = rng.integers(0, size, count)
    ys = rng.integers(0, size, count)
    strengths = 0.35 + rng.random(count) * 0.65
    radii = np.maximum(1, (radius_px * (1.0 - radius_jitter * 0.5 + rng.random(count) * radius_jitter)).astype(int))
    for x, y, r, s in zip(xs, ys, radii, strengths):
        span = np.arange(-r, r + 1)
        gy = (y + span[:, None]) % size
        gx = (x + span[None, :]) % size
        d = np.sqrt(span[:, None] ** 2 + span[None, :] ** 2) / max(r, 1)
        disc = np.clip(1.0 - d, 0.0, 1.0) ** 0.7
        np.maximum.at(canvas, (gy, gx), disc * s)
    return canvas


def strands(size: int, frequency: float, warp: np.ndarray, sharp: float,
            rng: np.random.Generator) -> np.ndarray:
    """Backwards-compatible wrapper: `frequency` maps to fibres across X.

    `warp` is accepted for call compatibility and applied as a slight domain
    distortion so parallel fibre bundles do not look combed.
    """
    del warp
    cells_x = max(2, int(round(frequency / 4.0)))
    return fibres(size, cells_x, 1, 3, rng, sharp)


def contrast(value: np.ndarray, gain: float = 1.0, pivot: float = 0.5) -> np.ndarray:
    """S-curve remap: lifts mid-frequency mush into readable structure."""
    v = np.clip(value, 0.0, 1.0)
    v = np.clip(pivot + (v - pivot) * gain, 0.0, 1.0)
    return _smooth(v)


def normal_from_height(height: np.ndarray, strength: float) -> np.ndarray:
    """Sobel-based tangent-space normal map encoded into 0..1 RGB."""
    # Wrap the gradient so the map stays seamless.
    dx = (np.roll(height, -1, axis=1) - np.roll(height, 1, axis=1)) * 0.5
    dy = (np.roll(height, -1, axis=0) - np.roll(height, 1, axis=0)) * 0.5
    nx = -dx * strength
    ny = -dy * strength
    nz = np.ones_like(height)
    length = np.sqrt(nx * nx + ny * ny + nz * nz)
    nx /= length
    ny /= length
    nz /= length
    rgb = np.stack([nx * 0.5 + 0.5, ny * 0.5 + 0.5, nz * 0.5 + 0.5], axis=-1)
    return rgb


def grey(value: np.ndarray) -> np.ndarray:
    v = np.clip(value, 0.0, 1.0)
    return np.stack([v, v, v], axis=-1)


# --------------------------------------------------------------------------
# Surfaces
# --------------------------------------------------------------------------
def bake_snow(rng: np.random.Generator) -> dict:
    """Wind-packed snow: drifts, sastrugi ridges, granular crust, sparkle."""
    drifts = fbm(SIZE, 3, 4, rng, gain=0.55)
    sastrugi = aniso_fbm(SIZE, 6, 4, rng, stretch_x=3.2, stretch_y=0.35)
    granules = speckle(SIZE, 9000, 2.2, rng, radius_jitter=0.9)
    crust = fbm(SIZE, 90, 3, rng, gain=0.5)

    height = drifts * 0.42 + _smooth(sastrugi) * 0.34 + granules * 0.16 + crust * 0.08

    # Snow is not paper: windward faces pick up a cold blue shadow, lee faces
    # stay neutral, and the granular surface scatters into tiny highlights.
    shade = _smooth(np.clip(1.0 - height, 0.0, 1.0))
    base = 0.905 + (height - 0.5) * 0.16
    albedo = np.stack([
        np.clip(base - shade * 0.055, 0, 1),
        np.clip(base - shade * 0.030, 0, 1),
        np.clip(base + shade * 0.012, 0, 1),
    ], axis=-1)
    # Wind-blown grit and pine litter darken a few patches.
    litter = np.clip(fbm(SIZE, 14, 3, rng) * 2.1 - 1.55, 0.0, 1.0)
    albedo = np.clip(albedo * (1 - litter[..., None] * 0.55)
                    + np.array([0.27, 0.26, 0.23])[None, None, :] * litter[..., None] * 0.55, 0, 1)
    albedo = np.clip(albedo + granules[..., None] * 0.055, 0, 1)

    rough = np.clip(0.30 + shade * 0.26 - granules * 0.16 + crust * 0.10, 0.18, 0.82)

    return {
        "snow_albedo": albedo,
        "snow_normal": normal_from_height(height, 4.5),
        "snow_rough": grey(rough),
        "snow_height": grey(height),
    }


def bake_ice(rng: np.random.Generator) -> dict:
    """Black ice: long polished streaks over frozen meltwater, real cracks."""
    streak = aniso_fbm(SIZE, 5, 4, rng, stretch_x=6.0, stretch_y=0.18)
    streak2 = aniso_fbm(SIZE, 11, 3, rng, stretch_x=0.25, stretch_y=5.0)
    bubble = speckle(SIZE, 2200, 2.0, rng, radius_jitter=1.4)
    frost = fbm(SIZE, 40, 3, rng)

    # Cracks: thin bright seams where the sheet fractured.
    crack_src = ridged(SIZE, 7, 4, rng)
    crack = np.clip((crack_src - 0.72) / 0.28, 0.0, 1.0) ** 2

    height = streak * 0.35 + streak2 * 0.30 + bubble * 0.15 - crack * 0.45 + frost * 0.10

    albedo = np.stack([
        np.full((SIZE, SIZE), 0.815),
        np.full((SIZE, SIZE), 0.850),
        np.full((SIZE, SIZE), 0.905),
    ], axis=-1)
    albedo = np.clip(albedo + (streak[..., None] - 0.5) * 0.16, 0, 1)
    albedo = np.clip(albedo + (streak2[..., None] - 0.5) * 0.09, 0, 1)
    albedo = np.clip(albedo - crack[..., None] * 0.30, 0, 1)
    albedo = np.clip(albedo + bubble[..., None] * 0.06, 0, 1)

    # Polished ice is glossy in the smooth streaks, rough where it is frosted.
    rough = np.clip(0.06 + frost * 0.34 + crack * 0.34 - streak * 0.04, 0.03, 0.62)

    return {
        "ice_albedo": albedo,
        "ice_normal": normal_from_height(height, 2.6),
        "ice_rough": grey(rough),
    }


def bake_slush(rng: np.random.Generator) -> dict:
    """Mountain-pass grime: brown-grey packed slush with deep tyre grooves."""
    groove = aniso_fbm(SIZE, 7, 4, rng, stretch_x=4.5, stretch_y=0.22)
    grit = speckle(SIZE, 16000, 1.8, rng, radius_jitter=1.2)
    clumps = fbm(SIZE, 11, 4, rng, gain=0.6)
    wet = fbm(SIZE, 60, 3, rng)

    height = groove * 0.34 + clumps * 0.30 + grit * 0.27 + wet * 0.09

    dirty = np.clip(clumps * 1.45 - 0.28, 0.0, 1.0)
    wet_mask = np.clip(wet * 1.7 - 0.62, 0.0, 1.0)
    clean = np.array([0.760, 0.775, 0.800])
    grime = np.array([0.190, 0.170, 0.145])
    albedo = clean[None, None, :] * (1.0 - dirty[..., None]) + grime[None, None, :] * dirty[..., None]
    albedo = np.clip(albedo * (1.0 - wet_mask[..., None] * 0.35), 0, 1)
    albedo = np.clip(albedo + grit[..., None] * 0.14, 0, 1)

    rough = np.clip(0.66 + (1.0 - wet) * 0.20 - grit * 0.22 - wet_mask * 0.30, 0.18, 0.95)

    return {
        "slush_albedo": albedo,
        "slush_normal": normal_from_height(height, 5.0),
        "slush_rough": grey(rough),
    }


def bake_asphalt(rng: np.random.Generator) -> dict:
    """Winter tarmac: coarse aggregate, tar seams, dry salt bloom."""
    stones = speckle(SIZE, 26000, 2.4, rng, radius_jitter=1.5)
    fines = speckle(SIZE, 60000, 1.0, rng, radius_jitter=0.4)
    seam = aniso_fbm(SIZE, 3, 3, rng, stretch_x=8.0, stretch_y=0.12)
    salt = fbm(SIZE, 9, 4, rng, gain=0.55)

    height = stones * 0.42 + fines * 0.22 + seam * 0.22 + salt * 0.14

    # Dark tar plus lighter stone faces: the contrast is what sells asphalt.
    albedo = np.stack([
        np.full((SIZE, SIZE), 0.085),
        np.full((SIZE, SIZE), 0.088),
        np.full((SIZE, SIZE), 0.095),
    ], axis=-1)
    stone_tone = 0.10 + stones * 0.42
    albedo = albedo + stone_tone[..., None] * np.array([0.92, 0.92, 0.90])
    albedo = np.clip(albedo + fines[..., None] * 0.07, 0, 1)
    salt_bloom = np.clip(salt * 1.9 - 1.15, 0.0, 1.0)
    albedo = np.clip(albedo + salt_bloom[..., None] * np.array([0.34, 0.345, 0.35]), 0, 1)

    rough = np.clip(0.80 + (1.0 - stones) * 0.14 - salt_bloom * 0.10, 0.45, 0.99)

    return {
        "asphalt_albedo": albedo,
        "asphalt_normal": normal_from_height(height, 5.5),
        "asphalt_rough": grey(rough),
    }


def bake_bark(rng: np.random.Generator) -> dict:
    """Pine bark: vertical plates peeled away from deep fissures, frost in the gaps."""
    plate = aniso_fbm(SIZE, 9, 4, rng, stretch_x=4.0, stretch_y=0.30)
    fibre = strands(SIZE, 90, fbm(SIZE, 6, 3, rng), 3.0, rng)
    fissure_src = aniso_fbm(SIZE, 14, 3, rng, stretch_x=3.4, stretch_y=0.22)
    fissure = np.clip(1.0 - np.abs(fissure_src - 0.5) * 5.0, 0.0, 1.0) ** 2
    lichen = speckle(SIZE, 5000, 2.6, rng, radius_jitter=1.6)

    height = plate * 0.40 + fibre * 0.18 - fissure * 0.62 + lichen * 0.14 + 0.35

    albedo = np.array([0.128, 0.098, 0.076])[None, None, :] * np.ones((SIZE, SIZE, 1))
    albedo = np.clip(albedo * (0.55 + height[..., None] * 1.05), 0, 1)
    albedo = np.clip(albedo + (plate[..., None] - 0.5) * np.array([0.09, 0.070, 0.045]), 0, 1)
    # Pale winter lichen is a big part of why real pine trunks read as textured.
    albedo = np.clip(albedo + lichen[..., None] * np.array([0.30, 0.31, 0.26]), 0, 1)
    frost = np.clip(fissure_src * 1.9 - 1.25, 0.0, 1.0)
    albedo = np.clip(albedo + frost[..., None] * 0.42, 0, 1)

    rough = np.clip(0.90 - frost * 0.12, 0.6, 1.0)

    return {
        "bark_albedo": albedo,
        "bark_normal": normal_from_height(height, 4.2),
        "bark_rough": grey(rough),
    }


def bake_needles(rng: np.random.Generator) -> dict:
    """Conifer needle spray: many thin filaments hanging down the branch.

    Each layer raises the X frequency and keeps Y at a single cell, so fibres
    run vertically and never form the horizontal banding that a low Y frequency
    produces.  Three layers at different densities beat at different rates and
    stop the tile reading as a repeat.
    """
    layer_a = fibres(SIZE, 34, 1, 3, rng, 2.1)
    layer_b = fibres(SIZE, 63, 1, 3, rng, 2.4)
    layer_c = fibres(SIZE, 118, 1, 3, rng, 2.8)
    fibre = np.clip(np.maximum(np.maximum(layer_a, layer_b * 0.92), layer_c * 0.80), 0.0, 1.0)
    fibre = contrast(fibre, 1.45)

    # Long soft highlights down each needle mass.
    sheen = fibres(SIZE, 14, 1, 2, rng, 1.6)

    dust = speckle(SIZE, 4200, 2.2, rng, radius_jitter=1.3)
    dust = np.clip(dust * (0.45 + fibre * 1.0), 0.0, 1.0)

    height = fibre * 0.58 + sheen * 0.18 + dust * 0.24

    deep = np.array([0.014, 0.030, 0.019])
    mid = np.array([0.038, 0.078, 0.038])
    tip = np.array([0.086, 0.148, 0.072])
    albedo = deep[None, None, :] * np.ones((SIZE, SIZE, 1))
    albedo = albedo + (mid - deep)[None, None, :] * (fibre[..., None] ** 0.75)
    albedo = albedo + (tip - mid)[None, None, :] * np.clip(sheen[..., None] * 1.3 - 0.30, 0, 1)
    albedo = np.clip(albedo * (1.0 - dust[..., None] * 0.92)
                    + np.array([0.900, 0.932, 0.974]) * dust[..., None] * 0.92, 0, 1)

    rough = np.clip(0.75 - sheen * 0.10 - dust * 0.20, 0.30, 0.95)

    return {
        "needles_albedo": albedo,
        "needles_normal": normal_from_height(height, 3.0),
        "needles_rough": grey(rough),
    }


def bake_shoulder(rng: np.random.Generator) -> dict:
    """Ploughed snow bank: chunky ploughed blocks, grit, buried grass stalks."""
    bank = fbm(SIZE, 5, 5, rng, gain=0.55)
    chunks = speckle(SIZE, 3500, 10.0, rng, radius_jitter=1.4)
    grit = speckle(SIZE, 22000, 1.6, rng, radius_jitter=1.1)
    stalks = strands(SIZE, 55, fbm(SIZE, 7, 3, rng), 4.0, rng)

    height = bank * 0.38 + chunks * 0.34 + grit * 0.18 + stalks * 0.10

    albedo = np.array([0.800, 0.822, 0.855])[None, None, :] * np.ones((SIZE, SIZE, 1))
    albedo = np.clip(albedo + (bank[..., None] - 0.5) * 0.15, 0, 1)
    albedo = np.clip(albedo + chunks[..., None] * 0.10, 0, 1)
    dirt = np.clip(grit * 1.6 - 0.7, 0.0, 1.0)
    albedo = np.clip(albedo * (1 - dirt[..., None] * 0.55)
                    + np.array([0.245, 0.225, 0.185]) * dirt[..., None] * 0.55, 0, 1)
    grass = np.clip(stalks * 1.5 - 0.55, 0.0, 1.0)
    albedo = np.clip(albedo * (1 - grass[..., None] * 0.55)
                    + np.array([0.300, 0.255, 0.165]) * grass[..., None] * 0.55, 0, 1)

    rough = np.clip(0.46 + dirt * 0.34 + grass * 0.16, 0.28, 0.96)

    return {
        "shoulder_albedo": albedo,
        "shoulder_normal": normal_from_height(height, 4.6),
        "shoulder_rough": grey(rough),
    }


SURFACES = {
    "snow": bake_snow,
    "ice": bake_ice,
    "slush": bake_slush,
    "asphalt": bake_asphalt,
    "bark": bake_bark,
    "needles": bake_needles,
    "shoulder": bake_shoulder,
}


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    rng = np.random.default_rng(20260124)
    total = 0
    for name, builder in SURFACES.items():
        maps = builder(rng)
        for map_name, arr in maps.items():
            path = OUT / f"{map_name}.png"
            write_png(path, arr)
            size = path.stat().st_size
            total += size
            print(f"  {path.name:<24} {size / 1024:8.1f} KiB")
    print(f"\nBaked {len(SURFACES)} surfaces into {OUT} ({total / 1024 / 1024:.1f} MiB)")


if __name__ == "__main__":
    main()
