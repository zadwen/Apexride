// Port of TrackScene.swift + RoadMesh. Same 1,007 m circuit as the iOS build.
import * as THREE from 'three';
import { mergeGeometries } from 'three/addons/utils/BufferGeometryUtils.js';

const UP = new THREE.Vector3(0, 1, 0);
export const SAMPLE_COUNT = 720;
export const RAIL = 10.48;      // inner face of the crash barrier (m from centre)
export const GANTRY = [12, 219, 474];

function pbr(hex, roughness = 0.75, metalness = 0) {
  return new THREE.MeshStandardMaterial({ color: hex, roughness, metalness });
}

export class Track {
  constructor() {
    const n = SAMPLE_COUNT;
    this.count = n;
    this.path = [];
    for (let i = 0; i < n; i++) {
      const a = 2 * Math.PI * i / n;
      const r = 162 + 23 * Math.cos(3 * a) + 11 * Math.cos(5 * a);
      this.path.push(new THREE.Vector3(r * Math.cos(a) - 196, 4 * (1 - Math.cos(2 * a)) + 2 * (1 - Math.cos(3 * a)), 0.83 * r * Math.sin(a)));
    }
    this.tangents = []; this.sides = []; this.distances = [0];
    for (let i = 0; i < n; i++) {
      const t = this.path[(i + 1) % n].clone().sub(this.path[(i + n - 1) % n]).normalize();
      this.tangents.push(t);
      // cross(up, tangent): horizontal, points to the driver's left.
      this.sides.push(new THREE.Vector3().crossVectors(UP, t).normalize());
      this.distances.push(this.distances[i] + this.path[i].distanceTo(this.path[(i + 1) % n]));
    }
    this.length = this.distances[n];
    this._v = new THREE.Vector3();
  }

  yaw(i) { const t = this.tangents[i]; return Math.atan2(t.x, t.z); }

  // Nearest centreline sample within ±15 of a hint, then project onto the
  // segment for a continuous height and lateral offset. The road cross-section
  // is flat (sides are horizontal), so the surface height only varies along it.
  query(x, z, hint, out = {}) {
    const n = this.count;
    let best = Infinity, index = hint;
    for (let d = -15; d <= 15; d++) {
      const i = (hint + d + n) % n, p = this.path[i];
      const dx = x - p.x, dz = z - p.z, dd = dx * dx + dz * dz;
      if (dd < best) { best = dd; index = i; }
    }
    const a = this.path[index];
    // Pick the neighbouring segment the point actually lies on.
    const t = this.tangents[index];
    const ahead = (x - a.x) * t.x + (z - a.z) * t.z >= 0;
    const i0 = ahead ? index : (index + n - 1) % n, i1 = (i0 + 1) % n;
    const p0 = this.path[i0], p1 = this.path[i1];
    const sx = p1.x - p0.x, sz = p1.z - p0.z, len2 = sx * sx + sz * sz;
    const u = THREE.MathUtils.clamp(((x - p0.x) * sx + (z - p0.z) * sz) / len2, 0, 1);
    const cx = p0.x + sx * u, cz = p0.z + sz * u;
    const s0 = this.sides[i0], s1 = this.sides[i1];
    const lx = s0.x + (s1.x - s0.x) * u, lz = s0.z + (s1.z - s0.z) * u;
    const ll = Math.hypot(lx, lz);
    out.index = index;
    out.distance2 = best;
    out.height = p0.y + (p1.y - p0.y) * u;
    out.offset = ((x - cx) * lx + (z - cz) * lz) / ll;
    out.sideX = lx / ll; out.sideZ = lz / ll;
    const seg = Math.sqrt(len2);
    out.tanX = sx / seg; out.tanZ = sz / seg;
    out.slope = (p1.y - p0.y) / seg;     // rise per metre along the track
    out.progress = this.distances[i0] + seg * u;
    return out;
  }

