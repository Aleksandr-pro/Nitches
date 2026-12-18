import { clamp, fbm, lerp, makeNoise2D, mulberry32, smoothstep } from './noise';

export const WORLD = 8000;
export const HALF = WORLD / 2;
export const N = 1280; // terrain segments per side
export const CELL = WORLD / N;
export const W1 = N + 1;
export const WATER_LEVEL = 0;
export const PITCH = 100;
export const STREET_W = 12;
export const BLOCK = PITCH - STREET_W;
export const PLATE_H = 0.18;

export type RoadKind = 'highway' | 'country';

export interface City {
  name: string;
  kind: 'metro' | 'town' | 'village';
  cx: number;
  cz: number;
  y: number;
  nx: number;
  nz: number;
  ox: number; // grid origin (first street line)
  oz: number;
  flatR: number;
  radius: number; // max radius from center to grid corner
  parks: Set<number>; // block index j*nx+i
}

export interface Chain {
  x: Float32Array;
  z: Float32Array;
  y: Float32Array;
  s: Float32Array;
  len: number;
  kind: RoadKind;
  width: number;
}

export interface RoadNode {
  x: number;
  y: number;
  z: number;
  r: number;
}

export interface Orb {
  x: number;
  y: number;
  z: number;
  dirX: number;
  dirZ: number;
  sky: boolean;
  taken: boolean;
}

export const SURF = { GRASS: 0, ASPHALT: 1, SIDEWALK: 2, SAND: 3, ROCK: 4, SNOW: 5, WATER: 6, DIRT: 7 } as const;

export class World {
  heights = new Float32Array(W1 * W1);
  roadW = new Float32Array(W1 * W1); // road carve weight (0..1)
  cities: City[] = [];
  chains: Chain[] = [];
  nodes: RoadNode[] = [];
  orbs: Orb[] = [];
  peak = { x: 0, z: 0, y: 0 };
  summit = { x: 0, z: 0, y: 0 };
  private noiseA = makeNoise2D(1337);
  private noiseB = makeNoise2D(7331);
  private noiseC = makeNoise2D(4242);
  private roadHash = new Map<number, number[]>();
  private sx: number[] = [];
  private sz: number[] = [];
  private shw: number[] = [];
  private stx: number[] = [];
  private stz: number[] = [];

  // ---------- terrain ----------
  rawHeight(x: number, z: number): number {
    const nA = this.noiseA,
      nB = this.noiseB;
    const wx = x + nB(x * 0.0004, z * 0.0004) * 320;
    const wz = z + nB(x * 0.0004 + 5.2, z * 0.0004 + 1.3) * 320;
    const hills = fbm(nA, wx * 0.0008, wz * 0.0008, 5);
    let h = 24 + hills * 30 + fbm(nA, x * 0.004 + 40, z * 0.004, 3) * 5;
    // northern mountains
    const mm = smoothstep(-0.02, -0.7, wz / 4000 + 0.12 * (wx / 4000));
    let ridge = 1 - Math.abs(fbm(nB, wx * 0.0013 + 10, wz * 0.0013, 5));
    ridge = ridge * ridge;
    h += mm * (110 + ridge * 430);
    h += 300 * Math.exp(-((x - 600) ** 2 + (z + 2800) ** 2) / (2 * 650 * 650));
    h += 200 * Math.exp(-((x + 900) ** 2 + (z + 2600) ** 2) / (2 * 520 * 520));
    // south-west sea
    const q = (wz - wx) / 4000;
    h -= smoothstep(0.5, 1.15, q) * 85;
    // lakes
    const lake = (cx: number, cz: number, r: number, depth: number) => {
      const d = Math.hypot(x - cx, z - cz) * (1 + 0.28 * this.noiseC((x - cx) * 0.004, (z - cz) * 0.004));
      const m = smoothstep(r, r * 0.35, d);
      h = lerp(h, depth, m);
    };
    lake(1350, 450, 520, -24);
    lake(-250, -850, 260, -14);
    // fine detail
    h += fbm(this.noiseC, x * 0.018, z * 0.018, 3) * 1.6;
    // island edge
    const e = Math.max(Math.abs(x), Math.abs(z));
    h = lerp(h, -70, smoothstep(3300, 3980, e + 80 * this.noiseC(x * 0.003, z * 0.003)));
    return h;
  }

