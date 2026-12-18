import * as THREE from 'three';
import { mergeGeometries } from 'three/examples/jsm/utils/BufferGeometryUtils.js';
import { clamp, fbm, makeNoise2D, mulberry32, smoothstep } from './noise';
import { HALF, World } from './worldgen';
import { forestDensity } from './terrain';
import { Collision } from './collision';
import { TreeSpec } from './city';
import { makeCloudTexture } from './textures';

function colorize(g: THREE.BufferGeometry, bottom: number[], top: number[], y0: number, y1: number) {
  const pos = g.attributes.position;
  const col = new Float32Array(pos.count * 3);
  for (let i = 0; i < pos.count; i++) {
    const t = clamp((pos.getY(i) - y0) / (y1 - y0), 0, 1);
    col[i * 3] = bottom[0] + (top[0] - bottom[0]) * t;
    col[i * 3 + 1] = bottom[1] + (top[1] - bottom[1]) * t;
    col[i * 3 + 2] = bottom[2] + (top[2] - bottom[2]) * t;
  }
  g.setAttribute('color', new THREE.BufferAttribute(col, 3));
  return g;
}

function prep(g: THREE.BufferGeometry) {
  const n = g.index ? g.toNonIndexed() : g;
  n.deleteAttribute('uv');
  return n;
}

const lin = (r: number, g: number, b: number) => {
  const c = new THREE.Color().setRGB(r, g, b, THREE.SRGBColorSpace);
  return [c.r, c.g, c.b];
};

function blob(radius: number, detail: number, x: number, y: number, z: number, seed: number, bottom: number[], top: number[]) {
  const g = new THREE.IcosahedronGeometry(radius, detail);
  const pos = g.attributes.position;
  const rnd = mulberry32(seed);
  const cache = new Map<string, number>();
  for (let i = 0; i < pos.count; i++) {
    const k = `${pos.getX(i).toFixed(3)},${pos.getY(i).toFixed(3)},${pos.getZ(i).toFixed(3)}`;
    let f = cache.get(k);
    if (f === undefined) {
      f = 1 + (rnd() - 0.5) * 0.34;
      cache.set(k, f);
    }
    pos.setXYZ(i, pos.getX(i) * f, pos.getY(i) * f * 0.88, pos.getZ(i) * f);
  }
  g.translate(x, y, z);
  const ng = prep(g);
  ng.computeVertexNormals();
  return colorize(ng, bottom, top, y - radius, y + radius);
}

function cyl(rt: number, rb: number, h: number, seg: number, y: number, color: number[]) {
  const g = prep(new THREE.CylinderGeometry(rt, rb, h, seg).translate(0, y, 0));
  return colorize(g, color, color, 0, 1);
}

function cone(r: number, h: number, seg: number, y: number, bottom: number[], top: number[]) {
  const g = prep(new THREE.ConeGeometry(r, h, seg, 1, true).translate(0, y + h / 2, 0));
  return colorize(g, bottom, top, y, y + h);
}

export function treeGeometries() {
  const bark = lin(0.28, 0.2, 0.13);
  const pineHi = mergeGeometries([
    cyl(0.16, 0.3, 3.2, 6, 1.6, bark),
    cone(2.7, 4.2, 9, 1.8, lin(0.05, 0.19, 0.08), lin(0.1, 0.3, 0.12)),
    cone(2.2, 3.8, 9, 3.9, lin(0.06, 0.22, 0.09), lin(0.12, 0.34, 0.13)),
    cone(1.7, 3.4, 8, 6.1, lin(0.07, 0.25, 0.1), lin(0.14, 0.38, 0.14)),
    cone(1.1, 3.0, 7, 8.2, lin(0.08, 0.28, 0.11), lin(0.18, 0.44, 0.16)),
  ])!;
  const pineLo = mergeGeometries([cone(2.5, 10.5, 6, 1.2, lin(0.05, 0.2, 0.08), lin(0.14, 0.36, 0.13))])!;
  const bottom = lin(0.07, 0.24, 0.05),
    top = lin(0.28, 0.52, 0.12);
  const broadHi = mergeGeometries([
    cyl(0.2, 0.34, 3.6, 6, 1.8, bark),
    blob(2.7, 1, 0, 5.6, 0, 1, bottom, top),
    blob(2.0, 1, 1.7, 4.7, 0.7, 2, bottom, top),
    blob(2.1, 1, -1.5, 4.9, -0.8, 3, bottom, top),
    blob(1.7, 1, 0.2, 7.0, 0.9, 4, bottom, top),
  ])!;
  const broadLo = mergeGeometries([cyl(0.25, 0.3, 3.4, 4, 1.7, bark), blob(3.4, 0, 0, 5.6, 0, 9, bottom, top)])!;
  return { pineHi, pineLo, broadHi, broadLo };
}

