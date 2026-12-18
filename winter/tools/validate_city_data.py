#!/usr/bin/env python3
"""Validate converted map data without importing a Godot scene."""
import json
import math
import struct
from pathlib import Path

root = Path(__file__).resolve().parents[1] / 'assets' / 'city'
with (root / 'map.json').open(encoding='utf-8') as handle:
    data = json.load(handle)
assert data['format'] == 1 and data['size_m'] == 8000 and data['segments'] == 1280
raw = (root / 'heights.bin').read_bytes()
assert len(raw) == (data['segments'] + 1) ** 2 * 4
mask = (root / 'road_dirt.bin').read_bytes()
assert len(mask) == (data['segments'] + 1) ** 2
assert set(mask) == {0, 1} and sum(mask) == 20863
heights = struct.iter_unpack('<f', raw)
assert all(math.isfinite(item[0]) for item in heights)
assert len(data['cities']) == 6
assert data['chains'] and all(len(c['x']) == len(c['y']) == len(c['z']) and len(c['x']) > 1 for c in data['chains'])
assert [r['type'] for r in data['roads']] == [
    'highway', 'country', 'street', 'junction', 'crosswalk', 'pavement', 'park'
]
for road in data['roads']:
    vertices = len(road['positions']) // 3
    assert vertices and len(road['positions']) == vertices * 3
    assert len(road['normals']) in (0, vertices * 3)
    assert len(road['uv']) in (0, vertices * 2)
    assert len(road['indices']) % 3 == 0
    assert all(isinstance(i, int) and 0 <= i < vertices for i in road['indices'])
assert [b['type'] for b in data['buildings']] == ['building', 'roof', 'mast']
assert sum(len(b['instances']) for b in data['buildings']) == 1972
assert all(len(item) == 13 and all(math.isfinite(v) for v in item)
           for group in data['buildings'] + data['nature'] for item in group['instances'])
counts = {}
for group in data['nature']:
    counts[group['type']] = counts.get(group['type'], 0) + len(group['instances'])
assert counts['pine'] + counts['broadleaf'] == 53915
assert counts['rock'] == 5500 and counts['bush'] == 8215
print('city data: PASS; 6 towns, 7 road meshes, 1972 building parts, 53915 trees')