  baseHeight(x: number, z: number): number {
    let h = this.rawHeight(x, z);
    for (const c of this.cities) {
      const d = Math.hypot(x - c.cx, z - c.cz);
      if (d < c.flatR + 320) {
        h = lerp(h, c.y, smoothstep(c.flatR + 320, c.flatR, d));
      }
    }
    return h;
  }

  heightAt(x: number, z: number): number {
    let gx = (x + HALF) / CELL;
    let gz = (z + HALF) / CELL;
    gx = clamp(gx, 0, N - 0.0001);
    gz = clamp(gz, 0, N - 0.0001);
    const i = Math.floor(gx),
      j = Math.floor(gz);
    const fx = gx - i,
      fz = gz - j;
    const k = j * W1 + i;
    const h = this.heights;
    const a = h[k],
      b = h[k + 1],
      c = h[k + W1],
      d = h[k + W1 + 1];
    return lerp(lerp(a, b, fx), lerp(c, d, fx), fz);
  }

  slopeAt(x: number, z: number): number {
    const e = 4;
    const dx = this.heightAt(x + e, z) - this.heightAt(x - e, z);
    const dz = this.heightAt(x, z + e) - this.heightAt(x, z - e);
    return Math.hypot(dx, dz) / (2 * e);
  }

  roadWeightAt(x: number, z: number): number {
    let gx = (x + HALF) / CELL;
    let gz = (z + HALF) / CELL;
    gx = clamp(gx, 0, N - 0.0001);
    gz = clamp(gz, 0, N - 0.0001);
    const i = Math.floor(gx),
      j = Math.floor(gz);
    return this.roadW[j * W1 + i];
  }

  // ---------- cities ----------
  cityAt(x: number, z: number, margin = 0): City | null {
    for (const c of this.cities) {
      const x1 = c.ox + c.nx * PITCH;
      const z1 = c.oz + c.nz * PITCH;
      if (x > c.ox - margin - STREET_W / 2 && x < x1 + margin + STREET_W / 2 && z > c.oz - margin - STREET_W / 2 && z < z1 + margin + STREET_W / 2) return c;
    }
    return null;
  }

  nearestCity(x: number, z: number): { c: City; d: number } | null {
    let best: City | null = null;
    let bd = 1e9;
    for (const c of this.cities) {
      const d = Math.hypot(x - c.cx, z - c.cz);
      if (d < bd) {
        bd = d;
        best = c;
      }
    }
    return best ? { c: best, d: bd } : null;
  }

  /** 0 = outside, 1 = street, 2 = block plate */
  cityCell(c: City, x: number, z: number): number {
    const lx = x - c.ox,
      lz = z - c.oz;
    const w = c.nx * PITCH,
      h = c.nz * PITCH;
    const hs = STREET_W / 2;
    if (lx < -hs || lz < -hs || lx > w + hs || lz > h + hs) return 0;
    const mx = ((lx % PITCH) + PITCH) % PITCH;
    const mz = ((lz % PITCH) + PITCH) % PITCH;
    const onX = mx < hs || mx > PITCH - hs;
    const onZ = mz < hs || mz > PITCH - hs;
    if (onX || onZ) return 1;
    return 2;
  }

  surfaceAt(x: number, z: number): number {
    const city = this.cityAt(x, z);
    if (city) {
      const c = this.cityCell(city, x, z);
      if (c === 1) return SURF.ASPHALT;
      if (c === 2) return city.parks.has(Math.floor((z - city.oz) / PITCH) * city.nx + Math.floor((x - city.ox) / PITCH)) ? SURF.GRASS : SURF.SIDEWALK;
    }
    // highways
    const key = (Math.floor(x / 16) + 1000) * 4096 + (Math.floor(z / 16) + 1000);
    for (let ox = -1; ox <= 1; ox++) {
      for (let oz = -1; oz <= 1; oz++) {
        const arr = this.roadHash.get(key + ox * 4096 + oz);
        if (!arr) continue;
        for (let k = 0; k < arr.length; k++) {
          const i = arr[k];
          const dx = this.sx[i] - x,
            dz = this.sz[i] - z;
          if (dx * dx + dz * dz < this.shw[i] * this.shw[i]) return SURF.ASPHALT;
        }
      }
    }
    const h = this.heightAt(x, z);
    if (h < WATER_LEVEL - 0.2) return SURF.WATER;
    if (h < 3.2) return SURF.SAND;
    const sl = this.slopeAt(x, z);
    if (h > 430) return sl > 0.9 ? SURF.ROCK : SURF.SNOW;
    if (sl > 0.75) return SURF.ROCK;
    if (this.roadWeightAt(x, z) > 0.1) return SURF.DIRT;
    return SURF.GRASS;
  }

