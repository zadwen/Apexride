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

function finish(mesh, spec, lamps) {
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

export async function buildCar(spec, { shadows = true } = {}) {
  const [wheelSrc, bodySrc] = await Promise.all([load(`assets/cars/Wheel${EXT}`), load(`assets/cars/Body_${spec.id}${EXT}`)]);
  const lamps = [];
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

  return {
    spec, chassis, shell, hubs, blob, lamps,
    setBrake(level) { for (const l of lamps) l.emissiveIntensity = 0.63 + 3.8 * level; },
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

// Pool of soft smoke puffs emitted behind the rear tires.
export class Smoke {
  constructor(scene) {
    const c = document.createElement('canvas');
    c.width = c.height = 48;
    const x = c.getContext('2d');
    for (let i = 0; i < 21; i++) { x.fillStyle = 'rgba(255,255,255,0.08)'; x.beginPath(); x.arc(24, 24, 24 - i, 0, Math.PI * 2); x.fill(); }
    const tex = new THREE.CanvasTexture(c);
    this.items = [];
    for (let i = 0; i < 90; i++) {
      const m = new THREE.SpriteMaterial({ map: tex, transparent: true, depthWrite: false, opacity: 0 });
      const s = new THREE.Sprite(m);
      s.visible = false;
      scene.add(s);
      this.items.push({ s, life: 0, max: 1, vx: 0, vy: 0, vz: 0 });
    }
    this.next = 0;
    this.carry = 0;
  }
  emit(rate, dt, origins, color) {
    this.carry += rate * dt;
    while (this.carry >= 1) {
      this.carry -= 1;
      for (const o of origins) {
        const p = this.items[this.next];
        this.next = (this.next + 1) % this.items.length;
        p.s.position.copy(o);
        p.life = p.max = 0.45 + Math.random() * 0.25;
        p.vx = (Math.random() - 0.5) * 1.6; p.vy = 0.8 + Math.random() * 0.8; p.vz = (Math.random() - 0.5) * 1.6;
        p.s.material.color.set(color);
        p.s.visible = true;
      }
    }
  }
  update(dt) {
    for (const p of this.items) {
      if (!p.s.visible) continue;
      p.life -= dt;
      if (p.life <= 0) { p.s.visible = false; continue; }
      const k = 1 - p.life / p.max;
      p.s.position.x += p.vx * dt; p.s.position.y += p.vy * dt; p.s.position.z += p.vz * dt;
      p.s.scale.setScalar(0.5 + k * 1.8);
      p.s.material.opacity = 0.43 * (1 - k);
    }
  }
  clear() { for (const p of this.items) p.s.visible = false; this.carry = 0; }
}
