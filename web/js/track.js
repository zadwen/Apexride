// Ridge Circuit: a ~2.7 km mountain road course (centripetal Catmull-Rom
// through hand-placed control points, resampled to even 1.25 m spacing).
// The road cross-section is flat, so the surface height only varies along it.
import * as THREE from 'three';
import { mergeGeometries } from 'three/addons/utils/BufferGeometryUtils.js';

const UP = new THREE.Vector3(0, 1, 0);
export const RAIL = 10.48;       // inner face of the crash barrier (m from centre)
export const ROAD = 6;           // half width of the asphalt
const SPACING = 1.25;

// x, z, height (m). Driving direction: P0 -> P1 -> ... (the start straight runs +z).
const CONTROL = [
  [0, 0, 0], [0, 140, 0], [0, 300, 0.4], [-2, 440, 1.2], [-22, 522, 2.2], [-72, 556, 3.2], [-118, 528, 4.6],
  [-136, 452, 7.5], [-180, 392, 11], [-214, 312, 14.5], [-268, 258, 16.5], [-340, 262, 18], [-414, 318, 16.5],
  [-478, 304, 13.5], [-508, 228, 10.5], [-492, 152, 8.5], [-522, 104, 7.4], [-502, 36, 6], [-470, -64, 4],
  [-482, -160, 2.2], [-436, -228, 1.2], [-372, -204, 1], [-332, -124, 1.6], [-250, -88, 2], [-122, -110, 1.2],
  [-58, -164, 0.6], [12, -150, 0.2], [24, -82, 0],
];

function pbr(hex, roughness = 0.75, metalness = 0) {
  return new THREE.MeshStandardMaterial({ color: hex, roughness, metalness });
}

// Small deterministic value noise for terrain, placement and colour variation.
function hash(x, z) { const s = Math.sin(x * 127.1 + z * 311.7) * 43758.5453; return s - Math.floor(s); }
function noise(x, z) {
  const xi = Math.floor(x), zi = Math.floor(z), xf = x - xi, zf = z - zi;
  const u = xf * xf * (3 - 2 * xf), v = zf * zf * (3 - 2 * zf);
  const a = hash(xi, zi), b = hash(xi + 1, zi), c = hash(xi, zi + 1), d = hash(xi + 1, zi + 1);
  return a + (b - a) * u + (c - a) * v + (a - b - c + d) * u * v;
}
function fbm(x, z) { let s = 0, a = 0.5, f = 1; for (let i = 0; i < 5; i++) { s += a * noise(x * f, z * f); f *= 2.03; a *= 0.5; } return s; }
export function rng(seed) { let s = seed >>> 0; return () => { s = (Math.imul(s, 1664525) + 1013904223) >>> 0; return s / 4294967296; }; }

export class Track {
  constructor() {
    // Centripetal Catmull-Rom through the control points, densely sampled.
    const P = CONTROL.map(([x, z, y]) => new THREE.Vector3(x, y, z));
    const curve = new THREE.CatmullRomCurve3(P, true, 'centripetal');
    const dense = curve.getSpacedPoints(6000);
    dense.pop();
    // Resample at even spacing along the arc.
    const cum = [0];
    for (let i = 1; i <= dense.length; i++) cum.push(cum[i - 1] + dense[i - 1].distanceTo(dense[i % dense.length]));
    const total = cum[dense.length];
    const n = Math.round(total / SPACING);
    this.count = n;
    this.path = [];
    let k = 0;
    for (let i = 0; i < n; i++) {
      const s = i * total / n;
      while (cum[k + 1] < s) k++;
      const f = (s - cum[k]) / (cum[k + 1] - cum[k]);
      this.path.push(dense[k].clone().lerp(dense[(k + 1) % dense.length], f));
    }
    this.tangents = []; this.sides = []; this.distances = [0];
    for (let i = 0; i < n; i++) {
      const t = this.path[(i + 1) % n].clone().sub(this.path[(i + n - 1) % n]).setY(0).normalize();
      this.tangents.push(t);
      // cross(up, tangent): horizontal, points to the driver's left.
      this.sides.push(new THREE.Vector3().crossVectors(UP, t).normalize());
      this.distances.push(this.distances[i] + this.path[i].distanceTo(this.path[(i + 1) % n]));
    }
    this.length = this.distances[n];
    // Signed curvature (1/m, + = left-hand bend), smoothed over ±8 m.
    const raw = this.tangents.map((t, i) => {
      const a = this.tangents[(i + n - 3) % n], b = this.tangents[(i + 3) % n];
      return (a.z * b.x - a.x * b.z) / (6 * SPACING);
    });
    this.curvature = raw.map((_, i) => { let s = 0; for (let d = -6; d <= 6; d++) s += raw[(i + d + n) % n]; return s / 13; });
    this._v = new THREE.Vector3();
  }