  nearestRoadPoint(x: number, z: number, maxR: number): { x: number; z: number; tx: number; tz: number } | null {
    let best = -1;
    let bd = maxR * maxR;
    const r = Math.ceil(maxR / 16);
    const cx = Math.floor(x / 16),
      cz = Math.floor(z / 16);
    for (let ox = -r; ox <= r; ox++)
      for (let oz = -r; oz <= r; oz++) {
        const arr = this.roadHash.get((cx + ox + 1000) * 4096 + (cz + oz + 1000));
        if (!arr) continue;
        for (const i of arr) {
          const dx = this.sx[i] - x,
            dz = this.sz[i] - z;
          const d = dx * dx + dz * dz;
          if (d < bd) {
            bd = d;
            best = i;
          }
        }
      }
    if (best < 0) return null;
    return { x: this.sx[best], z: this.sz[best], tx: this.stx[best], tz: this.stz[best] };
  }

  groundHeight(x: number, z: number): number {
    let h = this.heightAt(x, z);
    const city = this.cityAt(x, z);
    if (city && this.cityCell(city, x, z) === 2) h += PLATE_H;
    return h;
  }

  locationName(x: number, z: number): string {
    const nc = this.nearestCity(x, z);
    if (nc && nc.d < nc.c.radius + 250) return nc.c.name;
    const h = this.heightAt(x, z);
    if (h < -1) return 'Открытое море';
    if (h < 6 && x - 0 < 0 && z > 0) return 'Побережье';
    if (h > 430) return 'Заснеженные вершины';
    if (h > 180) return 'Горный перевал';
    if (Math.hypot(x - 1350, z - 450) < 700) return 'Озеро Зеркальное';
    return 'Долина Сосен';
  }