  build(scene, { asphalt }) {
    const root = new THREE.Group();
    const white = pbr(0xf6f5e6), red = pbr(0xff4425), grass = pbr(0x839555, 0.95);
    const road = pbr(0xffffff, 0.92);
    road.map = asphalt;
    // Decals sit a few mm above the road. polygonOffset pulls them towards the
    // camera in depth so they never z-fight with the asphalt at distance.
    const decal = (m) => { const c = m.clone(); c.polygonOffset = true; c.polygonOffsetFactor = -2; c.polygonOffsetUnits = -2; return c; };
    root.add(this.strip(-6, 6, 0, 0, road, { uv: true, receive: true }));
    for (const s of [-1, 1]) {
      root.add(this.strip(6 * s, 11 * s, 0, 0, grass, { receive: true }));
      root.add(this.strip(11 * s, 23 * s, 0, -1, grass, { receive: true }));
      root.add(this.strip(5.68 * s, 5.85 * s, 0.025, 0.025, decal(white)));
      root.add(this.strip(5.9 * s, 6.55 * s, 0.018, 0.018, decal(white), { receive: true }));
      root.add(this.strip(5.9 * s, 6.55 * s, 0.032, 0.032, decal(red), { alternating: true, receive: true }));
      root.add(this.strip(10.5 * s, 10.5 * s, -0.1, 1.05, pbr(0x89959a, 0.4, 0.45), { receive: true }));
      root.add(this.strip(10.35 * s, 10.65 * s, 1.05, 1.05, white));
      const steel = pbr(0xbbc8d1, 0.38, 0.51);
      for (const y of [0.24, 0.62, 0.96]) root.add(this.strip(10.466 * s, 10.466 * s, y, y + 0.058, steel));
    }
    root.add(this.strip(-0.07, 0.07, 0.025, 0.025, decal(white), { alternating: true }));
    const ground = new THREE.Mesh(new THREE.BoxGeometry(700, 1, 700), grass);
    ground.position.set(-196, -1.6, 0);
    ground.receiveShadow = true;
    root.add(ground);

    // Static decor is authored as a node tree, then flattened per material
    // into a handful of draw calls (SceneKit's flattenedClone equivalent).
    const decor = new THREE.Group();
    const box = (parent, sx, sy, sz, x, y, z, m) => {
      const mesh = new THREE.Mesh(new THREE.BoxGeometry(sx, sy, sz), m);
      mesh.position.set(x, y, z); parent.add(mesh); return mesh;
    };
    const graphite = pbr(0x28343c);
    const checkW = decal(white), checkB = decal(pbr(0x111111));
    for (let i = 0; i < 24; i++) for (let j = 0; j < 2; j++)
      box(decor, 0.5, 0.025, 0.5, i * 0.5 - 5.75, 0.03, j * 0.5, (i + j) % 2 === 0 ? checkW : checkB);
    const n = this.count;
    for (const side of [-1, 1]) {
      for (let i = 0; i < n; i += 6) {
        const b = this.path[i].clone().addScaledVector(this.sides[i], 10.54 * side);
        box(decor, 0.16, 1.29, 0.16, b.x, b.y + 0.58, b.z, graphite);
        box(decor, 0.18, 0.118, 0.18, b.x, b.y + 1.215, b.z, i % 18 === 0 ? red : white);
      }
    }
    for (const i of GANTRY) {
      const stand = new THREE.Group();
      stand.position.copy(this.path[i]).addScaledVector(this.sides[i], 16);
      stand.rotation.y = this.yaw(i);
      decor.add(stand);
      for (let j = 0; j < 7; j++) {
        const h = j * 0.55;
        box(stand, 0.95, h + 2, 19, j - 3, h / 2 - 0.5, 0, j % 2 === 0 ? red : white);
      }
      for (const z of [-9, 9]) box(stand, 0.3, 9, 0.3, 3, 3, z, white);
      box(stand, 9, 0.28, 21, 0, 7.5, 0, white);
    }
    for (const x of [-7, 7]) box(decor, 0.4, 6, 0.4, x, 3, 0, white);
    box(decor, 14.5, 0.9, 0.5, 0, 6, 0, red);
    const acid = pbr(0xd6ff3a), night = pbr(0x132035);
    for (let i = 0; i < n; i += 12) {
      const ahead = this.tangents[(i + 10) % n];
      const bend = this.sides[i].dot(ahead);
      const sign = bend > 0 ? -1 : 1;
      const marker = new THREE.Group();
      marker.position.copy(this.path[i]).addScaledVector(this.sides[i], sign * 11.2);
      marker.rotation.y = this.yaw(i) - sign * 0.62;
      decor.add(marker);
      box(marker, 0.09, 3.2, 0.09, 0, 1.6, 0, night);
      if (Math.abs(bend) > 0.18) {
        box(marker, 1.8, 1.5, 0.12, 0, 2.25, 0, night);
        for (const half of [-1, 1]) box(marker, 0.9, 0.24, 0.04, 0, 2.25 + half * 0.247, -0.08, acid).rotation.z = sign * half * 0.63;
      } else {
        box(marker, 0.75, 3.5, 0.07, 0, 3.6, 0, i % 24 === 0 ? red : acid);
      }
    }
    root.add(flatten(decor, true));
    root.add(this.forest());
    scene.add(root);
    return root;
  }