  yaw(i) { const t = this.tangents[i]; return Math.atan2(t.x, t.z); }
  wrap(i) { return ((i % this.count) + this.count) % this.count; }

  // Nearest centreline sample within ±15 of a hint, then project onto the
  // segment for a continuous height and lateral offset.
  query(x, z, hint, out = {}) {
    const n = this.count;
    let best = Infinity, index = hint;
    for (let d = -15; d <= 15; d++) {
      const i = (hint + d + n) % n, p = this.path[i];
      const dx = x - p.x, dz = z - p.z, dd = dx * dx + dz * dz;
      if (dd < best) { best = dd; index = i; }
    }
    const a = this.path[index];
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
    out.slope = (p1.y - p0.y) / seg;
    out.progress = this.distances[i0] + seg * u;
    return out;
  }

  // Global nearest sample (coarse then fine); for scenery placement only.
  nearest(x, z) {
    const n = this.count;
    let best = Infinity, bi = 0;
    for (let i = 0; i < n; i += 8) { const p = this.path[i], d = (p.x - x) ** 2 + (p.z - z) ** 2; if (d < best) { best = d; bi = i; } }
    for (let d = -8; d <= 8; d++) { const i = (bi + d + n) % n, p = this.path[i], dd = (p.x - x) ** 2 + (p.z - z) ** 2; if (dd < best) { best = dd; bi = i; } }
    return { index: bi, dist: Math.sqrt(best) };
  }

  // Terrain: follows the circuit near the road and rolls into hills and a ring
  // of mountains further out.
  terrainHeight(x, z, near = this.nearest(x, z)) {
    const base = this.path[near.index].y;
    const d = near.dist;
    const hills = (fbm(x * 0.0042 + 3.1, z * 0.0042 - 7.7) - 0.35) * 70 + fbm(x * 0.017, z * 0.017) * 9;
    const ring = Math.max(0, Math.hypot(x + 250, z - 180) - 620) * 0.32;
    const blend = THREE.MathUtils.smoothstep(d, 14, 170);
    const ditch = d < 11 ? -0.35 : -0.12;
    return base + ditch + blend * (hills + ring) ;
  }

  // Standing-start grid behind the line: two columns, 8 m apart.
  gridSlot(k) {
    const back = 10 + k * 8;
    const index = this.wrap(-Math.round(back / SPACING));
    return { index, lateral: k % 2 === 0 ? 2.6 : -2.6 };
  }

