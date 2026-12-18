// Export source road-carve weights; do not touch any existing map textures.
import { World } from './worldgen';
import { readFileSync, writeFileSync } from 'node:fs';
import { resolve } from 'node:path';
const out = resolve(import.meta.dirname, '../../assets/city');
const world = new World();
await world.generate(() => {});
const heights = readFileSync(resolve(out, 'heights.bin'));
if (heights.length !== world.heights.length * 4) throw Error('Height field size mismatch');
for (let i = 0; i < world.heights.length; i++) {
  if (heights.readFloatLE(i * 4) !== world.heights[i]) throw Error(`Height field mismatch at ${i}`);
}
// Exact threshold in source surfaceAt, one byte per height sample.
const mask = Uint8Array.from(world.roadW, w => w > 0.1 ? 1 : 0);
writeFileSync(resolve(out, 'road_dirt.bin'), mask);
console.log(`road dirt mask: ${mask.length} samples, ${mask.reduce((a, b) => a + b, 0)} marked`);
