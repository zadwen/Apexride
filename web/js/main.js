import * as THREE from 'three';
import { HDRLoader } from 'three/addons/loaders/HDRLoader.js';
import { EffectComposer } from 'three/addons/postprocessing/EffectComposer.js';
import { RenderPass } from 'three/addons/postprocessing/RenderPass.js';
import { UnrealBloomPass } from 'three/addons/postprocessing/UnrealBloomPass.js';
import { ShaderPass } from 'three/addons/postprocessing/ShaderPass.js';
import { OutputPass } from 'three/addons/postprocessing/OutputPass.js';
import { GARAGE, ASSISTS, Timing, clockText, clamp, blend, RIDE_HEIGHT } from './dynamics.js';
import { Track, asphaltTexture } from './track.js';
import { Vehicle, STEP } from './vehicle.js';
import { buildCar, preloadCars, Smoke, PUFF } from './cars.js';
import { RaceAudio, Radio, TRACKS } from './audio.js';
import { RacingLine, Driver, resolveContacts, RIVAL_NAMES, RIVAL_PAINTS } from './ai.js';
import { Weather, WEATHER_MODES } from './weather.js';

const LAPS = 3;
const FIELD = 8;            // cars in a race, player included
const PLAYER_SLOT = 5;      // grid position of the player (0 = pole)
const COUNTDOWN = 3.6;

// ---------- persistence (never required: private windows can block it) ----------
const store = {
  get(k, d) { try { const v = localStorage.getItem('ridge.' + k); return v === null ? d : JSON.parse(v); } catch { return d; } },
  set(k, v) { try { localStorage.setItem('ridge.' + k, JSON.stringify(v)); } catch { /* ignore */ } },
};
const touchDevice = matchMedia('(pointer: coarse)').matches;
const pick = (v, list, d) => (list.includes(v) ? v : d);
const settings = {
  reduced: store.get('eco', touchDevice && (navigator.hardwareConcurrency || 8) <= 4),
  muted: store.get('muted', false),
  showFPS: store.get('fps', false),
  selection: clamp(store.get('car', 0), 0, GARAGE.length - 1),
  song: globalThis.APEX_NO_RADIO ? -1 : store.get('radio', 0),
  best: store.get('best.ridge2', 0),
  mode: pick(store.get('mode', 'race'), ['race', 'trial'], 'race'),
  assist: pick(store.get('assist', 'sport'), Object.keys(ASSISTS), 'sport'),
  weather: pick(store.get('weather', 'dynamic'), Object.keys(WEATHER_MODES), 'dynamic'),
  cam: 0,
};

const $ = (id) => document.getElementById(id);
const ui = { loading: $('loading'), loadText: $('load-text'), menu: $('menu'), hud: $('hud'), panel: $('panel') };

// ---------- renderer ----------
const canvas = $('game');
const renderer = new THREE.WebGLRenderer({ canvas, antialias: true, alpha: true, powerPreference: 'high-performance' });
renderer.outputColorSpace = THREE.SRGBColorSpace;
renderer.toneMapping = THREE.ACESFilmicToneMapping;
renderer.toneMappingExposure = 1.0;
renderer.shadowMap.enabled = true;
renderer.shadowMap.type = THREE.PCFSoftShadowMap;

const SKY = new THREE.Color(0x94c9ea);
const scene = new THREE.Scene();
scene.background = SKY.clone();
scene.fog = new THREE.Fog(SKY.clone(), 140, 820);
scene.environmentIntensity = 0.64;

const camera = new THREE.PerspectiveCamera(62, 1, 0.4, 1200);

const hemi = new THREE.HemisphereLight(0xc7dcff, 0x56633a, 0.55);
scene.add(hemi);
const sun = new THREE.DirectionalLight(0xffffff, 3.2);
sun.shadow.mapSize.set(2048, 2048);
const SHADOW_HALF = 30;
Object.assign(sun.shadow.camera, { left: -SHADOW_HALF, right: SHADOW_HALF, top: SHADOW_HALF, bottom: -SHADOW_HALF, near: 1, far: 110 });
sun.shadow.bias = -0.0004;
sun.shadow.normalBias = 0.03;
scene.add(sun, sun.target);

// Garage turntable scene.
const garage = new THREE.Scene();
garage.environmentIntensity = 0.9;
const garageCam = new THREE.PerspectiveCamera(26, 1, 0.1, 60);
for (const [p, i] of [[[2, 5, 4], 2.6], [[-4, 2, -3], 1.4]]) {
  const l = new THREE.DirectionalLight(0xffffff, i);
  l.position.set(...p);
  garage.add(l);
}
const floor = new THREE.Mesh(new THREE.CircleGeometry(4.2, 64), new THREE.MeshStandardMaterial({ color: 0x0b0f17, roughness: 0.38, metalness: 0.4, transparent: true, opacity: 0.92 }));
floor.rotation.x = -Math.PI / 2;
garage.add(floor);

// ---------- post-processing ----------
const SpeedBlur = {
  uniforms: { tDiffuse: { value: null }, amount: { value: 0 } },
  vertexShader: 'varying vec2 vUv; void main(){ vUv = uv; gl_Position = projectionMatrix * modelViewMatrix * vec4(position,1.0); }',
  fragmentShader: `uniform sampler2D tDiffuse; uniform float amount; varying vec2 vUv;
    void main(){
      vec2 dir = vUv - vec2(0.5, 0.56);
      float k = amount * smoothstep(0.12, 0.8, length(dir));
      vec4 c = vec4(0.0);
      for (int i = 0; i < 8; i++) { c += texture2D(tDiffuse, vUv - dir * k * (float(i) / 7.0)); }
      gl_FragColor = c / 8.0;
    }`,
};
let composer = null, bloom = null, blurPass = null;
function setupComposer() {
  composer?.dispose();
  composer = null;
  if (settings.reduced) return;
  const size = renderer.getDrawingBufferSize(new THREE.Vector2());
  const rt = new THREE.WebGLRenderTarget(size.x, size.y, { type: THREE.HalfFloatType, samples: 4 });
  composer = new EffectComposer(renderer, rt);
  composer.addPass(new RenderPass(scene, camera));
  bloom = new UnrealBloomPass(new THREE.Vector2(size.x, size.y), 0.3, 0.45, 1.15);
  composer.addPass(bloom);
  blurPass = new ShaderPass(SpeedBlur);
  composer.addPass(blurPass);
  composer.addPass(new OutputPass());
}