  build(scene, { asphalt, quality = 1 }) {
    const root = new THREE.Group();
    const n = this.count;
    const grassTex = grassTexture();
    const road = new THREE.MeshStandardMaterial({ map: asphalt, roughness: 0.9, metalness: 0, color: 0xffffff });
    road.name = 'road';
    const grass = new THREE.MeshStandardMaterial({ map: grassTex, color: 0xa7b98a, roughness: 0.97 });
    const gravel = new THREE.MeshStandardMaterial({ map: gravelTexture(), color: 0xd9c9a8, roughness: 1 });
    const white = pbr(0xf2f2ea, 0.6);
    const decal = (m) => { const c = m.clone(); c.polygonOffset = true; c.polygonOffsetFactor = -2; c.polygonOffsetUnits = -2; return c; };
    const all = [0, n];
    root.add(this.ribbon(all, -ROAD, ROAD, 0, 0, road, { uv: this.length / 11, receive: true }));
    this.roadMaterial = road;
    for (const s of [-1, 1]) {
      root.add(this.ribbon(all, ROAD * s, 10.6 * s, -0.01, -0.06, grass, { uv: this.length / 7, receive: true, uvWide: 1.2 }));
      root.add(this.ribbon(all, (ROAD - 0.32) * s, (ROAD - 0.17) * s, 0.012, 0.012, decal(white)));
    }
    // Kerbs only where the corners need them: inside at the apex, outside on
    // exit. Gravel traps beyond the outside of the tightest bends.
    const kerbMat = decal(new THREE.MeshStandardMaterial({ vertexColors: true, roughness: 0.55 }));
    for (const [i0, i1, side] of this.zones(1 / 140, 10)) {
      root.add(this.ribbon([i0, i1], (ROAD - 0.05) * side, (ROAD + 1.05) * side, 0.03, 0.07, kerbMat, { kerb: true, receive: true }));
    }
    for (const [i0, i1, side] of this.zones(1 / 140, 22, true)) {
      root.add(this.ribbon([i0, i1], (ROAD - 0.05) * side, (ROAD + 0.95) * side, 0.03, 0.065, kerbMat, { kerb: true, receive: true }));
    }
    for (const [i0, i1, side] of this.zones(1 / 75, 30, true)) {
      root.add(this.ribbon([i0, i1], (ROAD + 1.4) * side, 10.3 * side, 0.005, -0.02, decal(gravel), { uv: (i1 - i0) * SPACING / 6, receive: true }));
    }
    // Start/finish line and grid boxes.
    const line = decal(white);
    root.add(this.ribbon([0, 1], -ROAD, ROAD, 0.014, 0.014, line));
    for (let k = 0; k < 8; k++) {
      const g = this.gridSlot(k);
      root.add(this.ribbon([g.index, g.index + 1], g.lateral - 1.2, g.lateral + 1.2, 0.014, 0.014, line));
    }

    root.add(this.barriers(quality));
    root.add(this.terrain(grassTex));
    root.add(this.scenery(quality));
    scene.add(root);
    return root;
  }

  // Index ranges [i0, i1, side] where |curvature| exceeds k, grown by pad samples.
  zones(k, pad, outside = false) {
    const n = this.count, out = [];
    let i = 0;
    while (i < n) {
      if (Math.abs(this.curvature[i]) < k) { i++; continue; }
      const sign = Math.sign(this.curvature[i]);
      let j = i;
      while (j < n && Math.abs(this.curvature[j]) >= k * 0.8 && Math.sign(this.curvature[j]) === sign) j++;
      out.push([i - pad, j + (outside ? pad * 2 : pad), outside ? -sign : sign]);
      i = j + 1;
    }
    return out;
  }