  // ---------- generation ----------
  async generate(progress: (p: number, label: string) => void) {
    const tick = () => new Promise<void>((r) => setTimeout(r, 0));

    // --- pick city sites
    progress(0.02, 'Выбираем места для городов…');
    await tick();
    const specs: { name: string; kind: City['kind']; hint: [number, number]; nx: number; nz: number }[] = [
      { name: 'Солнечная Гавань', kind: 'metro', hint: [-1200, 800], nx: 9, nz: 8 },
      { name: 'Новый Холм', kind: 'town', hint: [1500, -800], nx: 6, nz: 6 },
      { name: 'Озёрный', kind: 'town', hint: [1900, 1700], nx: 5, nz: 5 },
      { name: 'Горный Приют', kind: 'village', hint: [-300, -1900], nx: 3, nz: 3 },
      { name: 'Лазурный Берег', kind: 'town', hint: [-2200, 2200], nx: 4, nz: 4 },
      { name: 'Сосновка', kind: 'village', hint: [300, 1500], nx: 3, nz: 3 },
    ];
    const rnd = mulberry32(99);
    for (const sp of specs) {
      const extX = (sp.nx * PITCH) / 2,
        extZ = (sp.nz * PITCH) / 2;
      const rad = Math.hypot(extX, extZ);
      let found: [number, number] | null = null;
      for (let r = 0; r <= 2200 && !found; r += 100) {
        const steps = r === 0 ? 1 : Math.max(8, Math.floor((r * Math.PI * 2) / 160));
        for (let s = 0; s < steps && !found; s++) {
          const a = (s / steps) * Math.PI * 2;
          const px = sp.hint[0] + Math.cos(a) * r;
          const pz = sp.hint[1] + Math.sin(a) * r;
          if (Math.max(Math.abs(px), Math.abs(pz)) > 3000) continue;
          const hc = this.rawHeight(px, pz);
          if (hc < 11 || hc > 48) continue;
          let ok = true;
          let mn = 1e9,
            mx = -1e9;
          for (let k = 0; k < 12 && ok; k++) {
            const aa = (k / 12) * Math.PI * 2;
            for (const rr of [0.55, 1.0]) {
              const hh = this.rawHeight(px + Math.cos(aa) * (rad + 60) * rr, pz + Math.sin(aa) * (rad + 60) * rr);
              if (hh < 6) ok = false;
              mn = Math.min(mn, hh);
              mx = Math.max(mx, hh);
            }
          }
          if (!ok || mx - mn > 55) continue;
          if (this.cities.some((c) => Math.hypot(c.cx - px, c.cz - pz) < c.radius + rad + 500)) continue;
          found = [px, pz];
        }
      }
      if (!found) continue;
      const [cx0, cz0] = found;
      // snap so streets align to a nice 10m grid
      const cx = Math.round(cx0 / 10) * 10,
        cz = Math.round(cz0 / 10) * 10;
      let y = 0;
      let cnt = 0;
      for (let k = 0; k < 9; k++) {
        const aa = (k / 8) * Math.PI * 2;
        const rr = k === 8 ? 0 : rad * 0.5;
        y += this.rawHeight(cx + Math.cos(aa) * rr, cz + Math.sin(aa) * rr);
        cnt++;
      }
      y = Math.max(9, y / cnt);
      const parks = new Set<number>();
      for (let b = 0; b < sp.nx * sp.nz; b++) {
        const bi = b % sp.nx,
          bj = Math.floor(b / sp.nx);
        const dn = Math.hypot(bi + 0.5 - sp.nx / 2, bj + 0.5 - sp.nz / 2) / (Math.max(sp.nx, sp.nz) / 2);
        if (dn > 0.25 && rnd() < (sp.kind === 'village' ? 0.12 : 0.09)) parks.add(b);
      }
      this.cities.push({
        name: sp.name,
        kind: sp.kind,
        cx,
        cz,
        y,
        nx: sp.nx,
        nz: sp.nz,
        ox: cx - extX,
        oz: cz - extZ,
        flatR: rad + 70,
        radius: rad,
        parks,
      });
    }

    // --- base height field
    for (let j = 0; j < W1; j++) {
      const z = -HALF + j * CELL;
      for (let i = 0; i < W1; i++) {
        this.heights[j * W1 + i] = this.baseHeight(-HALF + i * CELL, z);
      }
      if (j % 40 === 0) {
        progress(0.05 + 0.4 * (j / W1), 'Лепим холмы, горы и побережье…');
        await tick();
      }
    }

    // --- road routing
    progress(0.46, 'Прокладываем трассы…');
    await tick();
    this.buildRoads();

    // --- carve roads into terrain
    progress(0.6, 'Прорезаем дороги в рельефе…');
    await tick();
    this.carveRoads();

    // find highest point
    let best = -1e9;
    for (let j = 0; j < W1; j += 4)
      for (let i = 0; i < W1; i += 4) {
        const h = this.heights[j * W1 + i];
        if (h > best) {
          best = h;
          this.peak = { x: -HALF + i * CELL, z: -HALF + j * CELL, y: h };
        }
      }
    this.makeOrbs();
    progress(0.7, 'Мир готов');
  }