// ---------- adaptive resolution (port of RenderBudget) ----------
const budget = { fps: 0, tier: 0, slow: 0, fast: 0, count: 0, duration: 0 };
function observe(elapsed) {
  if (!(elapsed > 0)) return;
  if (elapsed > 0.5) { Object.assign(budget, { count: 0, duration: 0, slow: 0, fast: 0 }); return; }
  budget.duration += elapsed; budget.count++;
  if (budget.duration < 0.999) return;
  budget.fps = Math.round(budget.count / budget.duration);
  const target = settings.reduced ? 30 : 60;
  budget.slow = budget.fps < target * 0.85 ? budget.slow + 1 : 0;
  budget.fast = budget.fps >= target * 0.98 ? budget.fast + 1 : 0;
  const before = budget.tier;
  if (budget.slow >= 2) { budget.tier = Math.min(budget.tier + 1, 2); budget.slow = 0; }
  if (budget.fast >= 5) { budget.tier = Math.max(budget.tier - 1, 0); budget.fast = 0; }
  if (before !== budget.tier) resize();
  budget.count = 0; budget.duration = 0;
}

function resize() {
  const w = window.innerWidth, h = window.innerHeight;
  const cap = settings.reduced ? 1.0 : [1.75, 1.48, 1.25][budget.tier];
  renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, cap));
  renderer.setSize(w, h, false);
  camera.aspect = w / h; camera.updateProjectionMatrix();
  frameGarage(w, h);
  setupComposer();
}
// Pull the turntable camera back on narrower screens so the car always fits,
// and shift it right of the garage panel on wide ones.
function frameGarage(w, h) {
  const aspect = w / h;
  const back = Math.max(1.2, 2.4 / aspect);
  garageCam.position.set(-5.1 * back, 1.41 * back + RIDE_HEIGHT, 4.72 * back);
  garageCam.lookAt(0, RIDE_HEIGHT - 0.04, 0.3);
  garageCam.aspect = aspect;
  if (aspect > 1.15) garageCam.setViewOffset(w, h, -w * 0.15, h * 0.03, w, h); else garageCam.clearViewOffset();
  garageCam.updateProjectionMatrix();
}
window.addEventListener('resize', resize);

// ---------- world ----------
const track = new Track();
const line = new RacingLine(track);
let envTexture = null;
let weather = null;
const smoke = new Smoke(scene);

function updateSun(p, time) {
  // Same fix as iOS: hold the direction in 0.25 s steps and snap the shadow
  // focus to whole shadow-map texels so shadow edges don't crawl at speed.
  const held = Math.floor(time * 4) / 4;
  const phase = held * 0.012;
  const warmth = (1 - Math.cos(phase)) / 2;
  const off = new THREE.Vector3(-30 * Math.cos(phase), 43 - 25 * warmth, 21 + 10 * Math.sin(phase));
  const fwd = off.clone().negate().normalize();
  const right = new THREE.Vector3().crossVectors(fwd, new THREE.Vector3(0, 1, 0)).normalize();
  const lift = new THREE.Vector3().crossVectors(right, fwd);
  const texel = 2 * SHADOW_HALF / sun.shadow.mapSize.width;
  const x = Math.round(p.dot(right) / texel) * texel;
  const y = Math.round(p.dot(lift) / texel) * texel;
  const focus = right.multiplyScalar(x).addScaledVector(lift, y).addScaledVector(fwd, p.dot(fwd));
  sun.target.position.copy(focus);
  sun.position.copy(focus).add(off);
  if (held === updateSun.last) return;
  updateSun.last = held;
  const k = warmth;
  sun.color.setRGB(1, 1 - 0.35 * k, 0.96 - 0.56 * k);
  // Base light levels for the time of day; the weather scales them.
  const base = weather ? weather.base : null;
  const levels = { sun: 3.2 * (1360 - 450 * k) / 1360, env: 0.64 - 0.27 * k, bg: 0.94 - 0.35 * k, hemi: 0.55 - 0.15 * k };
  if (base) {
    Object.assign(base, levels);
    base.fog.setRGB(0.59 + 0.33 * k, 0.78 - 0.16 * k, 0.91 - 0.38 * k);
  } else {
    sun.intensity = levels.sun; scene.environmentIntensity = levels.env; scene.backgroundIntensity = levels.bg; hemi.intensity = levels.hemi;
    scene.fog.color.setRGB(0.59 + 0.33 * k, 0.78 - 0.16 * k, 0.91 - 0.38 * k);
  }
}

// Cameras. The chase cameras follow the interpolated pose with per-axis
// smoothing and yaw along the shortest arc, never the raw car transform, so
// suspension and roll never shake the view. The bumper camera rides the car.
const CAMS = [
  { name: 'CHASE', distance: 6.4, height: 2.3, look: 0.6 },
  { name: 'FAR', distance: 9.2, height: 3.3, look: 0.9 },
  { name: 'BUMPER' },
];
const chase = {
  focus: new THREE.Vector3(), yaw: 0, distance: 6.4, ready: false, fov: 62, kick: 0, shake: 0,
  reset() { this.ready = false; },
  follow(p, pose, speed, dt, boost = 0) {
    const cam = CAMS[settings.cam];
    const yaw = pose.yaw;
    if (!this.ready) { this.focus.copy(p); this.yaw = yaw; this.ready = true; this.distance = cam.distance || 6.4; }
    const hx0 = Math.sin(yaw), hz0 = Math.cos(yaw);
    this.kick += (boost - this.kick) * blend(4, dt);
    this.shake = Math.max(0, this.shake - dt * 3);
    const jx = (Math.random() - 0.5) * this.shake * 0.12, jy = (Math.random() - 0.5) * this.shake * 0.12;
    if (!cam.distance) {
      // Bumper camera: at the roof line, just behind the windscreen.
      this.yaw = yaw; this.focus.copy(p);
      camera.position.set(p.x + hx0 * 0.15, p.y + 0.62 + pose.heave, p.z + hz0 * 0.15);
      camera.lookAt(p.x + hx0 * 20 + jx, p.y + 0.35 + Math.sin(pose.pitch) * -20 + jy, p.z + hz0 * 20);
      camera.rotateZ(-pose.bodyRoll * 0.6);
    } else {
      const err = Math.atan2(Math.sin(yaw - this.yaw), Math.cos(yaw - this.yaw));
      this.yaw += err * blend(7, dt);
      this.distance += (cam.distance + speed * 0.014 - this.kick * 0.8 - this.distance) * blend(4, dt);
      const kxz = blend(27, dt), ky = blend(7, dt);
      this.focus.x += (p.x - this.focus.x) * kxz;
      this.focus.y += (p.y - this.focus.y) * ky;
      this.focus.z += (p.z - this.focus.z) * kxz;
      const hx = Math.sin(this.yaw), hz = Math.cos(this.yaw);
      camera.position.set(this.focus.x - hx * this.distance + jx, this.focus.y + cam.height + jy, this.focus.z - hz * this.distance);
      camera.lookAt(this.focus.x + hx * 4, this.focus.y + cam.look, this.focus.z + hz * 4);
    }
    // A wider lens at speed and on nitrous sells velocity.
    const fov = (cam.distance ? 62 : 70) + clamp((speed - 10) / 60) * 8 + this.kick * 9;
    this.fov += (fov - this.fov) * blend(3, dt);
    if (Math.abs(camera.fov - this.fov) > 0.01) { camera.fov = this.fov; camera.updateProjectionMatrix(); }
  },
};

