import * as THREE from 'three';
import { fbm, makeNoise2D, smoothstep } from './noise';
import { CELL, HALF, N, W1, WATER_LEVEL, WORLD, World } from './worldgen';
import { makeDirt, makeGrass, makeRock, makeSand } from './textures';

const forestNoise = makeNoise2D(2024);
const forestNoise2 = makeNoise2D(909);

/** 0..1 forest density using cheap inputs */
export function forestDensity(world: World, x: number, z: number, h: number, ny: number): number {
  if (h < 3.6 || h > 330) return 0;
  const n = fbm(forestNoise, x * 0.0016, z * 0.0016, 4);
  let d = smoothstep(-0.12, 0.28, n);
  d *= smoothstep(0.62, 0.84, ny);
  d *= 1 - smoothstep(230, 330, h);
  // clearings
  d *= smoothstep(-0.55, -0.2, fbm(forestNoise2, x * 0.006, z * 0.006, 2));
  if (world.roadWeightAt(x, z) > 0.004) return 0;
  const city = world.cityAt(x, z, 30);
  if (city) return 0;
  const nc = world.nearestCity(x, z);
  if (nc && nc.d < nc.c.flatR + 40) d *= 0.35;
  return Math.max(0, d);
}

export interface TerrainTextures {
  grass: THREE.DataTexture;
  rock: THREE.DataTexture;
  sand: THREE.DataTexture;
  dirt: THREE.DataTexture;
}

export function makeTerrainTextures(): TerrainTextures {
  return { grass: makeGrass(), rock: makeRock(), sand: makeSand(), dirt: makeDirt() };
}

const CH = 10; // chunks per side
const CS = N / CH; // segments per chunk (128)

export interface TerrainChunk {
  mesh: THREE.Mesh;
  cx: number;
  cz: number;
}

