import * as THREE from 'three';
import { clamp, mulberry32, smoothstep } from './noise';

// ---------- tileable noise ----------
function lattice(fx: number, fy: number, rnd: () => number) {
  const a = new Float32Array(fx * fy);
  for (let i = 0; i < a.length; i++) a[i] = rnd();
  return a;
}

function tileNoise(w: number, h: number, fx: number, fy: number, oct: number, seed: number, gain = 0.5): Float32Array {
  const rnd = mulberry32(seed);
  const out = new Float32Array(w * h);
  let amp = 1,
    norm = 0;
  for (let o = 0; o < oct; o++) {
    const lx = fx << o,
      ly = fy << o;
    const lat = lattice(lx, ly, rnd);
    for (let y = 0; y < h; y++) {
      const gy = (y / h) * ly;
      const iy = Math.floor(gy);
      let ty = gy - iy;
      ty = ty * ty * ty * (ty * (ty * 6 - 15) + 10);
      const y0 = iy % ly,
        y1 = (iy + 1) % ly;
      for (let x = 0; x < w; x++) {
        const gx = (x / w) * lx;
        const ix = Math.floor(gx);
        let tx = gx - ix;
        tx = tx * tx * tx * (tx * (tx * 6 - 15) + 10);
        const x0 = ix % lx,
          x1 = (ix + 1) % lx;
        const a = lat[y0 * lx + x0],
          b = lat[y0 * lx + x1],
          c = lat[y1 * lx + x0],
          d = lat[y1 * lx + x1];
        const v = a + (b - a) * tx + (c - a) * ty + (a - b - c + d) * tx * ty;
        out[y * w + x] += v * amp;
      }
    }
    norm += amp;
    amp *= gain;
  }
  for (let i = 0; i < out.length; i++) out[i] /= norm;
  return out;
}

function toTexture(w: number, h: number, data: Uint8Array, repeat = true, aniso = 16): THREE.DataTexture {
  const t = new THREE.DataTexture(data, w, h, THREE.RGBAFormat, THREE.UnsignedByteType);
  t.colorSpace = THREE.SRGBColorSpace;
  t.wrapS = repeat ? THREE.RepeatWrapping : THREE.ClampToEdgeWrapping;
  t.wrapT = THREE.RepeatWrapping;
  t.minFilter = THREE.LinearMipmapLinearFilter;
  t.magFilter = THREE.LinearFilter;
  t.generateMipmaps = true;
  t.anisotropy = aniso;
  t.needsUpdate = true;
  return t;
}

const mix = (a: number, b: number, t: number) => a + (b - a) * t;
const to8 = (v: number) => Math.round(clamp(v, 0, 1) * 255);

/** derive bump-style shading from a height field (tileable) */
function bump(h: Float32Array, w: number, ht: number, x: number, y: number, k: number) {
  const xl = h[y * w + ((x + w - 1) % w)],
    xr = h[y * w + ((x + 1) % w)];
  const yu = h[((y + ht - 1) % ht) * w + x],
    yd = h[((y + 1) % ht) * w + x];
  return 1 + ((xl - xr) * 0.7 + (yu - yd) * 0.7) * k;
}

export function makeGrass(S = 512): THREE.DataTexture {
  const n1 = tileNoise(S, S, 3, 3, 4, 11);
  const n2 = tileNoise(S, S, 12, 12, 4, 12);
  const n3 = tileNoise(S, S, 48, 48, 2, 13);
  const n4 = tileNoise(S, S, 2, 2, 3, 14);
  const rnd = mulberry32(17);
  const d = new Uint8Array(S * S * 4);
  const hgt = new Float32Array(S * S);
  for (let i = 0; i < hgt.length; i++) hgt[i] = n2[i] * 0.6 + n3[i] * 0.4;
  for (let y = 0; y < S; y++)
    for (let x = 0; x < S; x++) {
      const i = y * S + x;
      const v = n2[i] * 0.55 + n3[i] * 0.45;
      const patch = smoothstep(0.35, 0.75, n1[i]);
      const dry = smoothstep(0.55, 0.78, n4[i]);
      let r = mix(0.1, 0.3, v) * (0.8 + patch * 0.3);
      let g = mix(0.22, 0.46, v) * (0.85 + patch * 0.25);
      let b = mix(0.05, 0.12, v);
      r = mix(r, 0.46, dry * 0.5);
      g = mix(g, 0.42, dry * 0.4);
      b = mix(b, 0.15, dry * 0.4);
      const sh = bump(hgt, S, S, x, y, 5) * (0.92 + rnd() * 0.16);
      d[i * 4] = to8(r * sh);
      d[i * 4 + 1] = to8(g * sh);
      d[i * 4 + 2] = to8(b * sh);
      d[i * 4 + 3] = 255;
    }
  return toTexture(S, S, d);
}

