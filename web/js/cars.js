// Web CarLoader. Loads the same original bodies as iOS (exported to GLB by
// Tools/bodyshop.py --glb), applies PBR paint per profile and builds the
// chassis -> shell -> body hierarchy with four independent wheel hubs.
import * as THREE from 'three';
import { GLTFLoader } from 'three/addons/loaders/GLTFLoader.js';
import { RADIUS, RIDE_HEIGHT } from './dynamics.js';

const loader = new GLTFLoader();
const cache = new Map();
// Hosts that cannot serve .glb can ship embedded glTF JSON instead.
const EXT = globalThis.APEX_MODEL_EXT || '.glb';

function load(url) {
  if (!cache.has(url)) cache.set(url, loader.loadAsync(url).then((g) => g.scene).catch((e) => { console.warn('Model failed', url, e); return null; }));
  return cache.get(url);
}

export function preloadCars(garage) {
  return Promise.all([load(`assets/cars/Wheel${EXT}`), ...garage.map((c) => load(`assets/cars/Body_${c.id}${EXT}`))]);
}

// A zero-length normal becomes NaN in the shader, and bloom spreads a single
// NaN pixel over the whole frame. Replace any with straight up.
const sanitized = new WeakSet();
function sanitizeNormals(geometry) {
  const n = geometry.attributes.normal;
  if (!n || sanitized.has(geometry)) return;
  sanitized.add(geometry);
  for (let i = 0; i < n.count; i++) {
    const x = n.getX(i), y = n.getY(i), z = n.getZ(i);
    if (!(x * x + y * y + z * z > 1e-8)) n.setXYZ(i, 0, 1, 0);
  }
}

function finish(mesh, spec, lamps) {
  sanitizeNormals(mesh.geometry);
  mesh.castShadow = true;
  mesh.receiveShadow = false;
  const name = mesh.material?.name || mesh.name;
  const src = mesh.material;
  let m;
  switch (name) {
    case 'paint':
      // Clear-coated metallic paint: base metal flakes under a glossy lacquer.
      m = new THREE.MeshPhysicalMaterial({ color: spec.paint, roughness: 0.32, metalness: 0.55, clearcoat: 1, clearcoatRoughness: 0.05 });
      break;
    case 'glass':
      m = new THREE.MeshPhysicalMaterial({ color: 0x0c1824, roughness: 0.04, metalness: 0.2, clearcoat: 1, clearcoatRoughness: 0.02 });
      break;
    case 'rubber':
      m = new THREE.MeshStandardMaterial({ color: 0x17191c, roughness: 0.82, metalness: 0 });
      break;
    case 'stop':
      m = new THREE.MeshStandardMaterial({ color: 0xce0d17, roughness: 0.2, metalness: 0.15, emissive: 0xff1420, emissiveIntensity: 0.63 });
      lamps.push(m);
      break;
    case 'led':
      m = new THREE.MeshStandardMaterial({ color: 0xe6faff, roughness: 0.15, emissive: 0xe6faff, emissiveIntensity: 2.7 });
      lamps.leds?.push(m);
      break;
    default:
      m = src.clone();
  }
  m.side = THREE.DoubleSide;
  m.name = name;
  mesh.material = m;
}

// Fallback if the GLB is missing: a simple chamfered wedge in the car's size.
function fallbackBody(spec) {
  const g = new THREE.Group();
  const paint = new THREE.MeshPhysicalMaterial({ color: spec.paint, roughness: 0.3, metalness: 0.5, clearcoat: 1 });
  paint.name = 'paint';
  const body = new THREE.Mesh(new THREE.BoxGeometry(spec.width - 0.1, 0.5, spec.length), paint);
  body.position.y = -0.12;
  const cab = new THREE.Mesh(new THREE.BoxGeometry(spec.width * 0.7, 0.36, spec.length * 0.42), new THREE.MeshPhysicalMaterial({ color: 0x0c1824, roughness: 0.05, metalness: 0.2 }));
  cab.position.set(0, 0.3, -0.1);
  g.add(body, cab);
  return g;
}

function fallbackWheel() {
  const geo = new THREE.CylinderGeometry(RADIUS, RADIUS, 0.235, 32);
  geo.rotateZ(Math.PI / 2);
  return new THREE.Mesh(geo, new THREE.MeshStandardMaterial({ color: 0x141516, roughness: 0.8 }));
}