export function buildTerrain(world: World, tex: TerrainTextures, timeUniform: { value: number }) {
  const group = new THREE.Group();
  const hts = world.heights;
  const material = new THREE.MeshStandardMaterial({ color: 0xffffff, roughness: 0.96, metalness: 0 });
  material.onBeforeCompile = (shader) => {
    shader.uniforms.uGrass = { value: tex.grass };
    shader.uniforms.uRock = { value: tex.rock };
    shader.uniforms.uSand = { value: tex.sand };
    shader.uniforms.uDirt = { value: tex.dirt };
    shader.vertexShader = shader.vertexShader
      .replace('#include <common>', `#include <common>\nattribute vec2 aMask;\nvarying vec3 vWPos;\nvarying vec3 vWN;\nvarying vec2 vMask;`)
      .replace('#include <begin_vertex>', `#include <begin_vertex>\nvWPos = position;\nvWN = normal;\nvMask = aMask;`);
    shader.fragmentShader = shader.fragmentShader
      .replace(
        '#include <common>',
        `#include <common>
uniform sampler2D uGrass; uniform sampler2D uRock; uniform sampler2D uSand; uniform sampler2D uDirt;
varying vec3 vWPos; varying vec3 vWN; varying vec2 vMask;
vec3 splat2(sampler2D t, vec2 p, float s1, float s2){
  return texture2D(t, p / s1).rgb * 0.62 + texture2D(t, p / s2 + vec2(0.37, 0.71)).rgb * 0.38;
}`
      )
      .replace(
        '#include <map_fragment>',
        `
vec3 nW = normalize(vWN);
vec2 p = vWPos.xz;
float macro = texture2D(uRock, p / 900.0).r;
float macro2 = texture2D(uGrass, p / 530.0).g;
float hh = vWPos.y + (macro - 0.3) * 60.0;
float ny = nW.y;
vec3 cGrass = splat2(uGrass, p, 7.0, 43.0);
cGrass *= clamp(0.55 + macro2 * 2.2, 0.7, 1.35);
cGrass = mix(cGrass, cGrass * vec3(0.62, 0.8, 0.55), vMask.y * 0.8);
vec3 cRock = splat2(uRock, p, 9.0, 57.0);
vec3 cRockV = splat2(uRock, vec2(vWPos.y * 1.0, p.x + p.y) , 9.0, 57.0);
float side = smoothstep(0.55, 0.85, 1.0 - abs(nW.z));
cRock = mix(cRock, cRockV, 0.0 * side);
vec3 cSand = splat2(uSand, p, 5.0, 31.0);
vec3 cDirt = splat2(uDirt, p, 3.0, 19.0);
float rockW = 1.0 - smoothstep(0.66, 0.86, ny);
rockW = max(rockW, smoothstep(250.0, 400.0, hh) * (1.0 - smoothstep(0.84, 0.98, ny) * 0.5));
float snowW = smoothstep(420.0, 480.0, hh) * smoothstep(0.55, 0.82, ny);
float sandW = 1.0 - smoothstep(1.6, 4.2, vWPos.y + (macro - 0.3) * 3.0);
float dirtW = smoothstep(0.35, 0.8, vMask.x) * (1.0 - smoothstep(0.9, 1.0, vMask.x)) * 0.6;
vec3 col = cGrass;
col = mix(col, cDirt, dirtW);
col = mix(col, cRock, rockW);
col = mix(col, vec3(0.9, 0.93, 0.97) * (0.9 + cRock.r * 0.6), snowW);
col = mix(col, cSand, sandW);
col *= 1.0 - smoothstep(0.0, -40.0, vWPos.y) * 0.5;
diffuseColor.rgb *= col;
`
      );
  };

  const idxCount = CS * CS * 6;
  const indices = new Uint32Array(idxCount);
  let ii = 0;
  for (let j = 0; j < CS; j++)
    for (let i = 0; i < CS; i++) {
      const a = j * (CS + 1) + i,
        b = a + 1,
        c = a + CS + 1,
        d = c + 1;
      indices[ii++] = a;
      indices[ii++] = c;
      indices[ii++] = b;
      indices[ii++] = b;
      indices[ii++] = c;
      indices[ii++] = d;
    }

  const chunks: TerrainChunk[] = [];
  const H = (i: number, j: number) => hts[Math.min(N, Math.max(0, j)) * W1 + Math.min(N, Math.max(0, i))];
  for (let cz = 0; cz < CH; cz++) {
    for (let cx = 0; cx < CH; cx++) {
      const vc = (CS + 1) * (CS + 1);
      const pos = new Float32Array(vc * 3);
      const nor = new Float32Array(vc * 3);
      const mask = new Float32Array(vc * 2);
      let minY = 1e9,
        maxY = -1e9;
      for (let j = 0; j <= CS; j++)
        for (let i = 0; i <= CS; i++) {
          const gi = cx * CS + i,
            gj = cz * CS + j;
          const k = j * (CS + 1) + i;
          const h = H(gi, gj);
          const x = -HALF + gi * CELL,
            z = -HALF + gj * CELL;
          pos[k * 3] = x;
          pos[k * 3 + 1] = h;
          pos[k * 3 + 2] = z;
          const dx = H(gi - 1, gj) - H(gi + 1, gj);
          const dz = H(gi, gj - 1) - H(gi, gj + 1);
          const nx = dx / (2 * CELL),
            nz = dz / (2 * CELL);
          const il = 1 / Math.sqrt(nx * nx + 1 + nz * nz);
          nor[k * 3] = nx * il;
          nor[k * 3 + 1] = il;
          nor[k * 3 + 2] = nz * il;
          mask[k * 2] = world.roadW[Math.min(N, gj) * W1 + Math.min(N, gi)];
          mask[k * 2 + 1] = forestDensity(world, x, z, h, il);
          if (h < minY) minY = h;
          if (h > maxY) maxY = h;
        }
      const g = new THREE.BufferGeometry();
      g.setAttribute('position', new THREE.BufferAttribute(pos, 3));
      g.setAttribute('normal', new THREE.BufferAttribute(nor, 3));
      g.setAttribute('aMask', new THREE.BufferAttribute(mask, 2));
      g.setIndex(new THREE.BufferAttribute(indices, 1));
      g.boundingBox = new THREE.Box3(new THREE.Vector3(-HALF + cx * CS * CELL, minY, -HALF + cz * CS * CELL), new THREE.Vector3(-HALF + (cx + 1) * CS * CELL, maxY, -HALF + (cz + 1) * CS * CELL));
      g.boundingSphere = new THREE.Sphere();
      g.boundingBox.getBoundingSphere(g.boundingSphere);
      const mesh = new THREE.Mesh(g, material);
      mesh.receiveShadow = true;
      mesh.matrixAutoUpdate = false;
      group.add(mesh);
      chunks.push({ mesh, cx, cz });
    }
  }
  void timeUniform;
  return { group, material, chunks };
}