  // Ribbon over sample range [i0, i1) between lateral offsets a..b at heights h..k.
  ribbon([i0, i1], a, b, h, k, material, { uv = 0, uvWide = 1, receive = false, kerb = false } = {}) {
    const pos = [], uvs = [], col = [], idx = [];
    const red = new THREE.Color(0xd3271d).convertSRGBToLinear(), wht = new THREE.Color(0xf0efe8).convertSRGBToLinear();
    const n = this.count;
    let row = 0;
    for (let i = i0; i <= i1; i++, row++) {
      const j = ((i % n) + n) % n, p = this.path[j], s = this.sides[j];
      // Kerbs: raised sawtooth towards the grass side.
      pos.push(p.x + s.x * a, p.y + h, p.z + s.z * a, p.x + s.x * b, p.y + k, p.z + s.z * b);
      const t = (i - i0) * SPACING;
      const tt = uv ? t / (this.length / uv) : 0;
      uvs.push(0, tt, uvWide, tt);
      if (kerb) { const c = Math.floor(t / 1.6) % 2 ? red : wht; col.push(c.r, c.g, c.b, c.r, c.g, c.b); }
      if (i === i1) break;
      const u = row * 2, v = (row + 1) * 2;
      idx.push(u, v, u + 1, v, v + 1, u + 1);
    }
    const g = new THREE.BufferGeometry();
    g.setAttribute('position', new THREE.Float32BufferAttribute(pos, 3));
    g.setAttribute('uv', new THREE.Float32BufferAttribute(uvs, 2));
    if (kerb) g.setAttribute('color', new THREE.Float32BufferAttribute(col, 3));
    g.setIndex(idx);
    g.computeVertexNormals();
    const nrm = g.attributes.normal;
    if (nrm.getY(0) < 0) for (let i = 0; i < nrm.count; i++) nrm.setXYZ(i, -nrm.getX(i), -nrm.getY(i), -nrm.getZ(i));
    material.side = THREE.DoubleSide;
    const mesh = new THREE.Mesh(g, material);
    mesh.receiveShadow = receive;
    return mesh;
  }

  // Armco: two galvanised beams on posts every 4 m, tyre walls at the hairpins.
  barriers(quality) {
    const group = new THREE.Group();
    const n = this.count;
    const steel = new THREE.MeshStandardMaterial({ color: 0xb9c2c8, roughness: 0.38, metalness: 0.75 });
    for (const s of [-1, 1]) {
      for (const [y0, y1] of [[0.48, 0.78]]) {
        const pos = [], idx = [];
        for (let i = 0; i <= n; i++) {
          const j = i % n, p = this.path[j], sd = this.sides[j];
          // W-beam profile: three ridges facing the road.
          const prof = [[0, y0], [0.05, y0 + 0.06], [0, y0 + 0.12], [0.05, y0 + 0.18], [0, y0 + 0.24], [0.02, y1]];
          for (const [dx, y] of prof) { const o = (10.5 + 0.06 - dx) * s; pos.push(p.x + sd.x * o, p.y + y, p.z + sd.z * o); }
          if (i === n) break;
          const c = prof.length;
          for (let q = 0; q < c - 1; q++) { const a = i * c + q, b = a + c; idx.push(a, b, a + 1, b, b + 1, a + 1); }
        }
        const g = new THREE.BufferGeometry();
        g.setAttribute('position', new THREE.Float32BufferAttribute(pos, 3));
        g.setIndex(idx); g.computeVertexNormals();
        steel.side = THREE.DoubleSide;
        const m = new THREE.Mesh(g, steel); m.receiveShadow = true; m.castShadow = true;
        group.add(m);
      }
    }
    // Posts (instanced).
    const postGeo = new THREE.BoxGeometry(0.1, 0.9, 0.16); postGeo.translate(0, 0.45, 0);
    const step = Math.round(4 / SPACING);
    const count = Math.ceil(n / step) * 2;
    const posts = new THREE.InstancedMesh(postGeo, pbr(0x7d868c, 0.5, 0.6), count);
    const o = new THREE.Object3D(); let c = 0;
    for (const s of [-1, 1]) for (let i = 0; i < n; i += step) {
      const p = this.path[i], sd = this.sides[i];
      o.position.set(p.x + sd.x * 10.66 * s, p.y - 0.05, p.z + sd.z * 10.66 * s);
      o.rotation.set(0, this.yaw(i), 0); o.updateMatrix(); posts.setMatrixAt(c++, o.matrix);
    }
    posts.count = c; group.add(posts);
    // Tyre walls on the outside of the tightest corners.
    const tyre = new THREE.CylinderGeometry(0.32, 0.32, 0.26, 12);
    const tyres = [];
    for (const [i0, i1, side] of this.zones(1 / 70, 20, true)) for (let i = i0; i < i1; i += 1) tyres.push([this.wrap(i), side]);
    const tm = new THREE.InstancedMesh(tyre, new THREE.MeshStandardMaterial({ color: 0x1a1b1d, roughness: 0.9 }), tyres.length * 3);
    c = 0;
    const r = rng(9);
    for (const [i, side] of tyres) for (let lvl = 0; lvl < 3; lvl++) {
      const p = this.path[i], sd = this.sides[i];
      o.position.set(p.x + sd.x * 10.15 * side, p.y + 0.13 + lvl * 0.26, p.z + sd.z * 10.15 * side);
      o.rotation.set(0, r() * 3, 0); o.updateMatrix(); tm.setMatrixAt(c, o.matrix);
      tm.setColorAt(c++, new THREE.Color(lvl === 1 && i % 6 < 3 ? 0xd8d8d0 : 0x1c1d20));
    }
    tm.count = c; tm.castShadow = true; group.add(tm);
    return group;
  }

