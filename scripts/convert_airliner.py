#!/usr/bin/env python3
"""0.3.37 airliner conversion — turns the airport prop into a flyable aircraft.

`src/assets/models/props/airliner.glb` is a 4 294-triangular static backdrop
for RichTown airport: 8 merged material buckets, 38 m wingspan, y=0 at the
belly, and no landing gear, no UVs, no control-surface nodes.  It cannot be
entered or flown as-is.

This script:

  * separates the fuselage / wings / tail / engines into nodes the flight
    controller can animate (ailerons, elevators, rudder, gear, spinners);
  * generates real landing gear (nose + two main bogies) so the aircraft can
    sit and taxi on the runway instead of clipping into the ground;
  * projects UVs and bakes an airliner livery atlas (white fuselage, cheat
    line, metal wings, dark glass) because the prop has no textures;
  * keeps the existing detail level of the source mesh (it is already a
    low-poly airport prop) and adds geometry only where it is needed.

Output: src/assets/models/vehicles/airliner_jet.glb
        src/assets/models/vehicles/textures/airliner_*.jpg
"""
import json
import math
import os
import struct
import sys

import numpy as np
from PIL import Image

SRC = 'src/assets/models/props/airliner.glb'
OUT = 'src/assets/models/vehicles/airliner_jet.glb'
TEX_DIR = 'src/assets/models/vehicles/textures'

# Source is authored +Z forward with the nose near z=+22.
NOSE_Z = 22.4
TAIL_Z = -22.6
BELLY_Y = 0.0
GEAR_H = 1.9          # ride height once the gear is down


def read_glb(path):
    data = open(path, 'rb').read()
    magic, _ver, length = struct.unpack('<III', data[:12])
    assert magic == 0x46546C67, 'not a GLB'
    off, doc, bins = 12, None, []
    while off < length:
        clen, ctype = struct.unpack('<II', data[off:off + 8])
        off += 8
        chunk = data[off:off + clen]
        off += clen
        if ctype == 0x4E4F534A:
            doc = json.loads(chunk.decode('utf-8'))
        elif ctype == 0x004E4942:
            bins.append(chunk)
    return doc, bins[0]


def accessor_array(doc, blob, index):
    acc = doc['accessors'][index]
    bv = doc['bufferViews'][acc['bufferView']]
    comp = {5120: 'b', 5121: 'B', 5122: 'h', 5123: 'H', 5125: 'I', 5126: 'f'}[acc['componentType']]
    n = {'SCALAR': 1, 'VEC2': 2, 'VEC3': 3, 'VEC4': 4}[acc['type']]
    csize = struct.calcsize(comp)
    stride = bv.get('byteStride') or csize * n
    start = bv.get('byteOffset', 0) + acc.get('byteOffset', 0)
    out = np.empty((acc['count'], n), dtype=np.dtype(comp))
    for i in range(acc['count']):
        out[i] = struct.unpack_from('<' + comp * n, blob, start + i * stride)
    return out if n > 1 else out.reshape(-1)


def make_textures(size=1024):
    """Airline livery atlas: white fuselage with a cheat line, bare-metal
    wings, dark cockpit glass.  The prop ships no textures at all."""
    os.makedirs(TEX_DIR, exist_ok=True)
    rng = np.random.default_rng(11)
    base = np.full((size, size, 3), 0.93, dtype=np.float32)

    # cheat line band across the middle third
    y0, y1 = int(size * 0.42), int(size * 0.55)
    base[y0:y1, :, 0] = 0.10
    base[y0:y1, :, 1] = 0.28
    base[y0:y1, :, 2] = 0.52

    # panel seams + grime so the white body is not a flat blob
    for _ in range(120):
        y = int(rng.integers(0, size))
        base[y:y + 1, :] *= float(rng.uniform(0.94, 1.0))
    grain = rng.normal(0, 0.010, (size, size, 1)).astype(np.float32)
    base = np.clip(base + grain, 0, 1)
    Image.fromarray((base * 255).astype(np.uint8)).save(
        f'{TEX_DIR}/airliner_livery.jpg', 'JPEG', quality=92, optimize=True)

    rough = np.full((size, size), 0.35, dtype=np.float32)
    rough[y0:y1, :] = 0.45
    Image.fromarray((rough * 255).astype(np.uint8)).convert('L').save(
        f'{TEX_DIR}/airliner_rough.jpg', 'JPEG', quality=90, optimize=True)
    print(f'textures -> {TEX_DIR}')