export function makeRock(S = 512): THREE.DataTexture {
  const n1 = tileNoise(S, S, 4, 4, 5, 21);
  const n2 = tileNoise(S, S, 8, 8, 5, 22);
  const n3 = tileNoise(S, S, 2, 10, 4, 23); // stratified
  const rnd = mulberry32(24);
  const d = new Uint8Array(S * S * 4);
  const hgt = new Float32Array(S * S);
  for (let i = 0; i < hgt.length; i++) {
    const ridge = 1 - Math.abs(n2[i] * 2 - 1);
    hgt[i] = n1[i] * 0.5 + ridge * ridge * 0.35 + n3[i] * 0.15;
  }
  for (let y = 0; y < S; y++)
    for (let x = 0; x < S; x++) {
      const i = y * S + x;
      const v = hgt[i];
      const crack = smoothstep(0.86, 0.97, 1 - Math.abs(n2[i] * 2 - 1));
      const base = mix(0.3, 0.6, v);
      const warm = n3[i];
      let r = base * (0.95 + warm * 0.12);
      let g = base * (0.92 + warm * 0.05);
      let b = base * (0.88 - warm * 0.06);
      const sh = bump(hgt, S, S, x, y, 6) * (0.93 + rnd() * 0.14) * (1 - crack * 0.45);
      r *= sh;
      g *= sh;
      b *= sh;
      d[i * 4] = to8(r);
      d[i * 4 + 1] = to8(g);
      d[i * 4 + 2] = to8(b);
      d[i * 4 + 3] = 255;
    }
  return toTexture(S, S, d);
}

export function makeSand(S = 256): THREE.DataTexture {
  const n1 = tileNoise(S, S, 4, 4, 4, 31);
  const n2 = tileNoise(S, S, 3, 14, 3, 32);
  const rnd = mulberry32(33);
  const d = new Uint8Array(S * S * 4);
  const hgt = new Float32Array(S * S);
  for (let i = 0; i < hgt.length; i++) hgt[i] = n2[i] * 0.7 + n1[i] * 0.3;
  for (let y = 0; y < S; y++)
    for (let x = 0; x < S; x++) {
      const i = y * S + x;
      const sh = bump(hgt, S, S, x, y, 3) * (0.9 + rnd() * 0.2);
      const v = n1[i];
      d[i * 4] = to8(mix(0.74, 0.88, v) * sh);
      d[i * 4 + 1] = to8(mix(0.64, 0.78, v) * sh);
      d[i * 4 + 2] = to8(mix(0.44, 0.55, v) * sh);
      d[i * 4 + 3] = 255;
    }
  return toTexture(S, S, d);
}

export function makeDirt(S = 256): THREE.DataTexture {
  const n1 = tileNoise(S, S, 4, 4, 4, 41);
  const n2 = tileNoise(S, S, 32, 32, 2, 42);
  const rnd = mulberry32(43);
  const d = new Uint8Array(S * S * 4);
  for (let y = 0; y < S; y++)
    for (let x = 0; x < S; x++) {
      const i = y * S + x;
      const peb = smoothstep(0.62, 0.8, n2[i]);
      const v = n1[i];
      const sh = (0.85 + rnd() * 0.3) * (1 + peb * 0.35);
      d[i * 4] = to8(mix(0.28, 0.46, v) * sh);
      d[i * 4 + 1] = to8(mix(0.21, 0.35, v) * sh);
      d[i * 4 + 2] = to8(mix(0.14, 0.24, v) * sh);
      d[i * 4 + 3] = 255;
    }
  return toTexture(S, S, d);
}

// ---------- asphalt ----------
export interface Mark {
  x: number; // lateral position in m (0 = center)
  w: number;
  color: [number, number, number];
  dash?: number;
  gap?: number;
}