const TILE = 500;
const TN = 16;

interface TreeTile {
  cx: number;
  cz: number;
  meshes: { hi: THREE.InstancedMesh; lo: THREE.InstancedMesh }[];
}

export function buildNature(world: World, extra: TreeSpec[], col: Collision, timeU: { value: number }) {
  const group = new THREE.Group();
  const geos = treeGeometries();
  const rnd = mulberry32(777);
  const nType = makeNoise2D(31337);

  // ---- collect trees
  const per: TreeSpec[][] = Array.from({ length: TN * TN }, () => []);
  const tint: number[][] = Array.from({ length: TN * TN }, () => []);
  const pushTree = (t: TreeSpec, autumn: boolean) => {
    const ti = clamp(Math.floor((t.x + HALF) / TILE), 0, TN - 1),
      tj = clamp(Math.floor((t.z + HALF) / TILE), 0, TN - 1);
    const idx = tj * TN + ti;
    per[idx].push(t);
    const v = 0.82 + rnd() * 0.36;
    if (autumn) {
      const a = rnd();
      tint[idx].push(a < 0.5 ? 2.6 : 2.2, a < 0.5 ? 0.95 : 1.5, a < 0.5 ? 0.3 : 0.25);
    } else tint[idx].push(v * (0.95 + rnd() * 0.1), v, v * (0.9 + rnd() * 0.15));
    col.addCircle(t.x, t.z, 0.55 * t.scale);
  };

  const CELLS = 12;
  const n = Math.floor((HALF * 2) / CELLS);
  for (let j = 0; j < n; j++) {
    for (let i = 0; i < n; i++) {
      const x = -HALF + (i + rnd()) * CELLS,
        z = -HALF + (j + rnd()) * CELLS;
      const h = world.heightAt(x, z);
      if (h < 3.6 || h > 340) {
        rnd();
        rnd();
        continue;
      }
      const sl = world.slopeAt(x, z);
      const ny = 1 / Math.sqrt(1 + sl * sl);
      let d = forestDensity(world, x, z, h, ny);
      if (d <= 0) {
        // sparse lone trees in meadows
        if (ny > 0.9 && h < 260 && world.roadWeightAt(x, z) < 0.004 && !world.cityAt(x, z, 30) && rnd() < 0.012) d = 1;
        else {
          rnd();
          continue;
        }
      } else d = Math.min(1, d * 1.15);
      if (rnd() > d * 0.9) continue;
      const pineBias = fbm(nType, x * 0.003, z * 0.003, 2) + (h - 90) / 260;
      let type: 0 | 1 = pineBias > 0 ? 0 : 1;
      if (rnd() < 0.12) type = type === 0 ? 1 : 0;
      const scale = 0.75 + rnd() * 0.75;
      const autumn = type === 1 && rnd() < 0.07 && h < 160;
      pushTree({ x, y: h - 0.2, z, type, scale }, autumn);
    }
  }
  for (const t of extra) pushTree(t, t.type === 1 && rnd() < 0.05);

  // ---- materials
  const mat = new THREE.MeshStandardMaterial({ vertexColors: true, roughness: 0.88, metalness: 0 });
  mat.onBeforeCompile = (shader) => {
    shader.uniforms.uTime = timeU;
    shader.vertexShader = shader.vertexShader
      .replace('#include <common>', '#include <common>\nuniform float uTime;')
      .replace(
        '#include <begin_vertex>',
        `#include <begin_vertex>
float swayAmt = max(position.y - 2.0, 0.0) * 0.05;
vec3 ip = vec3(instanceMatrix[3][0], instanceMatrix[3][1], instanceMatrix[3][2]);
transformed.x += sin(uTime * 1.4 + ip.x * 0.07 + ip.z * 0.05) * swayAmt * swayAmt * 0.9;
transformed.z += cos(uTime * 1.1 + ip.z * 0.06 + ip.x * 0.02) * swayAmt * swayAmt * 0.7;`
      );
  };

  const tiles: TreeTile[] = [];
  const m4 = new THREE.Matrix4(),
    q = new THREE.Quaternion(),
    up = new THREE.Vector3(0, 1, 0);
  for (let tj = 0; tj < TN; tj++)
    for (let ti = 0; ti < TN; ti++) {
      const idx = tj * TN + ti;
      const list = per[idx];
      if (!list.length) continue;
      const tile: TreeTile = { cx: -HALF + (ti + 0.5) * TILE, cz: -HALF + (tj + 0.5) * TILE, meshes: [] };
      for (const type of [0, 1] as const) {
        const ids: number[] = [];
        list.forEach((t, k) => t.type === type && ids.push(k));
        if (!ids.length) continue;
        const hi = new THREE.InstancedMesh(type === 0 ? geos.pineHi : geos.broadHi, mat, ids.length);
        const lo = new THREE.InstancedMesh(type === 0 ? geos.pineLo : geos.broadLo, mat, ids.length);
        const c = new THREE.Color();
        ids.forEach((k, n2) => {
          const t = list[k];
          q.setFromAxisAngle(up, rnd() * Math.PI * 2);
          m4.compose(new THREE.Vector3(t.x, t.y, t.z), q, new THREE.Vector3(t.scale * (0.9 + rnd() * 0.2), t.scale * (0.9 + rnd() * 0.3), t.scale));
          hi.setMatrixAt(n2, m4);
          c.setRGB(tint[idx][k * 3], tint[idx][k * 3 + 1], tint[idx][k * 3 + 2]);
          hi.setColorAt(n2, c);
        });
        lo.instanceMatrix = hi.instanceMatrix;
        lo.instanceColor = hi.instanceColor;
        hi.computeBoundingSphere();
        lo.computeBoundingSphere();
        hi.castShadow = true;
        hi.receiveShadow = true;
        hi.visible = false;
        lo.visible = false;
        group.add(hi, lo);
        tile.meshes.push({ hi, lo });
      }
      tiles.push(tile);
    }

  // ---- rocks and bushes
  const rockGeo = (() => {
    const g = new THREE.IcosahedronGeometry(1, 1);
    const pos = g.attributes.position;
    const r = mulberry32(5);
    const cache = new Map<string, number>();
    for (let i = 0; i < pos.count; i++) {
      const k = `${pos.getX(i).toFixed(3)},${pos.getY(i).toFixed(3)},${pos.getZ(i).toFixed(3)}`;
      let f = cache.get(k);
      if (f === undefined) cache.set(k, (f = 0.78 + r() * 0.42));
      pos.setXYZ(i, pos.getX(i) * f * 1.2, pos.getY(i) * f * 0.7, pos.getZ(i) * f);
    }
    const ng = g.index ? g.toNonIndexed() : g;
    ng.deleteAttribute('uv');
    ng.computeVertexNormals();
    return ng;
  })();
  const rocks: { x: number; y: number; z: number; s: number; c: number }[] = [];
  const bushes: { x: number; y: number; z: number; s: number; c: number }[] = [];
  for (let k = 0; k < 160000 && (rocks.length < 5500 || bushes.length < 9000); k++) {
    const x = (rnd() - 0.5) * 7800,
      z = (rnd() - 0.5) * 7800;
    const h = world.heightAt(x, z);
    if (h < -0.5) continue;
    if (world.roadWeightAt(x, z) > 0.004 || world.cityAt(x, z, 20)) continue;
    const sl = world.slopeAt(x, z);
    if (rocks.length < 5500 && (sl > 0.45 || (h < 5 && rnd() < 0.3) || rnd() < 0.015)) {
      const s = sl > 0.7 ? 1 + rnd() * 5 : 0.5 + rnd() * 2.2;
      rocks.push({ x, y: h - s * 0.2, z, s, c: 0.55 + rnd() * 0.35 });
      if (s > 1.7) col.addCircle(x, z, s * 0.85);
    } else if (bushes.length < 9000 && h > 4 && h < 250 && sl < 0.5 && rnd() < 0.35) {
      const fd = forestDensity(world, x, z, h, 1 / Math.sqrt(1 + sl * sl));
      if (fd > 0.2 || rnd() < 0.05) bushes.push({ x, y: h - 0.1, z, s: 0.5 + rnd() * 1.0, c: 0.7 + rnd() * 0.5 });
    }
  }
  const rockMat = new THREE.MeshStandardMaterial({ color: 0xffffff, roughness: 0.95, flatShading: true });
  const rm = new THREE.InstancedMesh(rockGeo, rockMat, rocks.length);
  const c = new THREE.Color();
  rocks.forEach((r, i) => {
    q.setFromAxisAngle(up, rnd() * 6.28);
    m4.compose(new THREE.Vector3(r.x, r.y, r.z), q, new THREE.Vector3(r.s, r.s * (0.8 + rnd() * 0.5), r.s));
    rm.setMatrixAt(i, m4);
    const warm = world.heightAt(r.x, r.z) > 300 ? 0 : 1;
    c.setRGB(0.42 * r.c * (1 + warm * 0.1), 0.4 * r.c, 0.37 * r.c * (1 - warm * 0.05));
    rm.setColorAt(i, c);
  });
  rm.castShadow = true;
  rm.receiveShadow = true;
  rm.computeBoundingSphere();
  group.add(rm);

  const bushGeo = (() => {
    const g = blob(1, 1, 0, 0.6, 0, 8, lin(0.07, 0.22, 0.05), lin(0.22, 0.45, 0.1));
    return g;
  })();
  const bushMat = new THREE.MeshStandardMaterial({ vertexColors: true, roughness: 0.9 });
  const bm = new THREE.InstancedMesh(bushGeo, bushMat, bushes.length);
  bushes.forEach((b, i) => {
    q.setFromAxisAngle(up, rnd() * 6.28);
    m4.compose(new THREE.Vector3(b.x, b.y, b.z), q, new THREE.Vector3(b.s * 1.2, b.s, b.s * 1.2));
    bm.setMatrixAt(i, m4);
    c.setRGB(b.c, b.c * (0.9 + rnd() * 0.2), b.c * 0.8);
    bm.setColorAt(i, c);
  });
  bm.receiveShadow = true;
  bm.computeBoundingSphere();
  group.add(bm);

  // ---- clouds
  const cloudTex = makeCloudTexture();
  const clouds = new THREE.Group();
  const cloudMats: THREE.SpriteMaterial[] = [];
  const cr = mulberry32(88);
  for (let i = 0; i < 70; i++) {
    const cx = (cr() - 0.5) * 14000,
      cz = (cr() - 0.5) * 14000,
      cy = 900 + cr() * 500;
    const m = new THREE.SpriteMaterial({ map: cloudTex, transparent: true, depthWrite: false, opacity: 0.85, color: 0xffffff });
    cloudMats.push(m);
    const cnt = 4 + Math.floor(cr() * 4);
    for (let k = 0; k < cnt; k++) {
      const s = new THREE.Sprite(m);
      const w = 900 + cr() * 900;
      s.scale.set(w, w * 0.45, 1);
      s.position.set(cx + (cr() - 0.5) * 900, cy + (cr() - 0.5) * 60, cz + (cr() - 0.5) * 700);
      clouds.add(s);
    }
  }
  group.add(clouds);

  const camXZ = new THREE.Vector2();
  function update(cam: THREE.Vector3, dt: number) {
    camXZ.set(cam.x, cam.z);
    for (const t of tiles) {
      const dx = Math.max(Math.abs(cam.x - t.cx) - TILE / 2, 0);
      const dz = Math.max(Math.abs(cam.z - t.cz) - TILE / 2, 0);
      const d = Math.hypot(dx, dz, Math.max(0, cam.y - 120) * 0.6);
      const hi = d < 700,
        lo = d >= 700 && d < 6500;
      for (const m of t.meshes) {
        m.hi.visible = hi;
        m.lo.visible = lo;
      }
    }
    clouds.position.x += dt * 6;
    if (clouds.position.x > 7000) clouds.position.x = -7000;
  }
  void smoothstep;

  function setCloudColor(col: THREE.Color, opacity: number) {
    for (const m of cloudMats) {
      m.color.copy(col);
      m.opacity = opacity;
    }
  }

  return { group, update, setCloudColor, treeCount: per.reduce((a, b) => a + b.length, 0) };
}