  terrain(grassTex) {
    const size = 2400, cells = 200;
    const cx = -250, cz = 180;
    const g = new THREE.PlaneGeometry(size, size, cells, cells);
    g.rotateX(-Math.PI / 2);
    const p = g.attributes.position;
    const col = [];
    const lush = new THREE.Color(0x6f8a4a), dry = new THREE.Color(0x9a9a62), rock = new THREE.Color(0x7d786e), dark = new THREE.Color(0x45603a);
    for (let i = 0; i < p.count; i++) {
      const x = p.getX(i) + cx, z = p.getZ(i) + cz;
      const near = this.nearest(x, z);
      const y = this.terrainHeight(x, z, near);
      p.setXYZ(i, x, near.dist < 10.4 ? this.path[near.index].y - 0.6 : y, z);
      const t = fbm(x * 0.01, z * 0.01);
      const c = lush.clone().lerp(dry, THREE.MathUtils.smoothstep(t, 0.45, 0.75)).lerp(dark, THREE.MathUtils.smoothstep(fbm(x * 0.03 + 9, z * 0.03), 0.55, 0.8) * 0.6);
      col.push(c.r, c.g, c.b);
    }
    g.computeVertexNormals();
    // Steep faces turn to rock.
    const nrm = g.attributes.normal;
    for (let i = 0; i < p.count; i++) {
      const steep = THREE.MathUtils.smoothstep(1 - nrm.getY(i), 0.18, 0.4);
      const c = new THREE.Color(col[i * 3], col[i * 3 + 1], col[i * 3 + 2]).lerp(rock, steep);
      col[i * 3] = c.r; col[i * 3 + 1] = c.g; col[i * 3 + 2] = c.b;
    }
    g.setAttribute('color', new THREE.Float32BufferAttribute(col, 3));
    const uv = g.attributes.uv;
    for (let i = 0; i < uv.count; i++) uv.setXY(i, uv.getX(i) * size / 9, uv.getY(i) * size / 9);
    const m = new THREE.MeshStandardMaterial({ vertexColors: true, map: grassTex, roughness: 0.96 });
    const mesh = new THREE.Mesh(g, m);
    mesh.receiveShadow = true;
    return mesh;
  }