  // Ribbon between lateral offsets a and b at heights h and k. Shared vertices
  // across segments keep the surface continuous; the seam row is duplicated
  // so the texture does not wrap backwards across the timing line.
  strip(a, b, h, k, material, { uv = false, alternating = false, receive = false } = {}) {
    const n = this.count;
    const pos = [], uvs = [], idx = [];
    for (let i = 0; i <= n; i++) {
      const j = i % n, p = this.path[j], s = this.sides[j];
      pos.push(p.x + s.x * a, p.y + h, p.z + s.z * a, p.x + s.x * b, p.y + k, p.z + s.z * b);
      const t = this.distances[i] / this.length * 84;
      uvs.push(0, t, 1, t);
      if (i === n || (alternating && i % 2 === 1)) continue;
      const u = i * 2, v = (i + 1) * 2;
      idx.push(u, v, u + 1, v, v + 1, u + 1);
    }
    const g = new THREE.BufferGeometry();
    g.setAttribute('position', new THREE.Float32BufferAttribute(pos, 3));
    if (uv) g.setAttribute('uv', new THREE.Float32BufferAttribute(uvs, 2));
    g.setIndex(idx);
    g.computeVertexNormals();
    // Flip normals so they face up / towards the road for consistent lighting.
    const nrm = g.attributes.normal;
    let flip = false;
    if (a === b) flip = a < 0; else flip = nrm.getY(0) < 0;
    if (flip) for (let i = 0; i < nrm.count; i++) nrm.setXYZ(i, -nrm.getX(i), -nrm.getY(i), -nrm.getZ(i));
    material.side = THREE.DoubleSide;
    const mesh = new THREE.Mesh(g, material);
    mesh.receiveShadow = receive;
    return mesh;
  }