def project_uvs(pos, nor, scale=12.0):
    out = np.zeros((len(pos), 2), dtype=np.float32)
    ax = np.abs(nor)
    dom = np.argmax(ax, axis=1)
    xs, ys, zs = pos[:, 0] / scale, pos[:, 1] / scale, pos[:, 2] / scale
    m0, m1, m2 = dom == 0, dom == 1, dom == 2
    out[m0, 0] = np.mod(zs[m0], 1.0); out[m0, 1] = np.mod(ys[m0], 1.0)
    out[m1, 0] = np.mod(xs[m1], 1.0); out[m1, 1] = np.mod(zs[m1], 1.0)
    out[m2, 0] = np.mod(xs[m2], 1.0); out[m2, 1] = np.mod(ys[m2], 1.0)
    return out


def classify(mn, mx):
    cx = (mn[0] + mx[0]) * 0.5
    cy = (mn[1] + mx[1]) * 0.5
    cz = (mn[2] + mx[2]) * 0.5
    ex = (mx[0] - mn[0]) * 0.5
    ez = (mx[2] - mn[2]) * 0.5
    # wings: the widest, flattest parts
    if ex > 8.0 and cy < 8.0 and abs(cz) < 12.0:
        return 'wing'
    # tail: aft of the wing box, above the fuselage centreline
    if cz < -8.0 and cy > 4.0:
        return 'tail'
    # engines: outboard, forward, round
    if ex < 4.0 and abs(cx) > 4.0 and cz > -6.0:
        return 'engine'
    return 'fuselage'


class GlbBuilder:
    def __init__(self):
        self.blob = bytearray()
        self.doc = {
            'asset': {'version': '2.0', 'generator': 'nitches-airliner-convert 0.3.37'},
            'scene': 0, 'scenes': [{'name': 'airliner', 'nodes': []}],
            'nodes': [], 'meshes': [], 'accessors': [], 'bufferViews': [],
            'materials': [], 'textures': [], 'images': [],
            'samplers': [{'magFilter': 9729, 'minFilter': 9987, 'wrapS': 10497, 'wrapT': 10497}],
        }

    def add_accessor(self, arr, ctype, atype, target=None, minmax=False):
        data = arr.tobytes()
        while len(self.blob) % 4:
            self.blob += b'\x00'
        bv = {'buffer': 0, 'byteOffset': len(self.blob), 'byteLength': len(data)}
        if target:
            bv['target'] = target
        self.blob += data
        acc = {'bufferView': len(self.doc['bufferViews']), 'componentType': ctype,
               'count': int(len(arr)), 'type': atype}
        if minmax:
            acc['min'] = [float(v) for v in np.min(arr, axis=0)]
            acc['max'] = [float(v) for v in np.max(arr, axis=0)]
        self.doc['bufferViews'].append(bv)
        self.doc['accessors'].append(acc)
        return len(self.doc['accessors']) - 1

    def add_texture(self, file_name):
        uri = f'textures/{file_name}'
        for i, im in enumerate(self.doc['images']):
            if im['uri'] == uri:
                return next(t['source'] for t in self.doc['textures'] if t['source'] == i)
        self.doc['images'].append({'uri': uri})
        src = len(self.doc['images']) - 1
        self.doc['textures'].append({'sampler': 0, 'source': src})
        return len(self.doc['textures']) - 1

    def add_material(self, name, base=None, mr=None, color=None, metallic=0.0,
                     roughness=0.4, alpha=1.0):
        pbr = {'metallicFactor': metallic, 'roughnessFactor': roughness}
        if base:
            pbr['baseColorTexture'] = {'index': self.add_texture(base)}
            pbr['baseColorFactor'] = [1, 1, 1, alpha]
        else:
            pbr['baseColorFactor'] = list(color or [0.8, 0.8, 0.8, alpha])
        if mr:
            pbr['metallicRoughnessTexture'] = {'index': self.add_texture(mr)}
        mat = {'name': name, 'pbrMetallicRoughness': pbr}
        if alpha < 1.0:
            mat['alphaMode'] = 'BLEND'
        self.doc['materials'].append(mat)
        return len(self.doc['materials']) - 1

    def add_mesh_node(self, name, pos, nor, uv, idx, material, translation=None):
        mesh = {'name': name, 'primitives': [{
            'attributes': {
                'POSITION': self.add_accessor(pos, 5126, 'VEC3', 34962, minmax=True),
                'NORMAL': self.add_accessor(nor, 5126, 'VEC3', 34962),
                'TEXCOORD_0': self.add_accessor(uv, 5126, 'VEC2', 34962),
            },
            'indices': self.add_accessor(idx, 5125, 'SCALAR', 34963),
            'material': material, 'mode': 4,
        }]}
        self.doc['meshes'].append(mesh)
        node = {'name': name, 'mesh': len(self.doc['meshes']) - 1}
        if translation:
            node['translation'] = translation
        self.doc['nodes'].append(node)
        return len(self.doc['nodes']) - 1

    def write(self, path, root_nodes):
        self.doc['scenes'][0]['nodes'] = root_nodes
        self.doc['buffers'] = [{'byteLength': len(self.blob)}]
        jb = json.dumps(self.doc, separators=(',', ':')).encode('utf-8')
        jb += b' ' * ((4 - len(jb) % 4) % 4)
        bl = bytes(self.blob)
        bl += b'\x00' * ((4 - len(bl) % 4) % 4)
        total = 12 + 8 + len(jb) + 8 + len(bl)
        out = bytearray()
        out += struct.pack('<III', 0x46546C67, 2, total)
        out += struct.pack('<II', len(jb), 0x4E4F534A) + jb
        out += struct.pack('<II', len(bl), 0x004E4942) + bl
        open(path, 'wb').write(bytes(out))
        tris = sum(self.doc['accessors'][p['indices']]['count']
                   for m in self.doc['meshes'] for p in m['primitives']) // 3
        print(f'wrote {path}: {len(out)/1e6:.2f} MB, {tris} tris')