function blobTexture() {
  const c = document.createElement('canvas');
  c.width = 96; c.height = 144;
  const x = c.getContext('2d');
  for (let i = 0; i < 16; i++) {
    x.fillStyle = 'rgba(0,0,0,0.064)';
    x.beginPath();
    x.roundRect(i, i, 96 - 2 * i, 144 - 2 * i, 22);
    x.fill();
  }
  return new THREE.CanvasTexture(c);
}

export async function buildCar(spec, { shadows = true, paint } = {}) {
  const [wheelSrc, bodySrc] = await Promise.all([load(`assets/cars/Wheel${EXT}`), load(`assets/cars/Body_${spec.id}${EXT}`)]);
  const lamps = [];
  lamps.leds = [];
  if (paint !== undefined) spec = { ...spec, paint };
  const chassis = new THREE.Group();
  const shell = new THREE.Group();
  chassis.add(shell);
  const body = bodySrc ? bodySrc.clone(true) : fallbackBody(spec);
  body.traverse((o) => { if (o.isMesh) { finish(o, spec, lamps); o.castShadow = shadows; } });
  shell.add(body);

  const tire = wheelSrc ? wheelSrc.clone(true) : fallbackWheel();
  tire.traverse((o) => {
    if (!o.isMesh) return;
    o.castShadow = shadows;
    o.material = o.material.clone();
    if (o.material.name === 'rubber') { o.material.roughness = 0.85; o.material.color.setHex(0x161718); }
  });
  const hubs = [];
  const tw = spec.width / 2 - 0.135, half = spec.wheelbase / 2;
  // Order matches Vehicle.wheels: FL, FR, RL, RR (left = +X when facing +Z).
  for (const [z, x] of [[half, tw], [half, -tw], [-half, tw], [-half, -tw]]) {
    const hub = new THREE.Group();            // steering pivot
    hub.position.set(x, RADIUS - RIDE_HEIGHT, z);
    const spin = tire.clone(true);            // rolls about the axle (X)
    if (x < 0) spin.scale.x = -1;             // mirror so the face points out
    hub.add(spin);
    chassis.add(hub);
    hubs.push({ hub, spin });
  }

  const blob = new THREE.Mesh(new THREE.PlaneGeometry(spec.width + 0.56, spec.length + 0.4),
    new THREE.MeshBasicMaterial({ map: blobTexture(), transparent: true, depthWrite: false, polygonOffset: true, polygonOffsetFactor: -4, polygonOffsetUnits: -4 }));
  blob.rotation.x = -Math.PI / 2;
  blob.renderOrder = 2;

  // Nitrous flames from the exhausts (same positions as the bodyshop pipes).
  const mid = spec.kind !== 'GT';
  const flames = new THREE.Group();
  const outer = new THREE.MeshBasicMaterial({ color: 0xff8a2a, transparent: true, opacity: 0.85, blending: THREE.AdditiveBlending, depthWrite: false });
  const core = new THREE.MeshBasicMaterial({ color: 0x6fa8ff, transparent: true, opacity: 0.9, blending: THREE.AdditiveBlending, depthWrite: false });
  const cone = new THREE.ConeGeometry(0.06, 0.5, 10, 1, true); cone.rotateX(-Math.PI / 2); cone.translate(0, 0, -0.25);
  const inner = new THREE.ConeGeometry(0.03, 0.22, 8, 1, true); inner.rotateX(-Math.PI / 2); inner.translate(0, 0, -0.11);
  for (const x of mid ? [-0.14, 0.14] : [-0.55, 0.55]) {
    const f = new THREE.Group(); f.position.set(x, -0.2, -spec.length / 2 - 0.04);
    f.add(new THREE.Mesh(cone, outer), new THREE.Mesh(inner, core));
    flames.add(f);
  }
  flames.visible = false;
  shell.add(flames);

  return {
    spec, chassis, shell, hubs, blob, lamps, flames,
    setBrake(level) { for (const l of lamps) l.emissiveIntensity = 0.63 + 3.8 * level; },
    setLights(dark) { for (const l of lamps.leds) l.emissiveIntensity = 2.7 + 5 * dark; },
    setFlames(on, pop = 0) {
      const show = on || pop > 0;
      flames.visible = show;
      if (show) for (const f of flames.children) f.scale.set(1, 1, (on ? 1 : 0.45) * (0.7 + Math.random() * 0.6));
    },
    apply(pose) {
      chassis.position.set(pose.x, pose.y + RIDE_HEIGHT, pose.z);
      chassis.rotation.set(pose.pitch, pose.yaw, 0, 'YXZ');
      shell.rotation.set(pose.bodyPitch, 0, pose.bodyRoll);
      shell.position.y = pose.heave;
      for (let i = 0; i < 4; i++) {
        hubs[i].hub.rotation.y = i < 2 ? pose.steer : 0;
        hubs[i].spin.rotation.x = pose.spin[i];
      }
      blob.position.set(pose.x, pose.y + 0.038, pose.z);
      blob.rotation.set(-Math.PI / 2, 0, 0);
      blob.rotateZ(pose.yaw);
    },
  };
}

