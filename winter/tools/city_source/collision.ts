// Simple spatial-hash collision for buildings (AABB) and trees (circles)

const CELL = 32;
const key = (ix: number, iz: number) => (ix + 300) * 1024 + (iz + 300);

export interface Hit {
  x: number;
  z: number;
  nx: number;
  nz: number;
  hit: boolean;
  depth: number;
}

export class Collision {
  private bx0: number[] = [];
  private bx1: number[] = [];
  private bz0: number[] = [];
  private bz1: number[] = [];
  private boxCells = new Map<number, number[]>();
  private cx: number[] = [];
  private cz: number[] = [];
  private cr: number[] = [];
  private circCells = new Map<number, number[]>();

  addBox(x0: number, x1: number, z0: number, z1: number) {
    const id = this.bx0.length;
    this.bx0.push(x0);
    this.bx1.push(x1);
    this.bz0.push(z0);
    this.bz1.push(z1);
    for (let ix = Math.floor(x0 / CELL); ix <= Math.floor(x1 / CELL); ix++)
      for (let iz = Math.floor(z0 / CELL); iz <= Math.floor(z1 / CELL); iz++) {
        const k = key(ix, iz);
        let a = this.boxCells.get(k);
        if (!a) this.boxCells.set(k, (a = []));
        a.push(id);
      }
  }

  addCircle(x: number, z: number, r: number) {
    const id = this.cx.length;
    this.cx.push(x);
    this.cz.push(z);
    this.cr.push(r);
    const k = key(Math.floor(x / CELL), Math.floor(z / CELL));
    let a = this.circCells.get(k);
    if (!a) this.circCells.set(k, (a = []));
    a.push(id);
  }

  /** push circle (x,z,r) out of obstacles; returns the corrected position and the contact normal */
  resolve(x: number, z: number, r: number, out: Hit): Hit {
    out.hit = false;
    out.nx = 0;
    out.nz = 0;
    out.depth = 0;
    const i0 = Math.floor((x - r) / CELL),
      i1 = Math.floor((x + r) / CELL);
    const j0 = Math.floor((z - r) / CELL),
      j1 = Math.floor((z + r) / CELL);
    for (let ix = i0; ix <= i1; ix++)
      for (let iz = j0; iz <= j1; iz++) {
        const k = key(ix, iz);
        const boxes = this.boxCells.get(k);
        if (boxes) {
          for (const id of boxes) {
            const px = Math.max(this.bx0[id], Math.min(x, this.bx1[id]));
            const pz = Math.max(this.bz0[id], Math.min(z, this.bz1[id]));
            let dx = x - px,
              dz = z - pz;
            const d2 = dx * dx + dz * dz;
            if (d2 < r * r) {
              let d = Math.sqrt(d2);
              if (d < 1e-5) {
                // center inside box: push along the shortest axis
                const l = x - this.bx0[id],
                  rr = this.bx1[id] - x,
                  t = z - this.bz0[id],
                  b = this.bz1[id] - z;
                const m = Math.min(l, rr, t, b);
                dx = m === l ? -1 : m === rr ? 1 : 0;
                dz = m === t ? -1 : m === b ? 1 : 0;
                d = -m;
              } else {
                dx /= d;
                dz /= d;
              }
              const pen = r - d;
              x += dx * pen;
              z += dz * pen;
              out.hit = true;
              out.nx += dx;
              out.nz += dz;
              out.depth = Math.max(out.depth, pen);
            }
          }
        }
        const circs = this.circCells.get(k);
        if (circs) {
          for (const id of circs) {
            const dx = x - this.cx[id],
              dz = z - this.cz[id];
            const rr = r + this.cr[id];
            const d2 = dx * dx + dz * dz;
            if (d2 < rr * rr && d2 > 1e-8) {
              const d = Math.sqrt(d2);
              const pen = rr - d;
              x += (dx / d) * pen;
              z += (dz / d) * pen;
              out.hit = true;
              out.nx += dx / d;
              out.nz += dz / d;
              out.depth = Math.max(out.depth, pen);
            }
          }
        }
      }
    out.x = x;
    out.z = z;
    const l = Math.hypot(out.nx, out.nz);
    if (l > 0) {
      out.nx /= l;
      out.nz /= l;
    }
    return out;
  }
}
