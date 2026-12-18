// Offline converter for the supplied map's procedural geometry. Never imports
// the source application's car, engine, controls, game modes or HUD.
import { World } from './worldgen';
import { buildCities } from './city';
import { buildRoads } from './roads';
import { buildNature, treeGeometries } from './nature';
import { Collision } from './collision';
import * as THREE from 'three';
import {makeGrass,makeRock,makeSand,makeDirt,makeStreetTex,makeCountryTex,makeHighwayTex,makeJunctionTex,makeConcrete,makeFacade} from './textures';
import { writeFileSync, mkdirSync } from 'node:fs';
import { resolve } from 'node:path';

// The original nature generator also makes cloud sprites on a canvas. Those
// sprites are not exported; this minimal context lets it generate the objects
// we do need without introducing a browser into the build.
(globalThis as any).document = { createElement: () => ({ getContext: () => ({
  clearRect() {}, fillRect() {}, createRadialGradient: () => ({ addColorStop() {} }),
}) }) };
const out = resolve(import.meta.dirname, '../../assets/city');
mkdirSync(out, { recursive: true });
const world = new World();
await world.generate(() => {});
const heightBytes = Buffer.alloc(world.heights.length * 4);
world.heights.forEach((h, i) => heightBytes.writeFloatLE(h, i * 4));
writeFileSync(resolve(out, 'heights.bin'), heightBytes);
const collision = new Collision();
const city = buildCities(world, collision);
const roads = buildRoads(world);
const prototypes = treeGeometries();
const pineCount = prototypes.pineHi.getAttribute('position').count;
const broadCount = prototypes.broadHi.getAttribute('position').count;
if (pineCount === broadCount) throw Error('Tree prototypes cannot be distinguished');
const nature = buildNature(world, city.trees, collision, { value: 0 });
const matrix = new THREE.Matrix4();
const pos = new THREE.Vector3(), scale = new THREE.Vector3();
const quat = new THREE.Quaternion(), colour = new THREE.Color();
function instances(object: THREE.InstancedMesh, type: string) {
  const result: number[][] = [];
  for (let i = 0; i < object.count; i++) {
    object.getMatrixAt(i, matrix);
    matrix.decompose(pos, quat, scale);
    if (object.instanceColor) object.getColorAt(i, colour); else colour.setRGB(1, 1, 1);
    result.push([...pos.toArray(), ...scale.toArray(), ...quat.toArray(), ...colour.toArray()]);
  }
  return { type, instances: result };
}
function geometry(g: THREE.BufferGeometry) {
  return { positions: Array.from(g.getAttribute('position').array),
    normals: g.getAttribute('normal') ? Array.from(g.getAttribute('normal').array) : [],
    uv: g.getAttribute('uv') ? Array.from(g.getAttribute('uv').array) : [],
    colours: g.getAttribute('color') ? Array.from(g.getAttribute('color').array) : [],
    indices: g.index ? Array.from(g.index.array) : [] };
}
const roadNames = ['highway', 'country', 'street', 'junction', 'crosswalk', 'pavement', 'park'];
const roadMeshes = roads.group.children.filter((o: any) => o.isMesh && !o.isInstancedMesh)
  .map((o: any, i: number) => ({ type: roadNames[i], ...geometry(o.geometry) }));
const buildings = city.group.children.filter((o: any) => o.isInstancedMesh)
  .map((o: any, i: number) => instances(o, ['building', 'roof', 'mast'][i]));
// Tree meshes occur as high/low pairs with shared transform buffers. Export the
// high-detail entry once; the final two instanced meshes are rocks and bushes.
const natural = nature.group.children.filter((o: any) => o.isInstancedMesh) as THREE.InstancedMesh[];
const natureInstances: ReturnType<typeof instances>[] = [];
for (let i = 0; i < natural.length - 2; i += 2) {
  const o = natural[i];
  const count = o.geometry.getAttribute('position').count;
  if (count !== pineCount && count !== broadCount) throw Error('Unexpected tree geometry');
  natureInstances.push(instances(o, count === pineCount ? 'pine' : 'broadleaf'));
}
natureInstances.push(instances(natural[natural.length - 2], 'rock'));
natureInstances.push(instances(natural[natural.length - 1], 'bush'));
const metadata = {
  format: 1, size_m: 8000, segments: 1280, height_format: 'float32-le',
  cities: world.cities.map(c => ({ ...c, parks: [...c.parks] })),
  chains: world.chains.map(c => ({kind:c.kind, width:c.width, x:Array.from(c.x), y:Array.from(c.y), z:Array.from(c.z)})),
  roads: roadMeshes, buildings, nature: natureInstances,
  prototypes: { pine: geometry(prototypes.pineHi), broadleaf: geometry(prototypes.broadHi) },
};
writeFileSync(resolve(out, 'map.json'), JSON.stringify(metadata));
console.log(JSON.stringify({ cities: world.cities.length, roads: roadMeshes.length,
  buildings: buildings.reduce((n, b) => n + b.instances.length, 0), trees: nature.treeCount,
  rocks: natural[natural.length - 2].count, bushes: natural[natural.length - 1].count }));

const textures: Record<string, THREE.DataTexture> = {grass:makeGrass(),rock:makeRock(),sand:makeSand(),dirt:makeDirt(),street:makeStreetTex(),country:makeCountryTex(),highway:makeHighwayTex(),junction:makeJunctionTex(),pavement:makeConcrete(),facade:makeFacade()};
const manifest: Record<string, number[]> = {};
for (const [name, tex] of Object.entries(textures)) {
 const image = tex.image as {data:Uint8Array,width:number,height:number};
 writeFileSync(resolve(out, name+'.rgba'), Buffer.from(image.data));
 manifest[name] = [image.width,image.height];
}
writeFileSync(resolve(out, 'textures.json'), JSON.stringify(manifest));