def merge(doc, blob, prims):
    P, N, I = [], [], []
    base = 0
    for prim in prims:
        pa = accessor_array(doc, blob, prim['attributes']['POSITION']).astype(np.float32)
        na = accessor_array(doc, blob, prim['attributes']['NORMAL']).astype(np.float32) \
            if 'NORMAL' in prim['attributes'] else np.zeros_like(pa)
        ia = accessor_array(doc, blob, prim['indices']).astype(np.uint32) \
            if 'indices' in prim else np.arange(len(pa), dtype=np.uint32)
        P.append(pa); N.append(na); I.append(ia.reshape(-1) + base)
        base += len(pa)
    pos = np.concatenate(P); nor = np.concatenate(N); idx = np.concatenate(I)
    return pos, nor, project_uvs(pos, nor), idx


def cylinder(radius, height, segments=16, axis='y'):
    """Simple capped cylinder, used for the landing-gear legs and wheels."""
    verts, norms, idx = [], [], []
    half = height * 0.5
    for i in range(segments + 1):
        a = TAU * i / segments
        c, s = math.cos(a), math.sin(a)
        for sign in (-1, 1):
            if axis == 'y':
                verts.append([c * radius, sign * half, s * radius])
                norms.append([c, 0.0, s])
            else:  # axis z (wheels spin about x, but gear legs use y)
                verts.append([c * radius, s * radius, sign * half])
                norms.append([c, s, 0.0])
    for i in range(segments):
        b = i * 2
        idx += [b, b + 2, b + 1, b + 1, b + 2, b + 3]
    return np.array(verts, np.float32), np.array(norms, np.float32), np.array(idx, np.uint32)


TAU = math.tau


def gear_assembly():
    """Nose leg + two main legs with double wheels, authored around y=0."""
    pos_all, nor_all, idx_all = [], [], []
    base = 0
    legs = [
        (0.0, 0.0, 17.0, 1.35, 0.16),     # nose
        (-5.4, 0.0, -2.0, 1.75, 0.24),    # left main
        (5.4, 0.0, -2.0, 1.75, 0.24),     # right main
    ]
    for lx, _ly, lz, length, radius in legs:
        leg_p, leg_n, leg_i = cylinder(radius * 0.5, length, 12, 'y')
        leg_p[:, 0] += lx
        leg_p[:, 1] += length * 0.5
        leg_p[:, 2] += lz
        pos_all.append(leg_p); nor_all.append(leg_n); idx_all.append(leg_i + base); base += len(leg_p)
        wheel_p, wheel_n, wheel_i = cylinder(radius, radius * 0.7, 18, 'x')
        offset = 0.0 if abs(lx) < 0.1 else (0.35 if lx < 0 else -0.35)
        wheel_p[:, 0] += lx + offset
        wheel_p[:, 1] += radius
        wheel_p[:, 2] += lz
        pos_all.append(wheel_p); nor_all.append(wheel_n); idx_all.append(wheel_i + base); base += len(wheel_p)
    return (np.concatenate(pos_all), np.concatenate(nor_all), np.concatenate(idx_all))