  // Low-poly groves with irregular branch tips, one merged mesh.
  forest() {
    const n = this.count;
    const shades = [new THREE.Color(0x205649), new THREE.Color(0x306346), new THREE.Color(0x53713e), new THREE.Color(0x584335)];
    const pos = [], col = [];
    const tri = (a, b, c, shade) => {
      pos.push(a.x, a.y, a.z, b.x, b.y, b.z, c.x, c.y, c.z);
      const s = shades[shade].clone().convertSRGBToLinear();
      for (let q = 0; q < 3; q++) col.push(s.r, s.g, s.b);
    };
    for (let start = 0; start < n; start += 60) {
      for (let j = 0; j < 27; j++) {
        const seed = start * 7 + j * 31;
        const i = (start + 2 * j + seed % 3) % n;
        const sign = j % 2 === 0 ? 1 : -1;
        if (sign > 0 && GANTRY.some((g) => Math.abs(g - i) < 11)) continue;
        const dist = 14 + seed % 9;
        const anchor = this.path[i].clone().addScaledVector(this.sides[i], sign * dist);
        anchor.y -= 1.2;
        const h = (66 + seed % 49) * 0.1;
        for (let layer = -1; layer < 5; layer++) {
          const wood = layer < 0;
          const height = wood ? 0 : (0.22 + layer * 0.123) * h;
          const peak = anchor.clone(); peak.y += wood ? h * 0.5 : height + h * 0.298;
          const radius = wood ? 0.34 : (0.245 - layer * 0.035) * h;
          const cnt = wood ? 5 : 15;
          const vtx = (k) => {
            const step = k % cnt;
            const theta = step * 2 * Math.PI / cnt + (seed + layer);
            const r = radius * (wood ? 1 : (step % 2 === 0 ? 1 : 0.68));
            const off = wood ? 0 : 0.06 * ((step * 11 + seed) % 7);
            return new THREE.Vector3(anchor.x + Math.sin(theta) * r, anchor.y + height + off, anchor.z + Math.cos(theta) * r);
          };
          for (let k = 0; k < cnt; k++) tri(vtx(k), vtx(k + 1), peak, wood ? 3 : (layer + Math.floor(seed / 7)) % 3);
        }
      }
    }
    const g = new THREE.BufferGeometry();
    g.setAttribute('position', new THREE.Float32BufferAttribute(pos, 3));
    g.setAttribute('color', new THREE.Float32BufferAttribute(col, 3));
    g.computeVertexNormals();
    const m = new THREE.MeshStandardMaterial({ vertexColors: true, roughness: 0.85, flatShading: true, side: THREE.DoubleSide });
    return new THREE.Mesh(g, m);
  }
}

// Bake a node tree into one mesh per material.
export function flatten(group, castShadow = false) {
  group.updateMatrixWorld(true);
  const buckets = new Map();
  group.traverse((o) => {
    if (!o.isMesh) return;
    const g = o.geometry.clone().applyMatrix4(o.matrixWorld);
    const list = buckets.get(o.material) || [];
    list.push(g.index ? g.toNonIndexed() : g);
    buckets.set(o.material, list);
  });
  const out = new THREE.Group();
  for (const [m, list] of buckets) {
    for (const g of list) { for (const k of Object.keys(g.attributes)) if (!['position', 'normal', 'uv'].includes(k)) g.deleteAttribute(k); }
    const mesh = new THREE.Mesh(mergeGeometries(list, false), m);
    mesh.castShadow = castShadow; mesh.receiveShadow = true;
    out.add(mesh);
  }
  return out;
}

// Precomputed asphalt tile: two softer rubber bands, coarse shoulder, grain.
export function asphaltTexture(renderer) {
  const w = 512, h = 512;
  const canvas = document.createElement('canvas');
  canvas.width = w; canvas.height = h;
  const ctx = canvas.getContext('2d');
  const img = ctx.createImageData(w, h);
  let seed = 7481;
  const bands = [];
  for (let x = 0; x < w; x++) {
    const u = x / w;
    const wheel = (Math.abs(u - 0.5) - 0.077) * 33;
    const edge = Math.abs(u - 0.5) * 2;
    bands.push(61 + 8 * Math.pow(edge, 6) - 9 * Math.exp(-wheel * wheel));
  }
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
      const grain = (seed >>> 24) * 0.121 - 15;
      const tile = y * (2 * Math.PI / h);
      const mark = Math.sin(tile * 4 + x * 0.064) + Math.sin(tile + x * 0.177);
      const tone = Math.max(0, Math.min(255, Math.round(bands[x] + grain + mark * 1.6)));
      const i = 4 * (x + y * w);
      img.data[i] = tone; img.data[i + 1] = Math.min(255, tone + 2); img.data[i + 2] = Math.min(255, tone + 6); img.data[i + 3] = 255;
    }
  }
  ctx.putImageData(img, 0, 0);
  const tex = new THREE.CanvasTexture(canvas);
  tex.colorSpace = THREE.SRGBColorSpace;
  tex.wrapS = tex.wrapT = THREE.RepeatWrapping;
  tex.anisotropy = Math.min(8, renderer.capabilities.getMaxAnisotropy());
  return tex;
}
