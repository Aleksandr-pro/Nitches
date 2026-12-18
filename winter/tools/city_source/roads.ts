import * as THREE from 'three';
import { PITCH, PLATE_H, STREET_W, World } from './worldgen';
import { makeConcrete, makeCountryTex, makeGrass, makeHighwayTex, makeJunctionTex, makeStreetTex } from './textures';

export class GeoBuilder {
  pos: number[] = [];
  nor: number[] = [];
  uv: number[] = [];
  idx: number[] = [];
  get count() {
    return this.pos.length / 3;
  }
  v(x: number, y: number, z: number, nx: number, ny: number, nz: number, u: number, v: number) {
    this.pos.push(x, y, z);
    this.nor.push(nx, ny, nz);
    this.uv.push(u, v);
    return this.pos.length / 3 - 1;
  }
  tri(a: number, b: number, c: number) {
    this.idx.push(a, b, c);
  }
  build(): THREE.BufferGeometry {
    const g = new THREE.BufferGeometry();
    g.setAttribute('position', new THREE.Float32BufferAttribute(this.pos, 3));
    g.setAttribute('normal', new THREE.Float32BufferAttribute(this.nor, 3));
    g.setAttribute('uv', new THREE.Float32BufferAttribute(this.uv, 2));
    g.setIndex(this.idx);
    g.computeBoundingSphere();
    g.computeBoundingBox();
    return g;
  }
}

function roadMaterial(map: THREE.Texture, factor = -2, units = -4) {
  return new THREE.MeshStandardMaterial({
    map,
    roughness: 0.88,
    metalness: 0,
    polygonOffset: true,
    polygonOffsetFactor: factor,
    polygonOffsetUnits: units,
  });
}

/** straight strip between two points, uv.x across (0..1), uv.y along in repeats of L */
function strip(b: GeoBuilder, x0: number, z0: number, x1: number, z1: number, y: number, width: number, L: number) {
  const dx = x1 - x0,
    dz = z1 - z0;
  const len = Math.hypot(dx, dz);
  const tx = dx / len,
    tz = dz / len;
  const rx = -tz * (width / 2),
    rz = tx * (width / 2);
  const a = b.v(x0 - rx, y, z0 - rz, 0, 1, 0, 0, 0);
  const c = b.v(x0 + rx, y, z0 + rz, 0, 1, 0, 1, 0);
  const d = b.v(x1 - rx, y, z1 - rz, 0, 1, 0, 0, len / L);
  const e = b.v(x1 + rx, y, z1 + rz, 0, 1, 0, 1, len / L);
  b.tri(a, c, d);
  b.tri(c, e, d);
}

function worldQuad(b: GeoBuilder, x0: number, z0: number, x1: number, z1: number, y: number, uvScale: number) {
  const a = b.v(x0, y, z0, 0, 1, 0, x0 * uvScale, z0 * uvScale);
  const c = b.v(x1, y, z0, 0, 1, 0, x1 * uvScale, z0 * uvScale);
  const d = b.v(x0, y, z1, 0, 1, 0, x0 * uvScale, z1 * uvScale);
  const e = b.v(x1, y, z1, 0, 1, 0, x1 * uvScale, z1 * uvScale);
  b.tri(a, d, c);
  b.tri(c, d, e);
}