export function makeAsphalt(w: number, h: number, W: number, L: number, lanes: number[], marks: Mark[], seed: number, dustyEdge = true): THREE.DataTexture {
  const nLow = tileNoise(w, h, 3, 6, 4, seed);
  const nMid = tileNoise(w, h, 12, 24, 3, seed + 1);
  const nCrack = tileNoise(w, h, 8, 16, 4, seed + 2);
  const nWear = tileNoise(w, h, 32, 64, 2, seed + 3);
  const rnd = mulberry32(seed + 4);
  const d = new Uint8Array(w * h * 4);
  const pxM = W / w;
  for (let y = 0; y < h; y++) {
    const l = ((y + 0.5) / h) * L;
    for (let x = 0; x < w; x++) {
      const i = y * w + x;
      const m = ((x + 0.5) / w) * W - W / 2;
      const am = Math.abs(m);
      let v = 0.15 + (nLow[i] - 0.5) * 0.08 + (nMid[i] - 0.5) * 0.06;
      // tire tracks
      let tr = 0;
      for (const c of lanes) {
        tr = Math.max(tr, Math.exp(-(((m - c - 0.85) / 0.35) ** 2)), Math.exp(-(((m - c + 0.85) / 0.35) ** 2)));
      }
      v *= 1 - tr * 0.2 * (0.5 + nLow[i]);
      // cracks
      const ridge = 1 - Math.abs(nCrack[i] * 2 - 1);
      v *= 1 - smoothstep(0.955, 0.998, ridge) * 0.35;
      // patches
      v *= 1 + (smoothstep(0.62, 0.7, nMid[i]) - 0.0) * 0.07;
      v += (rnd() - 0.5) * 0.045;
      let r = v,
        g = v,
        b = v * 1.03;
      // markings
      for (const mk of marks) {
        const dx = Math.abs(m - mk.x) - mk.w / 2;
        let cov = 1 - smoothstep(-pxM * 0.7, pxM * 0.7, dx);
        if (cov <= 0) continue;
        if (mk.dash) {
          const per = mk.dash + (mk.gap ?? mk.dash);
          const ll = (((l % per) + per) % per) - 0.0;
          const pxl = L / h;
          cov *= smoothstep(-pxl, pxl, ll) * (1 - smoothstep(mk.dash - pxl, mk.dash + pxl, ll));
        }
        const wear = 0.72 + 0.28 * smoothstep(0.25, 0.7, nWear[i]) - (rnd() < 0.06 ? 0.25 : 0);
        cov *= clamp(wear, 0.3, 1) * (0.9 + nLow[i] * 0.15);
        r = mix(r, mk.color[0] * (0.88 + rnd() * 0.12), cov);
        g = mix(g, mk.color[1] * (0.88 + rnd() * 0.12), cov);
        b = mix(b, mk.color[2] * (0.88 + rnd() * 0.12), cov);
      }
      // dusty edges
      const edge = dustyEdge ? smoothstep(W / 2 - 0.55, W / 2, am) : 0;
      r = mix(r, 0.34, edge * 0.6);
      g = mix(g, 0.31, edge * 0.6);
      b = mix(b, 0.26, edge * 0.6);
      d[i * 4] = to8(r);
      d[i * 4 + 1] = to8(g);
      d[i * 4 + 2] = to8(b);
      d[i * 4 + 3] = 255;
    }
  }
  return toTexture(w, h, d, false);
}

const WHITE: [number, number, number] = [0.92, 0.92, 0.9];
const YELLOW: [number, number, number] = [0.92, 0.72, 0.12];

export function makeStreetTex() {
  return makeAsphalt(512, 1024, 12, 18, [-3, 3], [
    { x: 0, w: 0.14, color: YELLOW, dash: 4.5, gap: 4.5 },
    { x: -5.2, w: 0.13, color: WHITE },
    { x: 5.2, w: 0.13, color: WHITE },
  ], 100);
}
export function makeCountryTex() {
  return makeAsphalt(512, 1024, 11, 18, [-2.7, 2.7], [
    { x: -0.1, w: 0.12, color: YELLOW },
    { x: 0.1, w: 0.12, color: YELLOW },
    { x: -4.8, w: 0.15, color: WHITE },
    { x: 4.8, w: 0.15, color: WHITE },
  ], 200);
}
export function makeHighwayTex() {
  return makeAsphalt(1024, 1024, 17, 24, [-5.6, -1.8, 1.8, 5.6], [
    { x: -0.14, w: 0.13, color: YELLOW },
    { x: 0.14, w: 0.13, color: YELLOW },
    { x: -3.6, w: 0.14, color: WHITE, dash: 3, gap: 9 },
    { x: 3.6, w: 0.14, color: WHITE, dash: 3, gap: 9 },
    { x: -7.6, w: 0.2, color: WHITE },
    { x: 7.6, w: 0.2, color: WHITE },
  ], 300);
}
/** plain asphalt for junctions (world-space tiled 12m) */
export function makeJunctionTex() {
  const t = makeAsphalt(512, 512, 12, 12, [-3, 3], [], 400, false);
  t.wrapS = THREE.RepeatWrapping;
  return t;
}

// ---------- concrete pavement ----------
export function makeConcrete(S = 512): THREE.DataTexture {
  const n1 = tileNoise(S, S, 4, 4, 4, 51);
  const n2 = tileNoise(S, S, 24, 24, 3, 52);
  const rnd = mulberry32(53);
  const d = new Uint8Array(S * S * 4);
  const slab = S / 4; // 4 slabs per tile
  for (let y = 0; y < S; y++)
    for (let x = 0; x < S; x++) {
      const i = y * S + x;
      const jx = Math.min(x % slab, slab - (x % slab));
      const jy = Math.min(y % slab, slab - (y % slab));
      const joint = 1 - smoothstep(0, 2.2, Math.min(jx, jy));
      const slabId = Math.floor(x / slab) * 7 + Math.floor(y / slab) * 13;
      const tone = 0.62 + ((slabId * 37) % 11) * 0.006;
      let v = tone + (n1[i] - 0.5) * 0.1 + (n2[i] - 0.5) * 0.06 + (rnd() - 0.5) * 0.04;
      v *= 1 - joint * 0.4;
      d[i * 4] = to8(v);
      d[i * 4 + 1] = to8(v * 0.98);
      d[i * 4 + 2] = to8(v * 0.95);
      d[i * 4 + 3] = 255;
    }
  return toTexture(S, S, d);
}

