import * as THREE from 'three';
import { mulberry32 } from './noise';
import { PITCH, PLATE_H, STREET_W, World } from './worldgen';
import { makeFacade } from './textures';
import { Collision } from './collision';

export interface TreeSpec {
  x: number;
  y: number;
  z: number;
  type: 0 | 1; // 0 pine, 1 broadleaf
  scale: number;
}

const srgb = (r: number, g: number, b: number) => new THREE.Color().setRGB(r, g, b, THREE.SRGBColorSpace);

const GLASS = [
  [0.55, 0.72, 0.88],
  [0.42, 0.58, 0.7],
  [0.72, 0.82, 0.88],
  [0.32, 0.42, 0.52],
  [0.5, 0.7, 0.72],
  [0.8, 0.85, 0.9],
];
const CONCRETE = [
  [0.92, 0.86, 0.74],
  [0.95, 0.95, 0.92],
  [0.78, 0.5, 0.4],
  [0.78, 0.78, 0.8],
  [0.9, 0.78, 0.6],
  [0.66, 0.72, 0.68],
  [0.85, 0.7, 0.65],
];
const HOUSE = [
  [0.96, 0.94, 0.88],
  [0.95, 0.88, 0.7],
  [0.8, 0.88, 0.95],
  [0.95, 0.8, 0.75],
  [0.85, 0.92, 0.8],
  [0.92, 0.92, 0.95],
  [0.82, 0.6, 0.48],
];
const ROOF = [
  [0.62, 0.27, 0.18],
  [0.28, 0.3, 0.34],
  [0.45, 0.3, 0.22],
  [0.55, 0.2, 0.15],
  [0.35, 0.37, 0.32],
];

function facadeMaterial() {
  const tex = makeFacade();
  const mat = new THREE.MeshStandardMaterial({ color: 0xffffff, roughness: 0.78, metalness: 0 });
  mat.onBeforeCompile = (shader) => {
    shader.uniforms.uFacade = { value: tex };
    shader.vertexShader = shader.vertexShader
      .replace('#include <common>', '#include <common>\nvarying vec3 vWP;\nvarying vec3 vWN2;\nvarying float vSeed;')
      .replace(
        '#include <begin_vertex>',
        `#include <begin_vertex>
vec4 wp4 = modelMatrix * instanceMatrix * vec4(position, 1.0);
vWP = wp4.xyz;
vWN2 = normalize(mat3(modelMatrix) * mat3(instanceMatrix) * normal);
vSeed = fract(sin(dot(instanceMatrix[3].xz, vec2(12.9898, 78.233))) * 43758.5453);`
      );
    shader.fragmentShader = shader.fragmentShader
      .replace('#include <common>', '#include <common>\nuniform sampler2D uFacade;\nvarying vec3 vWP;\nvarying vec3 vWN2;\nvarying float vSeed;')
      .replace(
        '#include <map_fragment>',
        `
float gGlass = 0.0;
{
  vec3 an = abs(vWN2);
  if (an.y > 0.6) {
    diffuseColor.rgb *= vec3(0.5, 0.5, 0.52) * (0.85 + 0.3 * fract(sin(dot(floor(vWP.xz * 0.5), vec2(12.9, 78.2))) * 43758.5));
  } else {
    float u = (an.x > an.z) ? vWP.z : vWP.x;
    vec2 fuv = vec2(u / 25.6 + vSeed * 7.0, -vWP.y / 28.8);
    vec4 ft = texture2D(uFacade, fuv);
    diffuseColor.rgb *= ft.rgb;
    gGlass = ft.a;
  }
}`
      )
      .replace('#include <roughnessmap_fragment>', '#include <roughnessmap_fragment>\nroughnessFactor = mix(roughnessFactor, 0.1, gGlass);')
      .replace('#include <metalnessmap_fragment>', '#include <metalnessmap_fragment>\nmetalnessFactor = mix(metalnessFactor, 0.6, gGlass);');
  };
  return mat;
}

function roofGeometry() {
  const A = [-0.5, 0, -0.5],
    B = [0.5, 0, -0.5],
    C = [0.5, 0, 0.5],
    D = [-0.5, 0, 0.5],
    E = [-0.5, 1, 0],
    F = [0.5, 1, 0];
  const tris = [A, E, F, A, F, B, D, F, E, D, C, F, A, D, E, B, F, C];
  const pos: number[] = [];
  for (const p of tris) pos.push(p[0], p[1], p[2]);
  const g = new THREE.BufferGeometry();
  g.setAttribute('position', new THREE.Float32BufferAttribute(pos, 3));
  g.computeVertexNormals();
  return g;
}