  // ---------- road routing ----------
  private buildRoads() {
    const GS = 80;
    const GN = WORLD / GS;
    const gh = new Float32Array(GN * GN);
    const gx = (i: number) => -HALF + (i + 0.5) * GS;
    for (let j = 0; j < GN; j++)
      for (let i = 0; i < GN; i++) {
        // average a few samples to avoid tiny spikes
        gh[j * GN + i] = this.heightAt(gx(i), gx(j));
      }
    const cityMask = new Uint8Array(GN * GN);
    for (let j = 0; j < GN; j++)
      for (let i = 0; i < GN; i++) {
        const c = this.cityAt(gx(i), gx(j), -25);
        if (c) cityMask[j * GN + i] = 1;
      }

    const dirs: [number, number][] = [];
    for (let dx = -2; dx <= 2; dx++)
      for (let dz = -2; dz <= 2; dz++) {
        if (!dx && !dz) continue;
        if (Math.abs(dx) === 2 && Math.abs(dz) === 2) continue;
        dirs.push([dx, dz]);
      }

    const used = new Map<number, RoadKind>();
    const ekey = (a: number, b: number) => (a < b ? a * 100000 + b : b * 100000 + a);
    const term = new Map<number, [number, number]>();
    const adj = new Map<number, Set<number>>();

    const route = (sx: number, sz: number, tx: number, tz: number, kind: RoadKind, grade: number) => {
      const si = clamp(Math.floor((sx + HALF) / GS), 0, GN - 1),
        sj = clamp(Math.floor((sz + HALF) / GS), 0, GN - 1);
      const ti = clamp(Math.floor((tx + HALF) / GS), 0, GN - 1),
        tj = clamp(Math.floor((tz + HALF) / GS), 0, GN - 1);
      const start = sj * GN + si,
        goal = tj * GN + ti;
      const dist = new Float32Array(GN * GN).fill(1e12);
      const prev = new Int32Array(GN * GN).fill(-1);
      const closed = new Uint8Array(GN * GN);
      // binary heap
      const heap: [number, number][] = [];
      const push = (f: number, n: number) => {
        heap.push([f, n]);
        let i = heap.length - 1;
        while (i > 0) {
          const p = (i - 1) >> 1;
          if (heap[p][0] <= heap[i][0]) break;
          [heap[p], heap[i]] = [heap[i], heap[p]];
          i = p;
        }
      };
      const pop = () => {
        const top = heap[0];
        const last = heap.pop()!;
        if (heap.length) {
          heap[0] = last;
          let i = 0;
          for (;;) {
            const l = i * 2 + 1,
              r = l + 1;
            let m = i;
            if (l < heap.length && heap[l][0] < heap[m][0]) m = l;
            if (r < heap.length && heap[r][0] < heap[m][0]) m = r;
            if (m === i) break;
            [heap[m], heap[i]] = [heap[i], heap[m]];
            i = m;
          }
        }
        return top;
      };
      dist[start] = 0;
      push(0, start);
      while (heap.length) {
        const [, cur] = pop();
        if (closed[cur]) continue;
        closed[cur] = 1;
        if (cur === goal) break;
        const ci = cur % GN,
          cj = (cur / GN) | 0;
        for (const [dx, dz] of dirs) {
          const ni = ci + dx,
            nj = cj + dz;
          if (ni < 2 || nj < 2 || ni >= GN - 2 || nj >= GN - 2) continue;
          const nn = nj * GN + ni;
          if (closed[nn]) continue;
          const h0 = gh[cur],
            h1 = gh[nn];
          if (h1 < 4.5 || h0 < 4.5) continue;
          const d = Math.hypot(dx, dz) * GS;
          const g = Math.abs(h1 - h0) / d;
          let mult = 1 + Math.pow(g / grade, 2) * 1.6;
          if (cityMask[nn] && nn !== goal && nn !== start) mult *= 6;
          if (used.has(ekey(cur, nn))) mult *= 0.3;
          const nd = dist[cur] + d * mult;
          if (nd < dist[nn]) {
            dist[nn] = nd;
            prev[nn] = cur;
            const hx = (ni - ti) * GS,
              hz = (nj - tj) * GS;
            push(nd + Math.hypot(hx, hz), nn);
          }
        }
      }
      if (prev[goal] < 0 && start !== goal) return false;
      const path: number[] = [];
      for (let c = goal; c !== -1; c = prev[c]) path.push(c);
      path.reverse();
      term.set(path[0], [sx, sz]);
      term.set(path[path.length - 1], [tx, tz]);
      for (let k = 0; k < path.length - 1; k++) {
        const a = path[k],
          b = path[k + 1];
        const e = ekey(a, b);
        if (!used.has(e) || kind === 'highway') used.set(e, kind);
        if (!adj.has(a)) adj.set(a, new Set());
        if (!adj.has(b)) adj.set(b, new Set());
        adj.get(a)!.add(b);
        adj.get(b)!.add(a);
      }
      return true;
    };

    const nodeFor = (from: City, to: { x: number; z: number }) => {
      // pick border intersection nearest to target
      let best: [number, number] = [from.cx, from.cz];
      let bd = 1e12;
      for (let i = 0; i <= from.nx; i++)
        for (let j = 0; j <= from.nz; j++) {
          if (i !== 0 && j !== 0 && i !== from.nx && j !== from.nz) continue;
          const px = from.ox + i * PITCH,
            pz = from.oz + j * PITCH;
          const d = Math.hypot(px - to.x, pz - to.z);
          if (d < bd) {
            bd = d;
            best = [px, pz];
          }
        }
      return best;
    };

    const C = this.cities;
    const byName = (n: string) => C.find((c) => c.name === n);
    const pairs: [string, string, RoadKind][] = [
      ['Солнечная Гавань', 'Новый Холм', 'highway'],
      ['Солнечная Гавань', 'Сосновка', 'highway'],
      ['Сосновка', 'Озёрный', 'highway'],
      ['Новый Холм', 'Озёрный', 'highway'],
      ['Солнечная Гавань', 'Лазурный Берег', 'highway'],
      ['Новый Холм', 'Горный Приют', 'country'],
      ['Солнечная Гавань', 'Горный Приют', 'country'],
      ['Лазурный Берег', 'Сосновка', 'country'],
    ];
    const jobs: { a: City; b: City; kind: RoadKind; d: number }[] = [];
    for (const [an, bn, k] of pairs) {
      const a = byName(an),
        b = byName(bn);
      if (a && b) jobs.push({ a, b, kind: k, d: Math.hypot(a.cx - b.cx, a.cz - b.cz) });
    }
    jobs.sort((p, q) => p.d - q.d);
    for (const j of jobs) {
      const pa = nodeFor(j.a, { x: j.b.cx, z: j.b.cz });
      const pb = nodeFor(j.b, { x: j.a.cx, z: j.a.cz });
      route(pa[0], pa[1], pb[0], pb[1], j.kind, 0.07);
    }

    // mountain road: from village up towards the summit
    const village = byName('Горный Приют') ?? C[C.length - 1];
    if (village) {
      let bestH = -1e9;
      for (let j = 0; j < GN; j++)
        for (let i = 0; i < GN; i++) if (Math.hypot(gx(i) - village.cx, gx(j) - village.cz) < 3200) bestH = Math.max(bestH, gh[j * GN + i]);
      let target: [number, number] = [village.cx, village.cz];
      let bd = 1e12;
      for (let j = 0; j < GN; j++)
        for (let i = 0; i < GN; i++) {
          const h = gh[j * GN + i];
          if (h > bestH * 0.78 && h < bestH * 0.92) {
            const d = Math.hypot(gx(i) - village.cx, gx(j) - village.cz);
            if (d < bd) {
              bd = d;
              target = [gx(i), gx(j)];
            }
          }
        }
      const pa = nodeFor(village, { x: target[0], z: target[1] });
      if (route(pa[0], pa[1], target[0], target[1], 'country', 0.05)) {
        this.summit = { x: target[0], z: target[1], y: this.heightAt(target[0], target[1]) };
      }
    }

    // ---- convert graph to chains
    const isJ = (v: number) => (adj.get(v)?.size ?? 0) !== 2 || term.has(v);
    const pos = (v: number): [number, number] => term.get(v) ?? [gx(v % GN), gx((v / GN) | 0)];
    const visited = new Set<number>();
    const rawChains: { pts: [number, number][]; kind: RoadKind }[] = [];
    for (const [v, ns] of adj) {
      if (!isJ(v)) continue;
      for (const n of ns) {
        if (visited.has(ekey(v, n))) continue;
        const pts: [number, number][] = [pos(v)];
        let kind: RoadKind = used.get(ekey(v, n))!;
        visited.add(ekey(v, n));
        let prev = v,
          cur = n;
        pts.push(pos(cur));
        while (!isJ(cur)) {
          const nb = [...adj.get(cur)!];
          const next = nb[0] === prev ? nb[1] : nb[0];
          visited.add(ekey(cur, next));
          if (used.get(ekey(cur, next)) === 'highway') kind = 'highway';
          prev = cur;
          cur = next;
          pts.push(pos(cur));
        }
        rawChains.push({ pts, kind });
      }
    }

    const nodeMap = new Map<string, RoadNode>();
    const addNode = (x: number, z: number, hw: number) => {
      const k = `${Math.round(x / 4)}_${Math.round(z / 4)}`;
      const ex = nodeMap.get(k);
      if (ex) {
        ex.r = Math.max(ex.r, hw + 1.5);
        return ex;
      }
      const n: RoadNode = { x, z, y: 0, r: hw + 1.5 };
      nodeMap.set(k, n);
      return n;
    };

    for (const rc of rawChains) {
      let pts = rc.pts;
      for (let it = 0; it < 4; it++) {
        const np: [number, number][] = [pts[0]];
        for (let i = 0; i < pts.length - 1; i++) {
          const a = pts[i],
            b = pts[i + 1];
          np.push([a[0] * 0.75 + b[0] * 0.25, a[1] * 0.75 + b[1] * 0.25]);
          np.push([a[0] * 0.25 + b[0] * 0.75, a[1] * 0.25 + b[1] * 0.75]);
        }
        np.push(pts[pts.length - 1]);
        pts = np;
      }
      // resample ~3m
      const SP = 3;
      let total = 0;
      const cum = [0];
      for (let i = 1; i < pts.length; i++) {
        total += Math.hypot(pts[i][0] - pts[i - 1][0], pts[i][1] - pts[i - 1][1]);
        cum.push(total);
      }
      const cnt = Math.max(2, Math.round(total / SP) + 1);
      const x = new Float32Array(cnt),
        z = new Float32Array(cnt),
        y = new Float32Array(cnt),
        s = new Float32Array(cnt);
      let seg = 0;
      for (let i = 0; i < cnt; i++) {
        const d = (i / (cnt - 1)) * total;
        while (seg < cum.length - 2 && cum[seg + 1] < d) seg++;
        const t = (d - cum[seg]) / Math.max(1e-6, cum[seg + 1] - cum[seg]);
        x[i] = lerp(pts[seg][0], pts[seg + 1][0], t);
        z[i] = lerp(pts[seg][1], pts[seg + 1][1], t);
        s[i] = d;
      }
      // heights: smoothed terrain
      for (let i = 0; i < cnt; i++) y[i] = this.heightAt(x[i], z[i]);
      const y0 = y[0],
        y1 = y[cnt - 1];
      const tmp = new Float32Array(cnt);
      for (let pass = 0; pass < 6; pass++) {
        const R = 10;
        for (let i = 0; i < cnt; i++) {
          let sum = 0,
            c = 0;
          for (let k = -R; k <= R; k++) {
            const idx = clamp(i + k, 0, cnt - 1);
            sum += y[idx];
            c++;
          }
          tmp[i] = sum / c;
        }
        y.set(tmp);
      }
      // pin ends
      const blend = 45;
      for (let i = 0; i < cnt; i++) {
        const a = Math.max(0, 1 - i / blend);
        const b = Math.max(0, 1 - (cnt - 1 - i) / blend);
        y[i] += (y0 - y[0]) * a * a * (3 - 2 * a) + (y1 - y[cnt - 1]) * b * b * (3 - 2 * b);
      }
      const maxG = rc.kind === 'highway' ? 0.09 : 0.11;
      for (let i = 1; i < cnt; i++) y[i] = clamp(y[i], y[i - 1] - maxG * SP, y[i - 1] + maxG * SP);
      for (let i = cnt - 2; i >= 0; i--) y[i] = clamp(y[i], y[i + 1] - maxG * SP, y[i + 1] + maxG * SP);

      const width = rc.kind === 'highway' ? 17 : 11;
      this.chains.push({ x, z, y, s, len: total, kind: rc.kind, width });
      const n0 = addNode(x[0], z[0], width / 2);
      n0.y = y[0];
      const n1 = addNode(x[cnt - 1], z[cnt - 1], width / 2);
      n1.y = y[cnt - 1];
    }
    // snap node heights: use average of chain end heights meeting there
    this.nodes = [...nodeMap.values()];
    for (const n of this.nodes) {
      let sum = 0,
        c = 0;
      for (const ch of this.chains) {
        const e0 = Math.hypot(ch.x[0] - n.x, ch.z[0] - n.z) < 5;
        const e1 = Math.hypot(ch.x[ch.x.length - 1] - n.x, ch.z[ch.z.length - 1] - n.z) < 5;
        if (e0) {
          sum += ch.y[0];
          c++;
        }
        if (e1) {
          sum += ch.y[ch.y.length - 1];
          c++;
        }
      }
      if (c) n.y = sum / c;
    }
    // make chain ends exactly match node heights
    for (const ch of this.chains) {
      const L = ch.x.length;
      for (const n of this.nodes) {
        if (Math.hypot(ch.x[0] - n.x, ch.z[0] - n.z) < 5) {
          const d = n.y - ch.y[0];
          for (let i = 0; i < Math.min(L, 40); i++) ch.y[i] += d * (1 - i / 40) ** 2;
        }
        if (Math.hypot(ch.x[L - 1] - n.x, ch.z[L - 1] - n.z) < 5) {
          const d = n.y - ch.y[L - 1];
          for (let i = 0; i < Math.min(L, 40); i++) ch.y[L - 1 - i] += d * (1 - i / 40) ** 2;
        }
      }
    }
  }