// ---------- building facade ----------
export function makeFacade(S = 512): THREE.DataTexture {
  const cells = 8;
  const cs = S / cells;
  const rnd = mulberry32(61);
  const noise = tileNoise(S, S, 8, 8, 3, 62);
  const d = new Uint8Array(S * S * 4);
  const cellType: number[] = [];
  for (let i = 0; i < cells * cells; i++) {
    const r = rnd();
    cellType.push(r < 0.6 ? 0 : r < 0.78 ? 1 : r < 0.9 ? 2 : r < 0.96 ? 3 : 4);
  }
  for (let y = 0; y < S; y++)
    for (let x = 0; x < S; x++) {
      const cx = Math.floor(x / cs),
        cy = Math.floor(y / cs);
      const u = (x % cs) / cs,
        v = (y % cs) / cs; // v: 0 at top of image
      const i = y * S + x;
      const type = cellType[cy * cells + cx];
      // wall
      const dirt = noise[i];
      let wr = 0.84 + (dirt - 0.5) * 0.12,
        wg = wr,
        wb = wr;
      let a = 0;
      const inX = u > 0.12 && u < 0.88;
      const inY = v > 0.14 && v < 0.84;
      if (inX && inY) {
        const mull = Math.abs(u - 0.5) < 0.018;
        if (mull) {
          wr = wg = wb = 0.35;
        } else {
          a = 255;
          const grad = 1 - v; // lighter at top (sky reflection)
          let r = 0.2,
            g = 0.3,
            b = 0.42;
          const k = 0.7 + grad * 0.7 + (dirt - 0.5) * 0.3;
          if (type === 1) {
            r = 0.09;
            g = 0.12;
            b = 0.17;
          } else if (type === 2) {
            r = 0.72;
            g = 0.66;
            b = 0.55;
          } else if (type === 3) {
            r = 0.95;
            g = 0.78;
            b = 0.46;
          } else if (type === 4) {
            r = 0.4;
            g = 0.5;
            b = 0.55;
          }
          wr = r * k;
          wg = g * k;
          wb = b * k;
        }
      } else if (inX && v >= 0.84 && v < 0.9) {
        wr = wg = wb = 0.55; // sill shadow
      }
      d[i * 4] = to8(wr);
      d[i * 4 + 1] = to8(wg);
      d[i * 4 + 2] = to8(wb);
      d[i * 4 + 3] = a;
    }
  return toTexture(S, S, d);
}

// ---------- clouds / sprites ----------
export function makeCloudTexture(): THREE.CanvasTexture {
  const c = document.createElement('canvas');
  c.width = c.height = 256;
  const ctx = c.getContext('2d')!;
  const rnd = mulberry32(77);
  ctx.clearRect(0, 0, 256, 256);
  for (let i = 0; i < 36; i++) {
    const a = rnd() * Math.PI * 2;
    const r = rnd() * 70;
    const x = 128 + Math.cos(a) * r * 1.3;
    const y = 128 + Math.sin(a) * r * 0.55;
    const rad = 28 + rnd() * 42;
    const g = ctx.createRadialGradient(x, y, 0, x, y, rad);
    g.addColorStop(0, 'rgba(255,255,255,0.45)');
    g.addColorStop(0.6, 'rgba(255,255,255,0.16)');
    g.addColorStop(1, 'rgba(255,255,255,0)');
    ctx.fillStyle = g;
    ctx.fillRect(0, 0, 256, 256);
  }
  const t = new THREE.CanvasTexture(c);
  t.colorSpace = THREE.SRGBColorSpace;
  return t;
}

export function makeGlowTexture(): THREE.CanvasTexture {
  const c = document.createElement('canvas');
  c.width = c.height = 64;
  const ctx = c.getContext('2d')!;
  const g = ctx.createRadialGradient(32, 32, 0, 32, 32, 32);
  g.addColorStop(0, 'rgba(255,255,255,1)');
  g.addColorStop(0.3, 'rgba(255,255,255,0.4)');
  g.addColorStop(1, 'rgba(255,255,255,0)');
  ctx.fillStyle = g;
  ctx.fillRect(0, 0, 64, 64);
  return new THREE.CanvasTexture(c);
}