// ---------- water ----------
export function buildWater(world: World) {
  const data = new Uint8Array(W1 * W1);
  for (let k = 0; k < data.length; k++) {
    const depth = WATER_LEVEL - world.heights[k];
    data[k] = Math.max(0, Math.min(255, Math.round((depth / 40) * 255)));
  }
  const depthTex = new THREE.DataTexture(data, W1, W1, THREE.RedFormat, THREE.UnsignedByteType);
  depthTex.minFilter = THREE.LinearFilter;
  depthTex.magFilter = THREE.LinearFilter;
  depthTex.wrapS = depthTex.wrapT = THREE.ClampToEdgeWrapping;
  depthTex.needsUpdate = true;

  const uniforms = THREE.UniformsUtils.merge([
    THREE.UniformsLib.fog,
    {
      uTime: { value: 0 },
      uDepth: { value: depthTex },
      uSunDir: { value: new THREE.Vector3(0, 1, 0) },
      uSunColor: { value: new THREE.Color(1, 1, 1) },
      uSkyTop: { value: new THREE.Color(0.1, 0.3, 0.8) },
      uSkyHor: { value: new THREE.Color(0.6, 0.7, 0.9) },
      uWorld: { value: WORLD },
    },
  ]);
  const material = new THREE.ShaderMaterial({
    uniforms,
    fog: true,
    transparent: true,
    depthWrite: false,
    vertexShader: /* glsl */ `
      varying vec3 vW;
      #include <fog_pars_vertex>
      void main(){
        vec4 wp = modelMatrix * vec4(position, 1.0);
        vW = wp.xyz;
        vec4 mvPosition = viewMatrix * wp;
        gl_Position = projectionMatrix * mvPosition;
        #include <fog_vertex>
      }`,
    fragmentShader: /* glsl */ `
      uniform float uTime; uniform sampler2D uDepth; uniform vec3 uSunDir; uniform vec3 uSunColor; uniform vec3 uSkyTop; uniform vec3 uSkyHor; uniform float uWorld;
      varying vec3 vW;
      #include <common>
      #include <fog_pars_fragment>
      float hash21(vec2 p){ p = fract(p*vec2(123.34, 456.21)); p += dot(p, p+45.32); return fract(p.x*p.y); }
      float vnoise(vec2 p){ vec2 i=floor(p), f=fract(p); f=f*f*(3.0-2.0*f);
        return mix(mix(hash21(i),hash21(i+vec2(1,0)),f.x), mix(hash21(i+vec2(0,1)),hash21(i+vec2(1,1)),f.x), f.y); }
      vec2 wave(vec2 p, vec2 d, float k, float sp, float a){ return normalize(d) * a * k * cos(dot(normalize(d), p) * k + uTime * sp); }
      void main(){
        vec3 V = normalize(cameraPosition - vW);
        float dist = length(cameraPosition - vW);
        vec2 uv = vW.xz / uWorld + 0.5;
        float depth = texture2D(uDepth, uv).r * 40.0;
        if (abs(vW.x) > uWorld*0.5 || abs(vW.z) > uWorld*0.5) depth = 40.0;
        vec2 p = vW.xz;
        vec2 g = vec2(0.0);
        g += wave(p, vec2(1.0, 0.3), 0.12, 1.1, 0.35);
        g += wave(p, vec2(-0.6, 1.0), 0.21, 1.4, 0.2);
        g += wave(p, vec2(0.4, -1.0), 0.37, 1.9, 0.12);
        g += wave(p, vec2(-1.0, -0.5), 0.71, 2.4, 0.06);
        g += wave(p, vec2(0.8, 0.9), 1.37, 3.1, 0.03);
        g += wave(p, vec2(-0.2, 1.0), 2.9, 3.9, 0.012);
        g += (vec2(vnoise(p*0.9 + uTime*0.3), vnoise(p*0.9 - uTime*0.27 + 17.0)) - 0.5) * 0.18;
        g *= mix(1.0, 0.18, smoothstep(200.0, 4000.0, dist));
        g *= mix(0.35, 1.0, smoothstep(0.0, 6.0, depth));
        vec3 N = normalize(vec3(-g.x, 1.0, -g.y));
        float ndv = max(dot(N, V), 0.0);
        float fres = 0.025 + 0.975 * pow(1.0 - ndv, 5.0);
        vec3 R = reflect(-V, N); R.y = abs(R.y);
        vec3 sky = mix(uSkyHor, uSkyTop, pow(clamp(R.y, 0.0, 1.0), 0.45));
        float sd = max(dot(R, uSunDir), 0.0);
        float spec = pow(sd, 900.0) * 14.0 + pow(sd, 60.0) * 0.5 + pow(sd, 8.0) * 0.06;
        vec3 shallow = vec3(0.04, 0.34, 0.36);
        vec3 deep = vec3(0.004, 0.035, 0.085);
        float dk = 1.0 - exp(-depth * 0.14);
        vec3 body = mix(shallow, deep, dk);
        body *= 0.35 + 0.9 * clamp(uSunDir.y + 0.15, 0.0, 1.0);
        vec3 col = mix(body, sky, fres) + uSunColor * spec;
        // foam on shore
        float n1 = vnoise(p * 0.35 + uTime * 0.1);
        float shore = 1.0 - smoothstep(0.0, 1.8, depth);
        float pat = sin(depth * 6.0 - uTime * 1.6 + n1 * 5.0) * 0.5 + 0.5;
        float foam = shore * smoothstep(0.55, 0.92, pat * (0.6 + n1 * 0.6)) + (1.0 - smoothstep(0.0, 0.18, depth)) * 0.9;
        foam *= 1.0 - smoothstep(1500.0, 5000.0, dist);
        col = mix(col, vec3(0.9, 0.95, 0.97) * (0.4 + 0.7 * clamp(uSunDir.y + 0.3, 0.0, 1.0)), clamp(foam, 0.0, 1.0) * 0.75);
        float alpha = smoothstep(0.0, 0.55, depth) * (0.62 + 0.38 * dk) + fres * 0.35 + foam * 0.45;
        alpha = clamp(alpha, 0.0, 1.0);
        gl_FragColor = vec4(col, alpha);
        #include <tonemapping_fragment>
        #include <colorspace_fragment>
        #include <fog_fragment>
      }`,
  });
  const mesh = new THREE.Mesh(new THREE.PlaneGeometry(60000, 60000, 1, 1), material);
  mesh.rotation.x = -Math.PI / 2;
  mesh.position.y = WATER_LEVEL;
  mesh.renderOrder = 2;
  mesh.frustumCulled = false;
  return { mesh, material };
}