// ---------- game state ----------
const audio = new RaceAudio();
const radio = new Radio();
radio.onTrack = (id) => { settings.song = id; store.set('radio', id); renderRadio(); };
const displays = [];      // garage display models, one per car
let phase = 'loading';
let session = null;
let daylight = 0;
let pageActive = true;

function configureAudio() {
  const playing = phase === 'racing' || phase === 'countdown';
  radio.configure(settings.song, !settings.muted, pageActive && phase !== 'paused' && phase !== 'loading');
  if (!settings.muted && pageActive && playing && session) audio.start(session.player.vehicle.spec.id); else audio.stop();
}

function removeSession() {
  if (!session) return;
  for (const c of session.cars) scene.remove(c.car.chassis, c.car.blob);
  session = null;
}

let starting = false;
async function startRace() {
  if (starting) return;
  starting = true;
  try {
    audio.ensure();
    store.set('car', settings.selection);
    removeSession();
    const assist = ASSISTS[settings.assist];
    const spec = GARAGE[settings.selection];
    const race = settings.mode === 'race';
    const cars = [];
    const add = async (spec, opts, isPlayer, slot) => {
      const car = await buildCar(spec, { shadows: !settings.reduced && (isPlayer || cars.length < 4), paint: opts.paint });
      scene.add(car.chassis, car.blob);
      const vehicle = new Vehicle(spec, track, isPlayer ? assist : ASSISTS.full);
      const timing = new Timing();
      const entry = { car, vehicle, timing, isPlayer, name: opts.name, finished: false, time: 0, slot };
      if (slot === null) { vehicle.reset(0); timing.previous = 0; timing.progress = 0; }
      else {
        const g = track.gridSlot(slot);
        vehicle.reset(g.index, g.lateral);
        timing.previous = g.index; timing.progress = g.index - track.count;
      }
      vehicle.dyn.tank = isPlayer ? 0.5 : 0.4;
      cars.push(entry);
      return entry;
    };
    const player = await add(spec, { name: 'YOU' }, true, race ? PLAYER_SLOT : null);
    if (race) {
      // Rivals: a mixed field in fictional liveries. Faster cars start further
      // back; skill spreads the pace so there is always someone to chase.
      const names = [...RIVAL_NAMES].sort(() => Math.random() - 0.5);
      const paints = [...RIVAL_PAINTS].sort(() => Math.random() - 0.5);
      let r = 0;
      for (let slot = 0; slot < FIELD; slot++) {
        if (slot === PLAYER_SLOT) continue;
        const rs = GARAGE[(settings.selection + 1 + r) % GARAGE.length];
        const e = await add(rs, { name: names[r], paint: paints[r] }, false, slot);
        const pace = 0.86 + 0.07 * (1 - slot / FIELD) + (Math.random() - 0.5) * 0.02;
        e.driver = new Driver(e.vehicle, line, { skill: pace, bias: ((r % 3) - 1) * 0.5, seed: r });
        r++;
      }
    }
    session = {
      cars, player, race, countdown: COUNTDOWN, finished: false, wrongWay: false, offRoad: false,
      acc: 0, impact: 0, lastHit: -1, clock: 0, raceTime: 0, stuck: 0,
      drift: { chain: 0, mult: 1, grace: 0, active: false, total: 0, best: 0 },
      toast: { text: '', t: 0 }, finishOrder: [],
    };
    smoke.clear();
    daylight = 0; updateSun.last = undefined;
    weather.reset(settings.weather);
    resetCamera();
    setPhase('countdown');
    if (touchDevice) document.documentElement.requestFullscreen?.().catch(() => {});
  } finally { starting = false; }
}

function resetCamera() {
  const v = session.player.vehicle;
  chase.reset();
  const pose = v.pose(1);
  chase.follow(new THREE.Vector3(pose.x, pose.y + RIDE_HEIGHT, pose.z), pose, 0, 0);
}

function recover(penalty = true) {
  const s = session, p = s.player;
  p.vehicle.reset(p.timing.previous, 0);
  resetCamera();
  s.offRoad = false; s.wrongWay = false; s.stuck = 0;
  loseDrift();
  if (penalty && s.countdown <= 0) { p.timing.elapsed += 2; toast('RECOVERED  +2 S'); }
}

// ---------- input ----------
const held = new Set();
const keyMap = {
  ArrowLeft: 'left', KeyA: 'left', ArrowRight: 'right', KeyD: 'right', ArrowUp: 'gas', KeyW: 'gas', ArrowDown: 'brake', KeyS: 'brake',
  Space: 'drift', ShiftLeft: 'boost', ShiftRight: 'boost', KeyN: 'boost',
};
window.addEventListener('keydown', (e) => {
  if (keyMap[e.code]) { held.add(keyMap[e.code]); if (phase === 'racing' || phase === 'countdown') e.preventDefault(); }
  if (e.repeat) return;
  if (e.code === 'Escape' || e.code === 'KeyP') togglePause();
  else if (e.code === 'KeyR' && phase === 'racing') recover();
  else if (e.code === 'KeyC' && session) cycleCamera();
  else if (e.code === 'KeyM') toggleMute();
  else if (e.code === 'Enter' && (phase === 'menu' || phase === 'finished')) startRace();
  else if (phase === 'menu' && (e.code === 'KeyQ' || e.code === 'KeyE')) select(settings.selection + (e.code === 'KeyE' ? 1 : -1));
});
window.addEventListener('keyup', (e) => { if (keyMap[e.code]) held.delete(keyMap[e.code]); });
window.addEventListener('blur', () => held.clear());