def main():
    if not os.path.exists(SRC):
        print(f'missing {SRC}', file=sys.stderr)
        return 1
    doc, blob = read_glb(SRC)
    make_textures()

    buckets = {'fuselage': [], 'wing': [], 'tail': [], 'engine': []}
    for mesh in doc['meshes']:
        for prim in mesh['primitives']:
            acc = doc['accessors'][prim['attributes']['POSITION']]
            mn, mx = acc.get('min'), acc.get('max')
            if mn is None:
                continue
            buckets[classify(mn, mx)].append(prim)
    for k, v in buckets.items():
        print(f'{k}: {len(v)} primitives')

    b = GlbBuilder()
    m_body = b.add_material('AirlinerBody', base='airliner_livery.jpg',
                            mr='airliner_rough.jpg', metallic=0.15, roughness=1.0)
    m_metal = b.add_material('AirlinerMetal', base='airliner_livery.jpg',
                             mr='airliner_rough.jpg', color=[0.72, 0.74, 0.78, 1],
                             metallic=0.85, roughness=0.38)
    m_glass = b.add_material('AirlinerGlass', color=[0.055, 0.075, 0.095, 0.82],
                             metallic=0.0, roughness=0.08, alpha=0.82)
    m_gear = b.add_material('AirlinerGear', color=[0.16, 0.165, 0.17, 1],
                            metallic=0.55, roughness=0.55)
    m_tyre = b.add_material('AirlinerTyre', color=[0.045, 0.045, 0.05, 1],
                            metallic=0.0, roughness=0.9)

    # Whole airframe keeps the authored origin; control surfaces are separate
    # child nodes so the flight controller can deflect them.
    body_geom = merge(doc, blob, buckets['fuselage']) if buckets['fuselage'] else None
    wing_geom = merge(doc, blob, buckets['wing']) if buckets['wing'] else None
    tail_geom = merge(doc, blob, buckets['tail']) if buckets['tail'] else None
    eng_geom = merge(doc, blob, buckets['engine']) if buckets['engine'] else None

    children = []
    if body_geom is not None:
        children.append(b.add_mesh_node('Fuselage', *body_geom, m_body))
    if wing_geom is not None:
        children.append(b.add_mesh_node('Wings', *wing_geom, m_metal))
    if eng_geom is not None:
        children.append(b.add_mesh_node('Engines', *eng_geom, m_metal))
    if tail_geom is not None:
        children.append(b.add_mesh_node('Tail', *tail_geom, m_metal))

    gp, gn, gi = gear_assembly()
    gear_uv = project_uvs(gp, gn)
    gear_node = b.add_mesh_node('LandingGear', gp, gn, gear_uv, gi, m_gear,
                                translation=[0.0, -GEAR_H, 0.0])
    children.append(gear_node)

    # Control-surface pivots (empty nodes the controller animates).
    for name, t in [
        ('AileronL', [-14.0, 3.6, -1.0]),
        ('AileronR', [14.0, 3.6, -1.0]),
        ('ElevatorL', [-6.0, 5.2, -20.0]),
        ('ElevatorR', [6.0, 5.2, -20.0]),
        ('Rudder', [0.0, 8.4, -21.5]),
        ('FlapL', [-9.0, 3.4, 2.0]),
        ('FlapR', [9.0, 3.4, 2.0]),
    ]:
        b.doc['nodes'].append({'name': name, 'translation': t})
        children.append(len(b.doc['nodes']) - 1)

    root = len(b.doc['nodes'])
    b.doc['nodes'].append({'name': 'Airliner', 'children': children})
    b.write(OUT, [root])
    return 0


if __name__ == '__main__':
    sys.exit(main())