// Pool of soft puffs: tyre smoke (thick and lingering in drifts), dust off the
// grass and rain spray. Each emitter keeps its own fractional carry.
export const PUFF = {
  smoke: { life: 1.6, grow: 4.2, start: 0.7, alpha: 0.5, rise: 0.7, spread: 1.4 },
  dust:  { life: 0.9, grow: 2.4, start: 0.5, alpha: 0.45, rise: 0.9, spread: 1.6 },
  spray: { life: 0.55, grow: 2.6, start: 0.6, alpha: 0.28, rise: 0.4, spread: 1.0 },
};
export class Smoke {
  constructor(scene, size = 260) {
    const c = document.createElement('canvas');
    c.width = c.height = 64;
    const x = c.getContext('2d');
    const g = x.createRadialGradient(32, 32, 2, 32, 32, 32);
    g.addColorStop(0, 'rgba(255,255,255,0.9)'); g.addColorStop(0.5, 'rgba(255,255,255,0.35)'); g.addColorStop(1, 'rgba(255,255,255,0)');
    x.fillStyle = g; x.fillRect(0, 0, 64, 64);
    const tex = new THREE.CanvasTexture(c);
    this.items = [];
    for (let i = 0; i < size; i++) {
      const m = new THREE.SpriteMaterial({ map: tex, transparent: true, depthWrite: false, opacity: 0 });
      const s = new THREE.Sprite(m);
      s.visible = false;
      scene.add(s);
      this.items.push({ s, life: 0, max: 1, vx: 0, vy: 0, vz: 0, kind: PUFF.smoke });
    }
    this.next = 0;
    this.carry = new Map();
  }
  emit(rate, dt, origins, color, kind = PUFF.smoke, key = 'p', drift = null) {
    let carry = (this.carry.get(key) || 0) + rate * dt;
    while (carry >= 1) {
      carry -= 1;
      for (const o of origins) {
        const p = this.items[this.next];
        this.next = (this.next + 1) % this.items.length;
        p.s.position.copy(o);
        p.kind = kind;
        p.life = p.max = kind.life * (0.75 + Math.random() * 0.5);
        p.vx = (Math.random() - 0.5) * kind.spread + (drift ? drift.x * 0.25 : 0);
        p.vy = kind.rise * (0.6 + Math.random() * 0.8);
        p.vz = (Math.random() - 0.5) * kind.spread + (drift ? drift.z * 0.25 : 0);
        p.s.material.color.set(color);
        p.s.visible = true;
      }
    }
    this.carry.set(key, carry);
  }
  update(dt) {
    for (const p of this.items) {
      if (!p.s.visible) continue;
      p.life -= dt;
      if (p.life <= 0) { p.s.visible = false; continue; }
      const k = 1 - p.life / p.max;
      const drag = Math.exp(-2.2 * dt);
      p.vx *= drag; p.vz *= drag;
      p.s.position.x += p.vx * dt; p.s.position.y += p.vy * dt; p.s.position.z += p.vz * dt;
      p.s.scale.setScalar(p.kind.start + k * p.kind.grow);
      p.s.material.opacity = p.kind.alpha * (1 - k) * Math.min(1, k * 8);
    }
  }
  clear() { for (const p of this.items) p.s.visible = false; this.carry.clear(); }
}