for (const el of document.querySelectorAll('[data-hold]')) {
  const key = el.dataset.hold;
  const on = (e) => { e.preventDefault(); el.setPointerCapture?.(e.pointerId); held.add(key); el.classList.add('down'); };
  const off = () => { held.delete(key); el.classList.remove('down'); };
  el.addEventListener('pointerdown', on);
  el.addEventListener('pointerup', off);
  el.addEventListener('pointercancel', off);
  el.addEventListener('lostpointercapture', off);
  el.addEventListener('contextmenu', (e) => e.preventDefault());
}

let padPrev = {};
function readControls() {
  const c = { steer: 0, gas: 0, brake: 0, drift: false, boost: false };
  const pad = [...(navigator.getGamepads?.() || [])].find((p) => p && p.connected);
  const axis = pad ? pad.axes[0] || 0 : 0;
  c.steer = held.has('left') ? 1 : held.has('right') ? -1 : (Math.abs(axis) > 0.09 ? -Math.sign(axis) * ((Math.abs(axis) - 0.09) / 0.91) ** 1.4 : 0);
  c.gas = held.has('gas') ? 1 : (pad?.buttons[7]?.value || 0);
  c.brake = held.has('brake') ? 1 : (pad?.buttons[6]?.value || 0);
  c.drift = held.has('drift') || !!pad?.buttons[0]?.pressed;
  c.boost = held.has('boost') || !!pad?.buttons[1]?.pressed || !!pad?.buttons[5]?.pressed;
  if (c.brake > 0.1) c.gas = 0;
  const now = { start: !!pad?.buttons[9]?.pressed, cam: !!pad?.buttons[3]?.pressed };
  if (now.start && !padPrev.start) { if (phase === 'menu' || phase === 'finished') startRace(); else togglePause(); }
  if (now.cam && !padPrev.cam && session) cycleCamera();
  padPrev = now;
  return c;
}

function cycleCamera() { settings.cam = (settings.cam + 1) % CAMS.length; resetCamera(); toast(CAMS[settings.cam].name + ' CAM'); }
function toast(text, t = 1.6) { if (session) session.toast = { text, t }; }

// ---------- race logic ----------
// Unwrapped distance covered since the start (m), for positions and gaps.
function covered(e) {
  const t = e.timing;
  if (e.finished) return 1e9 - e.time;
  return (t.lap - 1) * track.length + (t.progress >= 0 ? track.distances[Math.min(track.count, t.progress)] : t.progress * track.length / track.count);
}
function standings() { return [...session.cars].sort((a, b) => covered(b) - covered(a)); }

// Drift scoring: points flow while the car is sideways at speed; linked
// drifts within 1.6 s raise the multiplier (up to x5). Banking a chain or a
// long slide refills nitrous. Contact or grass loses the chain.
function scoreDrift(dt) {
  const s = session, v = s.player.vehicle, d = s.drift;
  const beta = Math.abs(v.beta), sp = v.forwardSpeed;
  const sideways = beta > 0.17 && beta < 1.4 && sp > 9 && !v.grass;
  if (sideways) {
    if (!d.active && d.grace > 0) d.mult = Math.min(5, d.mult + 1);
    d.active = true; d.grace = 1.6;
    d.chain += dt * sp * beta * 57.3 * 0.55;
    v.dyn.tank = Math.min(1, v.dyn.tank + dt * 0.05 * clamp(beta / 0.5));
  } else if (d.active || d.chain > 0) {
    d.active = false;
    d.grace -= dt;
    if (v.grass || v.speed < 4) loseDrift();
    else if (d.grace <= 0) bankDrift();
  }
}
function bankDrift() {
  const s = session, d = s.drift;
  const pts = Math.round(d.chain * d.mult);
  if (pts >= 150) {
    d.total += pts; d.best = Math.max(d.best, pts);
    s.player.vehicle.dyn.tank = Math.min(1, s.player.vehicle.dyn.tank + Math.min(0.25, pts / 12000));
    const word = pts > 6000 ? 'INSANE DRIFT' : pts > 2500 ? 'GREAT DRIFT' : 'DRIFT';
    toast(`${word}  +${pts.toLocaleString('en-US')}`);
  }
  d.chain = 0; d.mult = 1; d.grace = 0; d.active = false;
}
function loseDrift() {
  const d = session?.drift;
  if (!d) return;
  if (d.chain * d.mult > 400) toast('DRIFT LOST');
  d.chain = 0; d.mult = 1; d.grace = 0; d.active = false;
}

// Slipstream: within 4-30 m behind another car and roughly in line.
function slipstream(e, cars) {
  const v = e.vehicle, fx = Math.sin(v.yaw), fz = Math.cos(v.yaw);
  let best = 0;
  if (v.speed < 18) return 0;
  for (const o of cars) {
    if (o === e) continue;
    const dx = o.vehicle.x - v.x, dz = o.vehicle.z - v.z;
    const along = dx * fx + dz * fz, side = Math.abs(dx * fz - dz * fx);
    if (along > 4 && along < 30 && side < 1.8) best = Math.max(best, 1 - (along - 4) / 26);
  }
  return best;
}