  private carveRoads() {
    const base = this.heights.slice();
    const roadH = new Float32Array(W1 * W1);
    const best = new Float32Array(W1 * W1);
    const stamp = (x: number, z: number, y: number, hw: number) => {
      const plateau = hw + 3.5;
      const blend = 20;
      const R = plateau + blend;
      const i0 = Math.max(0, Math.floor((x - R + HALF) / CELL)),
        i1 = Math.min(N, Math.ceil((x + R + HALF) / CELL));
      const j0 = Math.max(0, Math.floor((z - R + HALF) / CELL)),
        j1 = Math.min(N, Math.ceil((z + R + HALF) / CELL));
      for (let j = j0; j <= j1; j++) {
        const vz = -HALF + j * CELL;
        for (let i = i0; i <= i1; i++) {
          const vx = -HALF + i * CELL;
          const d = Math.hypot(vx - x, vz - z);
          if (d >= R) continue;
          const w = d <= plateau ? 1 : 1 - smoothstep(plateau, R, d);
          const k = j * W1 + i;
          if (w > best[k]) {
            best[k] = w;
            roadH[k] = y;
          }
        }
      }
    };
    for (const ch of this.chains) {
      const hw = ch.width / 2;
      for (let i = 0; i < ch.x.length; i++) {
        stamp(ch.x[i], ch.z[i], ch.y[i], hw);
        // hash for surface queries
        const idx = this.sx.length;
        this.sx.push(ch.x[i]);
        this.sz.push(ch.z[i]);
        this.shw.push(hw + 0.5);
        {
          const a = Math.max(0, i - 1),
            b = Math.min(ch.x.length - 1, i + 1);
          const tx = ch.x[b] - ch.x[a],
            tz = ch.z[b] - ch.z[a];
          const tl = Math.hypot(tx, tz) || 1;
          this.stx.push(tx / tl);
          this.stz.push(tz / tl);
        }
        const key = (Math.floor(ch.x[i] / 16) + 1000) * 4096 + (Math.floor(ch.z[i] / 16) + 1000);
        let arr = this.roadHash.get(key);
        if (!arr) this.roadHash.set(key, (arr = []));
        arr.push(idx);
      }
    }
    for (const n of this.nodes) stamp(n.x, n.z, n.y, n.r);
    for (let k = 0; k < this.heights.length; k++) {
      if (best[k] > 0) this.heights[k] = lerp(base[k], roadH[k], best[k]);
      this.roadW[k] = best[k];
    }
    // flatten summit plaza
    if (this.summit.y) this.summit.y = this.heightAt(this.summit.x, this.summit.z);
  }