interface Inst {
  x: number;
  y: number;
  z: number;
  w: number;
  h: number;
  d: number;
  rot: number;
  c: number[];
}

export function buildCities(world: World, col: Collision) {
  const group = new THREE.Group();
  const rnd = mulberry32(2025);
  const R = (a: number, b: number) => a + rnd() * (b - a);
  const pick = <T,>(arr: T[]) => arr[Math.floor(rnd() * arr.length)];
  const boxes: Inst[] = [];
  const roofs: Inst[] = [];
  const masts: Inst[] = [];
  const trees: TreeSpec[] = [];

  const addBox = (x: number, y: number, z: number, w: number, h: number, d: number, c: number[], collide = true) => {
    boxes.push({ x, y, z, w, h, d, rot: 0, c });
    if (collide) col.addBox(x - w / 2 - 0.3, x + w / 2 + 0.3, z - d / 2 - 0.3, z + d / 2 + 0.3);
  };

  for (const c of world.cities) {
    const gy = c.y + PLATE_H;
    const hs = STREET_W / 2;
    for (let j = 0; j < c.nz; j++)
      for (let i = 0; i < c.nx; i++) {
        const bi = j * c.nx + i;
        const bx = c.ox + (i + 0.5) * PITCH,
          bz = c.oz + (j + 0.5) * PITCH;
        const x0 = c.ox + i * PITCH + hs,
          z0 = c.oz + j * PITCH + hs;
        const size = PITCH - STREET_W;
        const dn = Math.hypot(i + 0.5 - c.nx / 2, j + 0.5 - c.nz / 2) / (Math.max(c.nx, c.nz) / 2);
        let zone: 'down' | 'mid' | 'res' | 'park' | 'shop' = 'res';
        if (c.kind === 'metro') zone = dn < 0.34 ? 'down' : dn < 0.72 ? 'mid' : 'res';
        else if (c.kind === 'town') zone = dn < 0.4 ? 'mid' : 'res';
        else zone = dn < 0.3 ? 'shop' : 'res';
        if (c.parks.has(bi)) zone = 'park';

        // street trees
        if (zone !== 'down' && zone !== 'park') {
          for (let t = 0; t < 4; t++) {
            const o = 8 + t * 24 + R(-2, 2);
            const e = 2.0;
            trees.push({ x: x0 + o, y: gy, z: z0 + e, type: 1, scale: R(0.55, 0.75) });
            trees.push({ x: x0 + o + 6, y: gy, z: z0 + size - e, type: 1, scale: R(0.55, 0.75) });
            trees.push({ x: x0 + e, y: gy, z: z0 + o + 6, type: 1, scale: R(0.55, 0.75) });
            trees.push({ x: x0 + size - e, y: gy, z: z0 + o, type: 1, scale: R(0.55, 0.75) });
          }
        }

        if (zone === 'park') {
          const gyp = c.y + 0.1;
          for (let t = 0; t < 26; t++) {
            trees.push({ x: x0 + R(5, size - 5), y: gyp, z: z0 + R(5, size - 5), type: rnd() < 0.4 ? 0 : 1, scale: R(0.8, 1.4) });
          }
          continue;
        }
        if (zone === 'down') {
          const tall = 1 - (dn / 0.34) * 0.6;
          for (let a = 0; a < 2; a++)
            for (let b = 0; b < 2; b++) {
              const lx = x0 + size / 4 + (a * size) / 2,
                lz = z0 + size / 4 + (b * size) / 2;
              if (rnd() < 0.1) {
                trees.push({ x: lx, y: gy, z: lz, type: 1, scale: 0.8 });
                trees.push({ x: lx + 6, y: gy, z: lz - 5, type: 1, scale: 0.7 });
                continue;
              }
              const w = R(25, 36),
                d = R(25, 36);
              const h = 50 + 170 * Math.pow(rnd(), 1.5) * tall;
              const color = pick(GLASS);
              addBox(lx, gy, lz, w, h, d, color);
              // podium
              if (rnd() < 0.6) addBox(lx, gy, lz, w + 6, 9, d + 6, pick(CONCRETE), false);
              if (h > 85 && rnd() < 0.6) {
                addBox(lx, gy + h, lz, w * 0.64, h * 0.16, d * 0.64, color, false);
                if (h > 140) masts.push({ x: lx, y: gy + h * 1.16, z: lz, w: 0.8, h: 22, d: 0.8, rot: 0, c: [0.85, 0.15, 0.1] });
              }
            }
          continue;
        }
        if (zone === 'mid' || zone === 'shop') {
          const small = c.kind !== 'metro' || zone === 'shop';
          const cnt = zone === 'shop' ? 1 : 2;
          for (let a = 0; a < cnt; a++)
            for (let b = 0; b < cnt; b++) {
              const lx = zone === 'shop' ? bx : x0 + size / 4 + (a * size) / 2,
                lz = zone === 'shop' ? bz : z0 + size / 4 + (b * size) / 2;
              if (rnd() < 0.06) continue;
              const w = zone === 'shop' ? R(26, 40) : R(26, 36),
                d = zone === 'shop' ? R(18, 28) : R(26, 36);
              const h = zone === 'shop' ? R(6, 10) : small ? R(9, 24) : R(16, 52);
              addBox(lx, gy, lz, w, h, d, pick(CONCRETE));
              if (zone === 'mid' && rnd() < 0.25) addBox(lx, gy + h, lz, w * 0.5, 4, d * 0.5, [0.6, 0.6, 0.62], false);
            }
          continue;
        }
        // residential: 3x3 houses
        const lot = size / 3;
        for (let a = 0; a < 3; a++)
          for (let b = 0; b < 3; b++) {
            const lx = x0 + lot * (a + 0.5) + R(-2.5, 2.5),
              lz = z0 + lot * (b + 0.5) + R(-2.5, 2.5);
            if (rnd() < 0.08) {
              trees.push({ x: lx, y: gy, z: lz, type: rnd() < 0.5 ? 0 : 1, scale: R(0.9, 1.3) });
              continue;
            }
            const w = R(10, 15),
              d = R(8.5, 12);
            const h = R(5.5, 8.5);
            addBox(lx, gy, lz, w, h, d, pick(HOUSE));
            const rh = R(2.6, 3.6);
            const rc = pick(ROOF);
            if (w >= d) roofs.push({ x: lx, y: gy + h, z: lz, w: w + 1, h: rh, d: d + 1, rot: 0, c: rc });
            else roofs.push({ x: lx, y: gy + h, z: lz, w: d + 1, h: rh, d: w + 1, rot: Math.PI / 2, c: rc });
            // garden trees
            const nt = Math.floor(R(1, 3));
            for (let t = 0; t < nt; t++) {
              const side = rnd() < 0.5 ? -1 : 1;
              trees.push({ x: lx + side * (w / 2 + R(2.5, 5)), y: gy, z: lz + R(-d / 2, d / 2) * 1.6, type: rnd() < 0.35 ? 0 : 1, scale: R(0.6, 1.0) });
            }
          }
      }
  }

  // ---- instanced meshes
  const mat = facadeMaterial();
  const boxGeo = new THREE.BoxGeometry(1, 1, 1).translate(0, 0.5, 0);
  const bm = new THREE.InstancedMesh(boxGeo, mat, boxes.length);
  const m4 = new THREE.Matrix4(),
    q = new THREE.Quaternion(),
    up = new THREE.Vector3(0, 1, 0);
  boxes.forEach((b, i) => {
    m4.compose(new THREE.Vector3(b.x, b.y, b.z), q.identity(), new THREE.Vector3(b.w, b.h, b.d));
    bm.setMatrixAt(i, m4);
    bm.setColorAt(i, srgb(b.c[0], b.c[1], b.c[2]));
  });
  bm.castShadow = true;
  bm.receiveShadow = true;
  bm.computeBoundingSphere();
  group.add(bm);

  const roofMat = new THREE.MeshStandardMaterial({ color: 0xffffff, roughness: 0.85, flatShading: true });
  const rm = new THREE.InstancedMesh(roofGeometry(), roofMat, roofs.length);
  roofs.forEach((b, i) => {
    q.setFromAxisAngle(up, b.rot);
    m4.compose(new THREE.Vector3(b.x, b.y, b.z), q, new THREE.Vector3(b.w, b.h, b.d));
    rm.setMatrixAt(i, m4);
    rm.setColorAt(i, srgb(b.c[0], b.c[1], b.c[2]));
  });
  rm.castShadow = true;
  rm.receiveShadow = true;
  rm.computeBoundingSphere();
  group.add(rm);

  const mastMat = new THREE.MeshStandardMaterial({ color: 0xffffff, roughness: 0.5, metalness: 0.6, emissive: 0x551100 });
  const mastM = new THREE.InstancedMesh(boxGeo, mastMat, masts.length);
  masts.forEach((b, i) => {
    m4.compose(new THREE.Vector3(b.x, b.y, b.z), q.identity(), new THREE.Vector3(b.w, b.h, b.d));
    mastM.setMatrixAt(i, m4);
    mastM.setColorAt(i, srgb(b.c[0], b.c[1], b.c[2]));
  });
  mastM.computeBoundingSphere();
  group.add(mastM);

  return { group, trees };
}