// ---------- simulation ----------
const tmp = new THREE.Vector3();
function physicsStep() {
  const s = session, cars = s.cars, p = s.player, v = p.vehicle;
  const go = s.countdown <= 0;
  if (!go) {
    s.countdown -= STEP;
    if (s.countdown <= 0) { for (const e of cars) e.timing.elapsed = -s.countdown; setPhase('racing'); }
  } else s.raceTime += STEP;
  const vehicles = cars.map((e) => e.vehicle);
  for (const e of cars) {
    const ve = e.vehicle;
    let input;
    if (!go) input = { steer: 0, gas: e.isPlayer ? s.controls.gas * 0.35 : 0, brake: 1, drift: false };
    else if (e.isPlayer) input = s.finished ? { steer: 0, gas: 0, brake: 0.4, drift: false } : s.controls;
    else if (e.finished) input = { steer: e.driver.control(vehicles, STEP).steer, gas: 0, brake: 0.3, drift: false };
    else input = e.driver.control(vehicles, STEP);
    ve.draft = go ? slipstream(e, cars) : 0;
    // Nitrous trickles back; slipstreaming fills it faster.
    if (go) ve.dyn.tank = Math.min(1, ve.dyn.tank + STEP * (0.01 + 0.05 * ve.draft) * (e.isPlayer ? 1 : 1.4));
    ve.step(input, STEP);
    if (go && !e.finished) {
      e.timing.elapsed += STEP;
      if (e.timing.visit(ve.index, track.count)) {
        e.finished = true; e.time = e.timing.total;
        s.finishOrder.push(e);
        if (e.isPlayer) s.finished = true;
      } else if (e.isPlayer && e.timing.splits.length && e.lastLap !== e.timing.splits.length) {
        e.lastLap = e.timing.splits.length;
        toast(`LAP ${e.lastLap}  ${clockText(e.timing.splits.at(-1))}`, 2.2);
      }
    }
  }
  const hit = cars.length > 1 ? resolveContacts(vehicles, v) : 0;
  if (hit > 1.5) { s.impact = Math.max(s.impact, hit); loseDrift(); }
  const q = v.q;
  if (q.distance2 > 225) { recover(); return; }
  s.offRoad = v.grass;
  s.stuck = go && v.speed < 1 && s.controls.gas > 0.5 ? s.stuck + STEP : 0;
  const t = track.tangents[q.index];
  s.wrongWay = v.vx * t.x + v.vz * t.z < -3;
  if (go) s.fraction = p.finished ? 1 : track.distances[clamp(p.timing.progress, 0, track.count)] / track.length;
  if (v.impact > 0) {
    if (s.clock - s.lastHit > 0.35) { s.impact = Math.max(s.impact, v.impact); s.lastHit = s.clock; chase.shake = Math.min(1, v.impact / 10); loseDrift(); }
    v.impact = 0;
  }
  if (go && !s.finished) scoreDrift(STEP);
  // Mild rubber band: rivals far ahead ease off, rivals far behind push.
  if (s.race && go) {
    const mine = covered(p);
    for (const e of cars) if (e.driver) {
      const gap = covered(e) - mine;
      e.driver.rubber = 1 - clamp(gap / 2500, -0.05, 0.05);
    }
  }
  s.clock += STEP;
  if (s.finished && phase === 'racing') { s.finishDelay = (s.finishDelay ?? 2.5) - STEP; if (s.finishDelay <= 0) finish(); }
}

function finish() {
  const s = session;
  if (s.drift.chain > 0) bankDrift();
  // Rivals still running get a projected time from their pace so far.
  s.results = standings().map((e) => {
    if (e.finished) return { e, time: e.time };
    const dist = Math.max(1, covered(e));
    const total = LAPS * track.length;
    return { e, time: s.raceTime * total / dist, projected: true };
  }).sort((a, b) => a.time - b.time);
  s.position = s.results.findIndex((r) => r.e.isPlayer) + 1;
  const time = s.player.time;
  if (!settings.best || time < settings.best) { settings.best = time; store.set('best.ridge2', time); s.record = true; }
  setPhase('finished');
}

// ---------- frame loop ----------
let last = performance.now();
let hudClock = 0;
const vel = new THREE.Vector3(), prevCam = new THREE.Vector3();
const fwdV = new THREE.Vector3();
function frame(now) {
  requestAnimationFrame(frame);
  const elapsed = (now - last) / 1000;
  // Eco: draw at ~30 fps. Physics still runs at the fixed 120 Hz step.
  if (settings.reduced && elapsed < 1 / 31 && phase !== 'menu') return;
  last = now;
  const dt = Math.min(elapsed, 0.1);
  observe(elapsed);
  if (phase === 'menu' || phase === 'loading') { drawGarage(dt); return; }
  if (!session) return;
  const s = session;
  const live = phase === 'racing' || phase === 'countdown';
  if (live) {
    s.controls = readControls();
    s.acc = Math.min(s.acc + dt, 0.25);
    while (s.acc >= STEP && (phase === 'racing' || phase === 'countdown')) { physicsStep(); s.acc -= STEP; }
    daylight += dt;
    s.toast.t -= dt;
  } else readControls();
  if (!session) return;
  const alpha = live ? s.acc / STEP : 1;
  const v = s.player.vehicle;
  const boosting = v.dyn.boost > 0.4 && v.dyn.tank > 0 && v.dyn.gas > 0.2;
  // Weather first (it sets grip and light levels for this frame).
  const grip = weather.update(live ? dt : 0, camera, vel, live);
  for (const e of s.cars) { e.vehicle.wet = weather.wet; e.driver?.setGrip(grip); }
  const dark = clamp(weather.dim * 0.8 + weather.rain * 0.3);
  for (const e of s.cars) {
    const ve = e.vehicle;
    const pose = ve.pose(alpha);
    e.car.apply(pose);
    e.car.setBrake(Math.max(ve.dyn.brake, ve.dyn.drift));
    e.car.setLights(dark);
    e.car.setFlames(ve.dyn.boost > 0.4 && ve.dyn.tank > 0 && ve.dyn.gas > 0.2, ve.dyn.gas < 0.1 && ve.dyn.rpm > 5600 && Math.random() < 0.12 ? 1 : 0);
    e.pose = pose;
  }
  const pose = s.player.pose;
  tmp.set(pose.x, pose.y + RIDE_HEIGHT, pose.z);
  chase.follow(tmp, pose, v.speed, live ? dt : 0, boosting ? 1 : 0);
  if (dt > 0) { vel.copy(camera.position).sub(prevCam).divideScalar(Math.max(dt, 1e-3)); if (vel.lengthSq() > 10000) vel.set(0, 0, 0); }
  prevCam.copy(camera.position);
  updateSun(tmp, daylight);
  if (live) emitParticles(dt);
  smoke.update(live ? dt : 0);
  if (composer) {
    blurPass.uniforms.amount.value = clamp((v.speed - 18) / 60) * 0.05 + (boosting ? 0.03 : 0);
    blurPass.enabled = blurPass.uniforms.amount.value > 0.001;
    bloom.strength = 0.3 + weather.flash * 0.6 + dark * 0.15;
    sun.castShadow = weather.dim < 0.92;
    composer.render(dt);
  } else {
    sun.castShadow = false;
    renderer.render(scene, camera);
  }
  hudClock += dt;
  if (hudClock >= 1 / 24 || !live) {
    hudClock = 0;
    renderHUD();
    audio.mix({ dyn: v.dyn, speed: v.speed, slide: v.slide, grass: v.grass, wet: weather.wet, rain: weather.rain, impact: s.impact, scrape: v.scrape, thunder: weather.takeThunder() });
    s.impact = 0;
    camera.getWorldDirection(fwdV);
    const near = s.cars.filter((e) => !e.isPlayer)
      .map((e) => ({ e, d: (e.vehicle.x - v.x) ** 2 + (e.vehicle.z - v.z) ** 2 }))
      .filter((r) => r.d < 120 * 120).sort((a, b) => a.d - b.d).slice(0, 3)
      .map(({ e }) => ({ key: e.slot, id: e.vehicle.spec.id, pos: { x: e.vehicle.x, y: e.vehicle.y + 0.4, z: e.vehicle.z }, rpm: e.vehicle.dyn.rpm, gas: e.vehicle.dyn.gas }));
    audio.rivalsMix(near, { pos: camera.position, fwd: fwdV });
  }
}