  scenery(quality) {
    const group = new THREE.Group();
    const n = this.count;
    const r = rng(20251212);
    const o = new THREE.Object3D();
    // Conifers: trunk + three smooth tiers, instanced with colour variation.
    const tiers = [];
    for (let k = 0; k < 3; k++) { const c = new THREE.ConeGeometry(1.7 - k * 0.42, 2.6, 9, 1); c.translate(0, 2.2 + k * 1.45, 0); tiers.push(c); }
    const crown = mergeGeometries(tiers);
    const trunk = new THREE.CylinderGeometry(0.16, 0.22, 2.4, 6); trunk.translate(0, 1.2, 0);
    const leafy = new THREE.IcosahedronGeometry(2.1, 1); leafy.scale(1, 0.85, 1); leafy.translate(0, 3.6, 0);
    const total = Math.round(2600 * quality);
    const pine = new THREE.InstancedMesh(crown, new THREE.MeshStandardMaterial({ color: 0xffffff, roughness: 0.9 }), total);
    const broad = new THREE.InstancedMesh(leafy, new THREE.MeshStandardMaterial({ color: 0xffffff, roughness: 0.92 }), total);
    const trunks = new THREE.InstancedMesh(trunk, new THREE.MeshStandardMaterial({ color: 0x4a3828, roughness: 1 }), total * 2);
    let a = 0, b = 0, c = 0;
    const greens = [0x2e4f2c, 0x355a30, 0x284423, 0x3d6034, 0x47672f].map((h) => new THREE.Color(h));
    for (let tries = 0; tries < total * 3 && a + b < total; tries++) {
      const i = Math.floor(r() * n), side = r() < 0.5 ? -1 : 1;
      const dist = 15 + Math.pow(r(), 1.6) * 230;
      const p = this.path[i], sd = this.sides[i];
      const x = p.x + sd.x * dist * side + (r() - 0.5) * 8, z = p.z + sd.z * dist * side + (r() - 0.5) * 8;
      const near = this.nearest(x, z);
      if (near.dist < 14) continue;
      if (Math.abs(x) < 48 && z > -20 && z < 150) continue;      // grandstand / pits clearing
      const y = this.terrainHeight(x, z, near);
      const s = 0.8 + r() * 0.9;
      o.position.set(x, y - 0.2, z); o.rotation.set(0, r() * 6.28, 0); o.scale.set(s, s * (0.9 + r() * 0.5), s); o.updateMatrix();
      const tint = greens[Math.floor(r() * greens.length)].clone().multiplyScalar(0.85 + r() * 0.3);
      if (r() < 0.72) { pine.setMatrixAt(a, o.matrix); pine.setColorAt(a++, tint); }
      else { broad.setMatrixAt(b, o.matrix); broad.setColorAt(b++, tint.clone().lerp(new THREE.Color(0x6b7a2e), r() * 0.5)); }
      trunks.setMatrixAt(c++, o.matrix);
    }
    pine.count = a; broad.count = b; trunks.count = c;
    for (const m of [pine, broad, trunks]) { m.castShadow = true; m.receiveShadow = true; group.add(m); }
    // Rocks.
    const rockGeo = new THREE.DodecahedronGeometry(1, 0);
    const rocks = new THREE.InstancedMesh(rockGeo, new THREE.MeshStandardMaterial({ color: 0x8a857a, roughness: 0.95, flatShading: true }), 400);
    let k = 0;
    for (let tries = 0; tries < 1200 && k < 400; tries++) {
      const x = -250 + (r() - 0.5) * 1500, z = 180 + (r() - 0.5) * 1500;
      const near = this.nearest(x, z);
      if (near.dist < 16) continue;
      const s = 0.4 + r() * r() * 3;
      o.position.set(x, this.terrainHeight(x, z, near) - s * 0.3, z); o.rotation.set(r() * 3, r() * 3, r() * 3); o.scale.set(s, s * 0.7, s * 1.1); o.updateMatrix();
      rocks.setMatrixAt(k++, o.matrix);
    }
    rocks.count = k; rocks.castShadow = true; group.add(rocks);

    group.add(this.paddock());
    return group;
  }