  private makeOrbs() {
    const rnd = mulberry32(5);
    for (const ch of this.chains) {
      const step = 520;
      for (let s = 260; s < ch.len - 100; s += step) {
        const i = clamp(Math.round(s / 3), 1, ch.x.length - 2);
        const dx = ch.x[i + 1] - ch.x[i - 1],
          dz = ch.z[i + 1] - ch.z[i - 1];
        const l = Math.hypot(dx, dz) || 1;
        this.orbs.push({ x: ch.x[i], y: ch.y[i] + 2.4, z: ch.z[i], dirX: dx / l, dirZ: dz / l, sky: false, taken: false });
      }
    }
    // downtown orbs on main avenue
    for (const c of this.cities) {
      if (c.kind === 'metro') {
        for (let i = 1; i < c.nx; i += 2) {
          const x = c.ox + i * PITCH + PITCH / 2,
            z = c.oz + Math.round(c.nz / 2) * PITCH;
          if (x < c.ox + c.nx * PITCH) this.orbs.push({ x, y: c.y + 2.4, z, dirX: 1, dirZ: 0, sky: false, taken: false });
        }
      }
    }
    // sky rings
    const sky: [number, number, number][] = [];
    for (const c of this.cities) sky.push([c.cx + (rnd() - 0.5) * 300, c.cz + (rnd() - 0.5) * 300, c.kind === 'metro' ? 260 : 120]);
    sky.push([this.peak.x, this.peak.z, 70]);
    sky.push([1350, 450, 60]);
    sky.push([-2400, 1200, 90]);
    for (const [x, z, a] of sky) {
      const y = Math.max(this.heightAt(x, z), 0) + a;
      this.orbs.push({ x, y, z, dirX: rnd() - 0.5, dirZ: rnd() - 0.5, sky: true, taken: false });
    }
  }
}