const wheelPos = new THREE.Vector3();
function emitParticles(dt) {
  const s = session;
  for (const e of s.cars) {
    const v = e.vehicle;
    const far = (v.x - camera.position.x) ** 2 + (v.z - camera.position.z) ** 2 > 90 * 90;
    if (far) continue;
    const key = 'c' + e.slot;
    const rear = () => e.car.hubs.slice(2).map((h) => h.hub.getWorldPosition(new THREE.Vector3()).add(wheelPos.set(0, -0.22, 0)));
    const back = { x: -v.vx, z: -v.vz };
    if (v.grass && v.speed > 3) smoke.emit(Math.min(30, v.speed * 1.4), dt, rear(), 0xc9b089, PUFF.dust, key + 'd');
    else if (v.slide > 0.12 && weather.wet < 0.5) smoke.emit(40 * v.slide, dt, rear(), 0xf2f2f2, PUFF.smoke, key + 's');
    if (weather.wet > 0.3 && v.speed > 9) smoke.emit(v.speed * 0.9 * weather.wet, dt, rear(), 0xd5dde6, PUFF.spray, key + 'w', back);
  }
}

let turntable = 0.6;
const FIXED_YAW = (() => { const v = new URLSearchParams(location.search).get('yaw'); return v === null ? null : Number(v); })();
function drawGarage(dt) {
  // ?yaw=<radians> freezes the turntable, for screenshots and model checks.
  turntable = FIXED_YAW ?? turntable + dt * 0.35;
  const d = displays[settings.selection];
  for (const x of displays) if (x) x.chassis.visible = x === d;
  if (d) d.apply({ x: 0, y: 0, z: 0, yaw: turntable, pitch: 0, bodyPitch: 0, bodyRoll: 0, heave: 0, steer: 0.18, spin: [0, 0, 0, 0] });
  sun.castShadow = false;
  renderer.render(garage, garageCam);
}

// ---------- UI ----------
function setPhase(p) {
  phase = p;
  document.body.dataset.phase = p;
  ui.menu.hidden = p !== 'menu';
  ui.hud.hidden = !(p === 'racing' || p === 'countdown');
  ui.panel.hidden = !(p === 'paused' || p === 'finished');
  if (p === 'paused' || p === 'finished') renderPanel();
  if (p === 'menu') renderMenu();
  // Keep inputs held through countdown -> racing (launching on "GO").
  if (p !== 'racing' && p !== 'countdown') {
    held.clear();
    for (const el of document.querySelectorAll('[data-hold]')) el.classList.remove('down');
  }
  configureAudio();
}

function togglePause() {
  if (phase === 'racing' || phase === 'countdown') { session.resumeTo = phase; setPhase('paused'); }
  else if (phase === 'paused') { last = performance.now(); setPhase(session.resumeTo || 'racing'); }
}
function toggleMute() { settings.muted = !settings.muted; store.set('muted', settings.muted); renderToggles(); configureAudio(); }
function nextSong() {
  settings.song = settings.song === TRACKS.length - 1 ? -1 : settings.song + 1;
  store.set('radio', settings.song);
  renderRadio(); configureAudio();
}
function toggleQuality() { settings.reduced = !settings.reduced; store.set('eco', settings.reduced); budget.tier = 0; resize(); renderToggles(); }
function select(i) { settings.selection = (i + GARAGE.length) % GARAGE.length; store.set('car', settings.selection); renderMenu(); }
function cycle(key, list) {
  settings[key] = list[(list.indexOf(settings[key]) + 1) % list.length];
  store.set(key, settings[key]);
  renderMenu();
}

const songName = () => settings.song < 0 ? 'Radio off' : TRACKS[settings.song][1];
function renderRadio() { for (const el of document.querySelectorAll('.radio-name')) el.textContent = songName(); }
function renderToggles() {
  for (const el of document.querySelectorAll('.quality')) el.textContent = settings.reduced ? 'ECO 30' : 'HIGH 60';
  for (const el of document.querySelectorAll('.mute')) { el.textContent = settings.muted ? 'SOUND OFF' : 'SOUND ON'; el.setAttribute('aria-pressed', String(!settings.muted)); }
  for (const el of document.querySelectorAll('.fps-toggle')) el.textContent = settings.showFPS ? 'HIDE FPS' : 'SHOW FPS';
  for (const el of document.querySelectorAll('.radio')) el.disabled = settings.muted;
}

const hex = (n) => '#' + n.toString(16).padStart(6, '0');
function renderMenu() {
  const car = GARAGE[settings.selection];
  document.documentElement.style.setProperty('--accent', hex(car.paint));
  $('car-name').textContent = car.name;
  $('car-sub').textContent = `${car.kind.toUpperCase()}  /  ${car.kg.toLocaleString('en-US')} KG  /  ${car.torque} NM`;
  $('car-num').textContent = '0' + (settings.selection + 1);
  const metric = (id, f) => { const v = clamp(f); $(id).style.setProperty('--v', v); $(id + '-n').textContent = Math.round(v * 100); };
  metric('m-speed', (car.torque / car.kg) / Math.sqrt(car.cda) * 1.45);
  metric('m-accel', car.torque / car.kg * 2);
  metric('m-handling', (car.mu - 1) * 2.2 + car.cla * 0.35 + car.lock * 0.5);
  for (const t of document.querySelectorAll('.tab')) t.classList.toggle('on', (t.dataset.fancy === '1') === car.fancy);
  for (const [i, el] of [...document.querySelectorAll('.card')].entries()) el.classList.toggle('on', i === settings.selection);
  $('best').textContent = settings.best > 0 ? 'BEST  ' + clockText(settings.best) : 'NO BEST TIME YET';
  for (const b of document.querySelectorAll('.mode')) b.classList.toggle('on', b.dataset.mode === settings.mode);
  for (const el of document.querySelectorAll('.assists')) el.textContent = 'ASSISTS ' + ASSISTS[settings.assist].label;
  for (const el of document.querySelectorAll('.weather')) el.textContent = 'WEATHER ' + WEATHER_MODES[settings.weather];
  $('start').innerHTML = (settings.mode === 'race' ? 'START RACE' : 'START TRIAL') + ' <span>⚑</span>';
  renderRadio(); renderToggles();
}