  // Grandstand with a crowd, pit building, start gantry and trackside boards.
  paddock() {
    const decor = new THREE.Group();
    const box = (parent, sx, sy, sz, x, y, z, m) => {
      const mesh = new THREE.Mesh(new THREE.BoxGeometry(sx, sy, sz), m);
      mesh.position.set(x, y, z); parent.add(mesh); return mesh;
    };
    const concrete = pbr(0xb4b2ab, 0.9), dark = pbr(0x2a2f36, 0.7), glass = pbr(0x203040, 0.15, 0.6), roof = pbr(0xd9dcdf, 0.5, 0.4);
    const crowd = new THREE.MeshStandardMaterial({ map: crowdTexture(), roughness: 0.9 });
    // The start straight runs along +z at x = 0. Grandstand on the left (+x).
    const stand = new THREE.Group(); stand.position.set(19, 0, 60); decor.add(stand);
    for (let j = 0; j < 9; j++) {
      box(stand, 1.2, 0.5 + j * 0.62, 90, j * 1.2, (0.5 + j * 0.62) / 2, 0, concrete);
      box(stand, 1.0, 0.42, 88, j * 1.2 - 0.05, 0.5 + j * 0.62 + 0.2, 0, crowd);
    }
    for (const z of [-44, -22, 0, 22, 44]) box(stand, 0.4, 11, 0.4, 11, 5.5, z, dark);
    const canopy = box(stand, 14, 0.3, 94, 5, 11, 0, roof); canopy.rotation.z = 0.08;
    // Pit building on the right (-x) with garages and a pit wall.
    const pits = new THREE.Group(); pits.position.set(-24, 0, 70); decor.add(pits);
    box(pits, 12, 7, 120, -6, 3.5, 0, pbr(0xe8e8e4, 0.6));
    for (let k = -5; k <= 5; k++) box(pits, 0.2, 3.6, 8.4, 0.05, 1.8, k * 10.5, dark);
    box(pits, 12.6, 1.6, 121, -6, 6.2, 0, glass);
    box(pits, 0.6, 1.1, 118, 12.9, 0.55, 0, concrete);
    // Start gantry with the light panel.
    const red = pbr(0x9a1810, 0.4);
    for (const x of [-11.6, 11.6]) box(decor, 0.6, 7, 0.6, x, 3.5, 0, dark);
    box(decor, 24, 1.4, 0.9, 0, 6.6, 0, dark);
    for (let k = 0; k < 5; k++) box(decor, 0.5, 0.5, 0.2, -2.4 + k * 1.2, 6.6, -0.5, red);
    // Advertising boards along the main straight (fictional brands).
    const ads = ['APEX', 'NORDA TYRES', 'KESTREL OIL', 'VOLTA', 'RIDGE FM', 'HALCYON', 'STRATA'];
    ads.forEach((name, k) => {
      const mat = new THREE.MeshStandardMaterial({ map: boardTexture(name, k), roughness: 0.6 });
      const z = 150 + k * 40;
      box(decor, 0.15, 1.1, 12, -11.4, 1.0, z, mat);
    });
    // Braking boards before the tight corners: 150 / 100 / 50 m.
    const turns = this.zones(1 / 60, 0);
    for (const [i0, , side] of turns) {
      for (const [m, label] of [[150, '150'], [100, '100'], [50, '50']]) {
        const i = this.wrap(i0 - Math.round(m / SPACING));
        const p = this.path[i], sd = this.sides[i];
        const b = new THREE.Group();
        b.position.set(p.x + sd.x * 11.6 * -side, p.y, p.z + sd.z * 11.6 * -side);
        b.rotation.y = this.yaw(i) + Math.PI;
        box(b, 0.1, 1.7, 0.1, 0, 0.85, 0, dark);
        box(b, 1.1, 0.8, 0.06, 0, 1.9, 0, new THREE.MeshStandardMaterial({ map: boardTexture(label, -1), roughness: 0.6 }));
        decor.add(b);
      }
    }
    return flatten(decor, true);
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

function canvasTexture(w, h, draw, srgb = true) {
  const c = document.createElement('canvas'); c.width = w; c.height = h;
  draw(c.getContext('2d'), w, h);
  const t = new THREE.CanvasTexture(c);
  if (srgb) t.colorSpace = THREE.SRGBColorSpace;
  t.wrapS = t.wrapT = THREE.RepeatWrapping;
  t.anisotropy = 8;
  return t;
}

function grassTexture() {
  return canvasTexture(256, 256, (x, w, h) => {
    const img = x.createImageData(w, h), r = rng(77);
    for (let i = 0; i < w * h; i++) {
      const v = 150 + (r() - 0.5) * 70 + (noise((i % w) * 0.08, Math.floor(i / w) * 0.08) - 0.5) * 50;
      img.data[i * 4] = v * 0.86; img.data[i * 4 + 1] = v; img.data[i * 4 + 2] = v * 0.7; img.data[i * 4 + 3] = 255;
    }
    x.putImageData(img, 0, 0);
  });
}
function gravelTexture() {
  return canvasTexture(256, 256, (x, w, h) => {
    const img = x.createImageData(w, h), r = rng(31);
    for (let i = 0; i < w * h; i++) { const v = 170 + (r() - 0.5) * 110; img.data[i * 4] = v; img.data[i * 4 + 1] = v * 0.95; img.data[i * 4 + 2] = v * 0.86; img.data[i * 4 + 3] = 255; }
    x.putImageData(img, 0, 0);
  });
}
function crowdTexture() {
  return canvasTexture(512, 16, (x, w, h) => {
    const r = rng(5), cols = ['#d23b2f', '#e8e2d0', '#2b5fb0', '#f0c330', '#1d2229', '#7c8a96', '#3a8a4a', '#e07a2a'];
    x.fillStyle = '#3a4048'; x.fillRect(0, 0, w, h);
    for (let i = 0; i < 1400; i++) { x.fillStyle = cols[Math.floor(r() * cols.length)]; x.fillRect(Math.floor(r() * w), Math.floor(r() * h * 0.7), 2, 3 + r() * 2); }
  });
}
function boardTexture(text, k) {
  return canvasTexture(512, 128, (x, w, h) => {
    const bg = ['#0e2a4a', '#f2f2ea', '#c21f1f', '#111418', '#1d6b4a', '#f0c330', '#2a2f8a'][((k % 7) + 7) % 7];
    x.fillStyle = k < 0 ? '#f4f4f0' : bg; x.fillRect(0, 0, w, h);
    x.fillStyle = k < 0 ? '#111' : (bg === '#f2f2ea' || bg === '#f0c330' ? '#111418' : '#ffffff');
    x.font = 'bold 74px "Arial Black", Arial, sans-serif';
    x.textAlign = 'center'; x.textBaseline = 'middle';
    x.fillText(text, w / 2, h / 2 + 4, w - 30);
  });
}

// Precomputed asphalt tile: worn racing line, coarse shoulder, aggregate grain.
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
    const wheel = (Math.abs(u - 0.5) - 0.12) * 18;
    const edge = Math.abs(u - 0.5) * 2;
    bands.push(64 + 10 * Math.pow(edge, 6) - 10 * Math.exp(-wheel * wheel));
  }
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
      const grain = (seed >>> 24) * 0.14 - 18;
      const patch = (noise(x * 0.02, y * 0.02) - 0.5) * 14;
      const tone = Math.max(0, Math.min(255, Math.round(bands[x] + grain + patch)));
      const i = 4 * (x + y * w);
      img.data[i] = tone; img.data[i + 1] = Math.min(255, tone + 1); img.data[i + 2] = Math.min(255, tone + 4); img.data[i + 3] = 255;
    }
  }
  ctx.putImageData(img, 0, 0);
  const tex = new THREE.CanvasTexture(canvas);
  tex.colorSpace = THREE.SRGBColorSpace;
  tex.wrapS = tex.wrapT = THREE.RepeatWrapping;
  tex.anisotropy = Math.min(8, renderer.capabilities.getMaxAnisotropy());
  return tex;
}