export function buildRoads(world: World) {
  const group = new THREE.Group();
  const hw = new GeoBuilder(),
    ct = new GeoBuilder(),
    st = new GeoBuilder(),
    jn = new GeoBuilder();
  const OFF = 0.07;

  // ---- highways & country roads
  for (const ch of world.chains) {
    const b = ch.kind === 'highway' ? hw : ct;
    const L = ch.kind === 'highway' ? 24 : 18;
    const half = ch.width / 2;
    const n = ch.x.length;
    const base = b.count;
    for (let i = 0; i < n; i++) {
      const i0 = Math.max(0, i - 1),
        i1 = Math.min(n - 1, i + 1);
      let tx = ch.x[i1] - ch.x[i0],
        tz = ch.z[i1] - ch.z[i0];
      const l = Math.hypot(tx, tz) || 1;
      tx /= l;
      tz /= l;
      const rx = -tz * half,
        rz = tx * half;
      const y = ch.y[i] + OFF;
      b.v(ch.x[i] - rx, y, ch.z[i] - rz, 0, 1, 0, 0, ch.s[i] / L);
      b.v(ch.x[i] + rx, y, ch.z[i] + rz, 0, 1, 0, 1, ch.s[i] / L);
    }
    for (let i = 0; i < n - 1; i++) {
      const a = base + i * 2;
      b.tri(a, a + 1, a + 2);
      b.tri(a + 1, a + 3, a + 2);
    }
  }
  // recompute normals for ribbons (follow slope)
  const hwG = hw.build(),
    ctG = ct.build();
  hwG.computeVertexNormals();
  ctG.computeVertexNormals();

  // ---- junction discs
  for (const nd of world.nodes) {
    const seg = 28;
    const c = jn.v(nd.x, nd.y + 0.1, nd.z, 0, 1, 0, nd.x / 12, nd.z / 12);
    for (let k = 0; k <= seg; k++) {
      const a = (k / seg) * Math.PI * 2;
      const px = nd.x + Math.cos(a) * nd.r,
        pz = nd.z + Math.sin(a) * nd.r;
      jn.v(px, nd.y + 0.1, pz, 0, 1, 0, px / 12, pz / 12);
    }
    for (let k = 0; k < seg; k++) jn.tri(c, c + 2 + k, c + 1 + k);
  }

  // ---- city streets
  const cross = new GeoBuilder();
  const plates = new GeoBuilder();
  const parkPlates = new GeoBuilder();
  const lamps: { x: number; z: number; y: number; dx: number; dz: number }[] = [];
  const hs = STREET_W / 2;
  for (const c of world.cities) {
    const y = c.y + OFF;
    for (let i = 0; i <= c.nx; i++)
      for (let j = 0; j <= c.nz; j++) {
        const x = c.ox + i * PITCH,
          z = c.oz + j * PITCH;
        worldQuad(jn, x - hs, z - hs, x + hs, z + hs, y + 0.005, 1 / 12);
        // crosswalks
        if (c.kind !== 'village') {
          const sides: [number, number, boolean][] = [
            [1, 0, i < c.nx],
            [-1, 0, i > 0],
            [0, 1, j < c.nz],
            [0, -1, j > 0],
          ];
          for (const [dx, dz, ok] of sides) {
            if (!ok) continue;
            const px = -dz,
              pz = dx;
            for (let k = -4; k <= 4; k++) {
              const cx = x + dx * (hs + 2.2) + px * k * 1.08;
              const cz = z + dz * (hs + 2.2) + pz * k * 1.08;
              const ex = dx * 1.5,
                ez = dz * 1.5;
              const wx = px * 0.28,
                wz = pz * 0.28;
              const yy = y + 0.012;
              const a = cross.v(cx - ex - wx, yy, cz - ez - wz, 0, 1, 0, 0, 0);
              const b2 = cross.v(cx - ex + wx, yy, cz - ez + wz, 0, 1, 0, 1, 0);
              const d = cross.v(cx + ex - wx, yy, cz + ez - wz, 0, 1, 0, 0, 1);
              const e = cross.v(cx + ex + wx, yy, cz + ez + wz, 0, 1, 0, 1, 1);
              cross.tri(a, b2, d);
              cross.tri(b2, e, d);
            }
          }
        }
      }
    // street segments
    for (let j = 0; j <= c.nz; j++)
      for (let i = 0; i < c.nx; i++) {
        const z = c.oz + j * PITCH;
        const x0 = c.ox + i * PITCH + hs,
          x1 = c.ox + (i + 1) * PITCH - hs;
        strip(st, x0, z, x1, z, y, STREET_W, 18);
        for (const f of [0.28, 0.72]) {
          const lx = x0 + (x1 - x0) * f;
          lamps.push({ x: lx, z: z + hs + 0.7, y: c.y + PLATE_H, dx: 0, dz: -1 });
          if (j > 0 && j < c.nz) lamps.push({ x: lx + 12, z: z - hs - 0.7, y: c.y + PLATE_H, dx: 0, dz: 1 });
        }
      }
    for (let i = 0; i <= c.nx; i++)
      for (let j = 0; j < c.nz; j++) {
        const x = c.ox + i * PITCH;
        const z0 = c.oz + j * PITCH + hs,
          z1 = c.oz + (j + 1) * PITCH - hs;
        strip(st, x, z0, x, z1, y, STREET_W, 18);
        for (const f of [0.28, 0.72]) {
          const lz = z0 + (z1 - z0) * f;
          lamps.push({ x: x + hs + 0.7, z: lz, y: c.y + PLATE_H, dx: -1, dz: 0 });
          if (i > 0 && i < c.nx) lamps.push({ x: x - hs - 0.7, z: lz + 12, y: c.y + PLATE_H, dx: 1, dz: 0 });
        }
      }
    // block plates
    for (let j = 0; j < c.nz; j++)
      for (let i = 0; i < c.nx; i++) {
        const park = c.parks.has(j * c.nx + i);
        const x0 = c.ox + i * PITCH + hs,
          x1 = c.ox + (i + 1) * PITCH - hs;
        const z0 = c.oz + j * PITCH + hs,
          z1 = c.oz + (j + 1) * PITCH - hs;
        const b = park ? parkPlates : plates;
        const top = c.y + (park ? 0.1 : PLATE_H);
        const s = 1 / 8;
        worldQuad(b, x0, z0, x1, z1, top, s);
        // curb sides
        const bot = c.y - 0.2;
        const side = (ax: number, az: number, bx: number, bz: number, nx: number, nz: number) => {
          const a = b.v(ax, top, az, nx, 0, nz, 0, 0);
          const bb = b.v(bx, top, bz, nx, 0, nz, 1, 0);
          const cc = b.v(ax, bot, az, nx, 0, nz, 0, 0.1);
          const dd = b.v(bx, bot, bz, nx, 0, nz, 1, 0.1);
          // winding so that normal faces outward
          const dirx = bx - ax,
            dirz = bz - az;
          const crossY = dirz * nx - dirx * nz; // y comp of (dir x n) sign test
          if (crossY > 0) {
            b.tri(a, bb, cc);
            b.tri(bb, dd, cc);
          } else {
            b.tri(a, cc, bb);
            b.tri(bb, cc, dd);
          }
        };
        side(x0, z0, x1, z0, 0, -1);
        side(x1, z0, x1, z1, 1, 0);
        side(x1, z1, x0, z1, 0, 1);
        side(x0, z1, x0, z0, -1, 0);
      }
  }

  const streetMat = roadMaterial(makeStreetTex());
  const hwMat = roadMaterial(makeHighwayTex());
  const ctMat = roadMaterial(makeCountryTex());
  const jnMat = roadMaterial(makeJunctionTex(), -3, -8);
  const crossMat = new THREE.MeshStandardMaterial({ color: 0xe9e9e4, roughness: 0.75, polygonOffset: true, polygonOffsetFactor: -4, polygonOffsetUnits: -14 });
  const conc = makeConcrete();
  const plateMat = new THREE.MeshStandardMaterial({ map: conc, roughness: 0.9 });
  const grass = makeGrass(256);
  const parkMat = new THREE.MeshStandardMaterial({ map: grass, roughness: 1, color: 0xbfd89a });

  const add = (g: THREE.BufferGeometry, m: THREE.Material, shadow = true) => {
    const mesh = new THREE.Mesh(g, m);
    mesh.receiveShadow = shadow;
    group.add(mesh);
    return mesh;
  };
  add(hwG, hwMat);
  add(ctG, ctMat);
  if (st.count) add(st.build(), streetMat);
  if (jn.count) add(jn.build(), jnMat);
  if (cross.count) add(cross.build(), crossMat, false);
  if (plates.count) {
    const m = add(plates.build(), plateMat);
    m.castShadow = false;
  }
  if (parkPlates.count) add(parkPlates.build(), parkMat);

  // ---- lamp posts
  const poleGeo = new THREE.CylinderGeometry(0.07, 0.11, 8, 8).translate(0, 4, 0);
  const arm = new THREE.BoxGeometry(2.0, 0.08, 0.1).translate(1.0, 7.9, 0);
  const head = new THREE.BoxGeometry(0.7, 0.12, 0.3).translate(1.9, 7.8, 0);
  const metal = mergeGeo([poleGeo, arm]);
  const lampMat = new THREE.MeshStandardMaterial({ color: 0x555a60, roughness: 0.5, metalness: 0.7 });
  const headMat = new THREE.MeshStandardMaterial({ color: 0xddddcc, emissive: 0xfff0c0, emissiveIntensity: 0.2, roughness: 0.4 });
  const poles = new THREE.InstancedMesh(metal, lampMat, lamps.length);
  const heads = new THREE.InstancedMesh(head, headMat, lamps.length);
  const m4 = new THREE.Matrix4(),
    q = new THREE.Quaternion(),
    up = new THREE.Vector3(0, 1, 0);
  lamps.forEach((l, i) => {
    q.setFromAxisAngle(up, Math.atan2(-l.dz, l.dx));
    m4.compose(new THREE.Vector3(l.x, l.y, l.z), q, new THREE.Vector3(1, 1, 1));
    poles.setMatrixAt(i, m4);
    heads.setMatrixAt(i, m4);
  });
  poles.castShadow = true;
  poles.frustumCulled = false;
  heads.frustumCulled = false;
  group.add(poles, heads);

  return { group, headMat };
}

function mergeGeo(list: THREE.BufferGeometry[]): THREE.BufferGeometry {
  let pc = 0;
  for (const g of list) pc += g.attributes.position.count;
  const pos = new Float32Array(pc * 3),
    nor = new Float32Array(pc * 3);
  const idx: number[] = [];
  let off = 0;
  for (const g of list) {
    const p = g.attributes.position.array as Float32Array;
    const n = g.attributes.normal.array as Float32Array;
    pos.set(p, off * 3);
    nor.set(n, off * 3);
    const gi = g.index!;
    for (let i = 0; i < gi.count; i++) idx.push(gi.getX(i) + off);
    off += g.attributes.position.count;
  }
  const out = new THREE.BufferGeometry();
  out.setAttribute('position', new THREE.BufferAttribute(pos, 3));
  out.setAttribute('normal', new THREE.BufferAttribute(nor, 3));
  out.setIndex(idx);
  return out;
}

export { mergeGeo };