function buildCards() {
  const row = $('cards');
  row.innerHTML = '';
  GARAGE.forEach((car, i) => {
    const b = document.createElement('button');
    b.className = 'card';
    b.setAttribute('aria-label', car.name);
    b.style.setProperty('--paint', hex(car.paint));
    b.innerHTML = `<span class="thumb"></span><span class="card-name">${car.name}</span><span class="card-kind">${car.kind}</span>`;
    b.addEventListener('click', () => select(i));
    row.appendChild(b);
  });
}

function renderHUD() {
  const s = session, p = s.player, v = p.vehicle;
  $('h-lap').textContent = `LAP ${Math.min(LAPS, p.timing.lap)}/${LAPS}`;
  $('h-time').textContent = clockText(Math.max(0, p.finished ? p.time : p.timing.elapsed));
  $('h-bar').style.setProperty('--v', s.fraction || 0);
  $('h-speed').textContent = Math.round(v.speed * 3.6);
  $('h-gear').textContent = `KM/H   G${v.dyn.gear}`;
  $('h-rpm').style.setProperty('--v', Math.min(1, v.dyn.rpm / 7900));
  $('h-rpm').classList.toggle('red', v.dyn.rpm > 6900);
  // Position and leaderboard.
  const order = s.race ? standings() : [p];
  const pos = order.indexOf(p) + 1;
  $('h-pct').textContent = s.race ? `P${pos}/${order.length}` : `${Math.round((s.fraction || 0) * 100)}%`;
  $('h-pos').hidden = !s.race;
  $('h-board').hidden = !s.race;
  if (s.race) {
    $('h-pos').innerHTML = `<b>P${pos}</b><small>/${order.length}</small>`;
    const lead = covered(order[0]);
    $('h-board').innerHTML = order.map((e, i) => {
      const gap = e.finished ? 'FINISHED' : i === 0 ? 'LEADER' : order[0].finished ? `LAP ${e.timing.lap}`
        : `+${((lead - covered(e)) / Math.max(15, e.vehicle.speed)).toFixed(1)}`;
      return `<li class="${e.isPlayer ? 'me' : ''}"><i>${i + 1}</i><span>${e.name}</span><span>${gap}</span></li>`;
    }).join('');
  }
  $('h-weather').textContent = weather.label;
  const nitro = $('h-nitro');
  nitro.style.setProperty('--v', v.dyn.tank);
  nitro.parentElement.classList.toggle('on', v.dyn.boost > 0.4 && v.dyn.tank > 0);
  const d = s.drift;
  $('h-drift').hidden = d.chain < 50;
  $('h-drift-n').textContent = Math.round(d.chain * d.mult).toLocaleString('en-US');
  $('h-drift-x').textContent = `DRIFT ×${d.mult}`;
  $('h-toast').hidden = s.toast.t <= 0;
  $('h-toast').textContent = s.toast.text;
  const warn = s.stuck > 1.5 ? (touchDevice ? 'STUCK: TAP ↺ TO RECOVER' : 'STUCK: PRESS R TO RECOVER')
    : s.wrongWay ? 'WRONG WAY' : s.offRoad ? 'LOW GRIP' : v.draft > 0.3 ? 'SLIPSTREAM' : '';
  $('h-warn').textContent = warn; $('h-warn').hidden = !warn;
  $('h-fps').hidden = !settings.showFPS; $('h-fps').textContent = `${budget.fps} FPS`;
  // Start lights: five reds come on one by one, then all go out for GO.
  const lights = $('h-lights'), cd = $('h-count');
  if (phase === 'countdown') {
    const t = COUNTDOWN - s.countdown;
    lights.hidden = false; lights.classList.remove('go');
    [...lights.children].forEach((el, k) => el.classList.toggle('on', t > 0.6 + k * 0.6));
    cd.hidden = true;
  } else if (s.raceTime < 1) {
    lights.hidden = false; lights.classList.add('go');
    cd.textContent = 'GO'; cd.hidden = false;
  } else if (p.finished) {
    lights.hidden = true; cd.textContent = s.race ? `P${pos}` : 'FINISH'; cd.hidden = false;
  } else { lights.hidden = true; cd.hidden = true; }
  $('h-recover').disabled = phase === 'countdown';
}

const ordinal = (n) => n + (n === 1 ? 'st' : n === 2 ? 'nd' : n === 3 ? 'rd' : 'th');
function renderPanel() {
  const finished = phase === 'finished', s = session;
  $('p-title').textContent = finished ? (s.race ? (s.position === 1 ? 'VICTORY' : ordinal(s.position).toUpperCase()) : 'FINISH') : 'PAUSED';
  $('p-total').hidden = !finished;
  $('p-splits').innerHTML = '';
  $('p-results').innerHTML = '';
  $('p-results').hidden = !(finished && s?.race);
  $('p-drift').textContent = '';
  if (finished && s) {
    $('p-total').textContent = clockText(s.player.time) + (s.record ? '  •  NEW BEST' : '');
    s.player.timing.splits.forEach((t, i) => { const li = document.createElement('li'); li.textContent = `LAP 0${i + 1}      ${clockText(t)}`; $('p-splits').appendChild(li); });
    if (s.race) {
      const lead = s.results[0].time;
      $('p-results').innerHTML = s.results.map((r, i) => `<li class="${r.e.isPlayer ? 'me' : ''}"><b>${i + 1}</b><span>${r.e.name} <small>${r.e.vehicle.spec.name}</small></span><span>${i === 0 ? clockText(r.time) : '+' + (r.time - lead).toFixed(2)}${r.projected ? '*' : ''}</span></li>`).join('');
    }
    if (s.drift.total > 0) $('p-drift').textContent = `DRIFT SCORE  ${s.drift.total.toLocaleString('en-US')}   •   BEST CHAIN  ${s.drift.best.toLocaleString('en-US')}`;
  }
  $('p-info').hidden = finished;
  $('p-info').textContent = `${settings.mode === 'race' ? 'RACE' : 'TIME TRIAL'}  /  ${LAPS} LAPS  /  ${(track.length / 1000).toFixed(2)} KM`;
  $('p-best').textContent = settings.best > 0 ? 'BEST    ' + clockText(settings.best) : '';
  $('p-go').textContent = finished ? 'RACE AGAIN' : 'RESUME';
  $('p-restart').hidden = finished;
  $('p-options').hidden = finished;
  renderToggles();
}

// Wire buttons.
$('start').addEventListener('click', startRace);
$('prev').addEventListener('click', () => select(settings.selection - 1));
$('next').addEventListener('click', () => select(settings.selection + 1));
for (const t of document.querySelectorAll('.tab')) t.addEventListener('click', () => {
  const fancy = t.dataset.fancy === '1';
  if (GARAGE[settings.selection].fancy !== fancy) select(fancy ? 2 : 0);
});
for (const b of document.querySelectorAll('.mode')) b.addEventListener('click', () => { settings.mode = b.dataset.mode; store.set('mode', settings.mode); renderMenu(); });
for (const el of document.querySelectorAll('.assists')) el.addEventListener('click', () => cycle('assist', Object.keys(ASSISTS)));
for (const el of document.querySelectorAll('.weather')) el.addEventListener('click', () => cycle('weather', Object.keys(WEATHER_MODES)));
for (const el of document.querySelectorAll('.radio')) el.addEventListener('click', nextSong);
for (const el of document.querySelectorAll('.mute')) el.addEventListener('click', toggleMute);
for (const el of document.querySelectorAll('.quality')) el.addEventListener('click', toggleQuality);
for (const el of document.querySelectorAll('.fps-toggle')) el.addEventListener('click', () => { settings.showFPS = !settings.showFPS; store.set('fps', settings.showFPS); renderToggles(); });
$('h-recover').addEventListener('click', () => { if (phase === 'racing') recover(); });
$('h-pause').addEventListener('click', togglePause);
$('p-go').addEventListener('click', () => (phase === 'paused' ? togglePause() : startRace()));
$('p-restart').addEventListener('click', startRace);
$('p-menu').addEventListener('click', () => {
  removeSession();
  smoke.clear();
  setPhase('menu');
});
document.addEventListener('visibilitychange', () => {
  pageActive = !document.hidden;
  if (document.hidden && (phase === 'racing' || phase === 'countdown')) togglePause();
  configureAudio();
});

// Render each car once into a small thumbnail (the web equivalent of SCNView.snapshot()).
function snapshotThumbnails() {
  const w = 320, h = 180;
  const old = new THREE.Vector2(); renderer.getSize(old);
  const ratio = renderer.getPixelRatio();
  renderer.setPixelRatio(1);
  renderer.setSize(w, h, false);
  frameGarage(w, h); garageCam.clearViewOffset(); garageCam.updateProjectionMatrix();
  const cards = document.querySelectorAll('.card .thumb');
  displays.forEach((d, i) => {
    for (const x of displays) x.chassis.visible = x === d;
    d.apply({ x: 0, y: 0, z: 0, yaw: 0.55, pitch: 0, bodyPitch: 0, bodyRoll: 0, heave: 0, steer: 0.2, spin: [0, 0, 0, 0] });
    garage.background = null;
    renderer.setClearColor(0x000000, 0);
    renderer.render(garage, garageCam);
    const c = document.createElement('canvas'); c.width = w; c.height = h;
    c.getContext('2d').drawImage(renderer.domElement, 0, 0, w, h);
    cards[i].style.backgroundImage = `url(${c.toDataURL('image/png')})`;
  });
  renderer.setPixelRatio(ratio);
  renderer.setSize(old.x, old.y, false);
  resize();
}

// ---------- boot ----------
// Hosts that cannot serve .hdr can ship it as base64 text (APEX_SKY_B64).
async function loadSky() {
  const loader = new HDRLoader();
  if (!globalThis.APEX_SKY_B64) return loader.loadAsync('assets/Ridge.hdr');
  const text = (await (await fetch(globalThis.APEX_SKY_B64)).text()).trim();
  const bytes = Uint8Array.from(atob(text), (c) => c.charCodeAt(0));
  const d = loader.parse(bytes.buffer);
  const tex = new THREE.DataTexture(d.data, d.width, d.height, THREE.RGBAFormat, d.type);
  tex.colorSpace = THREE.LinearSRGBColorSpace;
  tex.minFilter = tex.magFilter = THREE.LinearFilter;
  tex.generateMipmaps = false;
  tex.flipY = true;
  tex.needsUpdate = true;
  return tex;
}

async function boot() {
  buildCards();
  renderer.setClearColor(0x000000, 0);
  resize();
  const pmrem = new THREE.PMREMGenerator(renderer);
  ui.loadText.textContent = 'Loading sky';
  try {
    const hdr = await loadSky();
    hdr.mapping = THREE.EquirectangularReflectionMapping;
    envTexture = pmrem.fromEquirectangular(hdr).texture;
    scene.environment = envTexture;
    scene.background = hdr;
    garage.environment = envTexture;
  } catch (e) { console.warn('HDR failed, using flat sky', e); }
  ui.loadText.textContent = 'Building circuit';
  await new Promise((r) => setTimeout(r, 0));
  track.build(scene, { asphalt: asphaltTexture(renderer), quality: settings.reduced ? 0.45 : 1 });
  weather = new Weather(scene, { sun, hemi, road: track.roadMaterial, quality: settings.reduced ? 0.4 : 1 });
  updateSun.last = undefined;
  ui.loadText.textContent = 'Rolling cars out of the garage';
  await preloadCars(GARAGE);
  for (const spec of GARAGE) {
    const d = await buildCar(spec, { shadows: false });
    garage.add(d.chassis);
    displays.push(d);
  }
  snapshotThumbnails();
  // Compile track shaders now to avoid a hitch on the first race frame.
  updateSun(track.path[0], 0);
  renderer.compile(scene, camera);
  ui.loading.hidden = true;
  // ?debug exposes the game objects to the console.
  if (new URLSearchParams(location.search).has('debug')) globalThis.apex = { THREE, scene, camera, renderer, weather, track, get session() { return session; }, get composer() { return composer; },
    // Fast-forward the race by `seconds` of simulation (for testing).
    advance(seconds) { for (let i = 0; i < seconds / STEP && session && (phase === 'racing' || phase === 'countdown'); i++) { physicsStep(); if (session) weather.update(STEP, camera, vel, true); } },
  };
  setPhase('menu');
  requestAnimationFrame(frame);
}

boot().catch((e) => {
  console.error(e);
  ui.loadText.textContent = 'Could not start: ' + (e?.message || e) + '. WebGL 2 is required.';
});
