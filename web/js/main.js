import * as THREE from 'three';
import { HDRLoader } from 'three/addons/loaders/HDRLoader.js';
import { EffectComposer } from 'three/addons/postprocessing/EffectComposer.js';
import { RenderPass } from 'three/addons/postprocessing/RenderPass.js';
import { UnrealBloomPass } from 'three/addons/postprocessing/UnrealBloomPass.js';
import { ShaderPass } from 'three/addons/postprocessing/ShaderPass.js';
import { OutputPass } from 'three/addons/postprocessing/OutputPass.js';
import { GARAGE, Timing, clockText, clamp, blend, RIDE_HEIGHT } from './dynamics.js';
import { Track, asphaltTexture } from './track.js';
import { Vehicle, STEP } from './vehicle.js';
import { buildCar, preloadCars, Smoke } from './cars.js';
import { RaceAudio, Radio, TRACKS } from './audio.js';

// ---------- persistence (never required: private windows can block it) ----------
const store = {
  get(k, d) { try { const v = localStorage.getItem('ridge.' + k); return v === null ? d : JSON.parse(v); } catch { return d; } },
  set(k, v) { try { localStorage.setItem('ridge.' + k, JSON.stringify(v)); } catch { /* ignore */ } },
};
const touchDevice = matchMedia('(pointer: coarse)').matches;
const settings = {
  reduced: store.get('eco', touchDevice && (navigator.hardwareConcurrency || 8) <= 4),
  muted: store.get('muted', false),
  showFPS: store.get('fps', false),
  selection: clamp(store.get('car', 0), 0, GARAGE.length - 1),
  song: globalThis.APEX_NO_RADIO ? -1 : store.get('radio', 0),
  best: store.get('best3', 0),
};

const $ = (id) => document.getElementById(id);
const ui = {
  loading: $('loading'), loadText: $('load-text'), menu: $('menu'), hud: $('hud'), panel: $('panel'),
};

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
scene.fog = new THREE.Fog(SKY.clone(), 105, 245);
scene.environmentIntensity = 0.64;

// Near/far chosen for depth precision: 0.4 m near keeps 24-bit depth stable
// for the 7-32 mm decal heights; polygonOffset handles the rest.
const camera = new THREE.PerspectiveCamera(62, 1, 0.4, 600);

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
garageCam.position.set(-5.1, 1.41 + RIDE_HEIGHT, 4.72);
garageCam.lookAt(0, RIDE_HEIGHT - 0.04, 0.3);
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
let envTexture = null;
const smoke = new Smoke(scene);

function updateSun(p, time) {
  // Same fix as iOS: hold the direction in 0.25 s steps and snap the shadow
  // focus to whole shadow-map texels so shadow edges don't crawl at speed.
  const held = Math.floor(time * 4) / 4;
  const phase = held * 0.015;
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
  sun.intensity = 3.2 * (1360 - 450 * k) / 1360;
  scene.environmentIntensity = 0.64 - 0.27 * k;
  scene.backgroundIntensity = 0.94 - 0.35 * k;
  scene.fog.color.setRGB(0.59 + 0.33 * k, 0.78 - 0.16 * k, 0.91 - 0.38 * k);
  hemi.intensity = 0.55 - 0.15 * k;
}

// Smoothed chase camera (port of ChaseCamera). Follows the interpolated pose,
// lerps position per axis and yaw along the shortest arc. Never copies the
// car transform directly, so suspension and roll never shake the view.
const chase = {
  focus: new THREE.Vector3(), yaw: 0, distance: 6.8, ready: false, fov: 62,
  reset() { this.ready = false; },
  follow(p, yaw, speed, dt) {
    if (!this.ready) { this.focus.copy(p); this.yaw = yaw; this.ready = true; }
    const err = Math.atan2(Math.sin(yaw - this.yaw), Math.cos(yaw - this.yaw));
    this.yaw += err * blend(8, dt);
    this.distance += (6.8 + speed * 0.012 - this.distance) * blend(4, dt);
    const kxz = blend(27, dt), ky = blend(7, dt);
    this.focus.x += (p.x - this.focus.x) * kxz;
    this.focus.y += (p.y - this.focus.y) * ky;
    this.focus.z += (p.z - this.focus.z) * kxz;
    const hx = Math.sin(this.yaw), hz = Math.cos(this.yaw);
    camera.position.set(this.focus.x - hx * this.distance, this.focus.y + 2.62, this.focus.z - hz * this.distance);
    camera.lookAt(this.focus.x + hx * 4, this.focus.y + 0.5, this.focus.z + hz * 4);
    // A slightly wider lens at speed sells velocity without moving the camera.
    const fov = 62 + clamp((speed - 10) / 60) * 8;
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
let session = null;       // { car, vehicle, timing, countdown, ... }
let daylight = 0;
let pageActive = true;

function configureAudio() {
  const playing = phase === 'racing' || phase === 'countdown';
  radio.configure(settings.song, !settings.muted, pageActive && phase !== 'paused' && phase !== 'loading');
  if (!settings.muted && pageActive && playing) audio.start(); else audio.stop();
}

async function startRace() {
  audio.ensure();
  store.set('car', settings.selection);
  if (session) { scene.remove(session.car.chassis, session.car.blob); }
  const spec = GARAGE[settings.selection];
  const car = await buildCar(spec, { shadows: !settings.reduced });
  scene.add(car.chassis, car.blob);
  const vehicle = new Vehicle(spec, track);
  session = { car, vehicle, timing: new Timing(), countdown: 3, finished: false, wrongWay: false, offRoad: false, acc: 0, impact: 0, lastHit: -1, clock: 0 };
  smoke.clear();
  daylight = 0; updateSun.last = undefined;
  recover(false);
  setPhase('countdown');
  if (touchDevice) document.documentElement.requestFullscreen?.().catch(() => {});
}

function recover(penalty = true) {
  const s = session;
  const i = s.timing.previous;
  s.vehicle.reset(i);
  chase.reset();
  const pose = s.vehicle.pose(1);
  chase.follow(new THREE.Vector3(pose.x, pose.y + RIDE_HEIGHT, pose.z), pose.yaw, 0, 0);
  s.offRoad = false; s.wrongWay = false;
  if (penalty && s.countdown <= 0) s.timing.elapsed += 2;
}

// ---------- input ----------
const held = new Set();
const keyMap = { ArrowLeft: 'left', KeyA: 'left', ArrowRight: 'right', KeyD: 'right', ArrowUp: 'gas', KeyW: 'gas', ArrowDown: 'brake', KeyS: 'brake', Space: 'drift', ShiftLeft: 'drift' };
window.addEventListener('keydown', (e) => {
  if (keyMap[e.code]) { held.add(keyMap[e.code]); if (phase === 'racing' || phase === 'countdown') e.preventDefault(); }
  if (e.repeat) return;
  if (e.code === 'Escape' || e.code === 'KeyP') togglePause();
  else if (e.code === 'KeyR' && phase === 'racing') recover();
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

let padStart = false;
function readControls() {
  const c = { steer: 0, gas: 0, brake: 0, drift: false };
  const pad = [...(navigator.getGamepads?.() || [])].find((p) => p && p.connected);
  const axis = pad ? pad.axes[0] || 0 : 0;
  c.steer = held.has('left') ? 1 : held.has('right') ? -1 : (Math.abs(axis) > 0.09 ? -axis : 0);
  c.gas = held.has('gas') ? 1 : (pad?.buttons[7]?.value || 0);
  c.brake = held.has('brake') ? 1 : (pad?.buttons[6]?.value || 0);
  c.drift = held.has('drift') || !!pad?.buttons[0]?.pressed;
  if (c.brake > 0.1) c.gas = 0;
  const start = !!pad?.buttons[9]?.pressed;
  if (start && !padStart) { if (phase === 'menu' || phase === 'finished') startRace(); else togglePause(); }
  padStart = start;
  return c;
}

// ---------- simulation ----------
const tmp = new THREE.Vector3();
function physicsStep() {
  const s = session, v = s.vehicle;
  let input = { steer: 0, gas: 0, brake: 1, drift: false };
  if (s.countdown > 0) {
    s.countdown -= STEP;
    if (s.countdown <= 0) { s.timing.elapsed = -s.countdown; setPhase('racing'); }
  } else {
    s.timing.elapsed += STEP;
    input = s.controls;
  }
  v.step(input, STEP);
  const q = v.q;
  if (q.distance2 > 225) { recover(); return; }
  s.offRoad = v.grass;
  // No reverse gear (as on iOS): a car pinned nose-first against the barrier
  // needs Recover. Count how long the throttle has been held without motion.
  s.stuck = s.countdown <= 0 && v.speed < 1 && input.gas > 0.5 ? (s.stuck || 0) + STEP : 0;
  const t = track.tangents[q.index];
  s.wrongWay = v.vx * t.x + v.vz * t.z < -3;
  if (s.countdown <= 0) {
    s.finished = s.timing.visit(q.index, track.count);
    s.fraction = s.finished ? 1 : track.distances[Math.max(0, s.timing.progress)] / track.length;
  }
  if (v.impact > 0) { if (s.clock - s.lastHit > 0.35) { s.impact = Math.max(s.impact, v.impact); s.lastHit = s.clock; } v.impact = 0; }
  s.clock += STEP;
  if (s.finished) finish();
}

function finish() {
  const s = session;
  setPhase('finished');
  if (!settings.best || s.timing.total < settings.best) { settings.best = s.timing.total; store.set('best3', settings.best); s.record = true; }
  renderPanel();
}

// ---------- frame loop ----------
let last = performance.now();
let hudClock = 0;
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
    // Fixed-step accumulator: the vehicle is always simulated in 1/120 s
    // steps no matter the display rate, then interpolated for rendering.
    s.acc = Math.min(s.acc + dt, 0.25);
    while (s.acc >= STEP && (phase === 'racing' || phase === 'countdown')) { physicsStep(); s.acc -= STEP; }
    daylight += dt;
  } else readControls();
  const v = s.vehicle;
  const pose = v.pose(live ? s.acc / STEP : 1);
  s.car.apply(pose);
  s.car.setBrake(Math.max(v.dyn.brake, v.dyn.drift));
  tmp.set(pose.x, pose.y + RIDE_HEIGHT, pose.z);
  chase.follow(tmp, pose.yaw, v.speed, live ? dt : 0);
  updateSun(tmp, daylight);
  // Tire smoke behind the rear wheels.
  if (live) {
    const slide = v.slide;
    const rate = s.offRoad && v.speed > 3 ? 28 : 35 * slide;
    if (rate > 0.5) {
      const origins = s.car.hubs.slice(2).map((h) => h.hub.getWorldPosition(new THREE.Vector3()).add(new THREE.Vector3(0, -0.2, 0)));
      smoke.emit(rate, dt, origins, s.offRoad ? 0xe1bf8e : 0xffffff);
    }
  }
  smoke.update(live ? dt : 0);
  if (composer) {
    blurPass.uniforms.amount.value = clamp((v.speed - 18) / 60) * 0.05;
    blurPass.enabled = blurPass.uniforms.amount.value > 0.001;
    sun.castShadow = true;
    composer.render(dt);
  } else {
    sun.castShadow = false;
    renderer.render(scene, camera);
  }
  hudClock += dt;
  if (hudClock >= 1 / 24 || !live) {
    hudClock = 0;
    renderHUD();
    audio.mix(v.dyn.rpm, v.slide, s.impact);
    s.impact = 0;
  }
}

let turntable = 0.6;
function drawGarage(dt) {
  turntable += dt * 0.35;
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
  if (p !== 'racing') {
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
  metric('m-speed', car.limit / 90);
  metric('m-accel', car.torque / car.kg * 2);
  metric('m-handling', car.grip * car.lock / 0.81);
  for (const t of document.querySelectorAll('.tab')) t.classList.toggle('on', (t.dataset.fancy === '1') === car.fancy);
  for (const [i, el] of [...document.querySelectorAll('.card')].entries()) el.classList.toggle('on', i === settings.selection);
  $('best').textContent = settings.best > 0 ? 'BEST  ' + clockText(settings.best) : 'TIME TRIAL  •  1.007 KM';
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
  const s = session, v = s.vehicle;
  $('h-lap').textContent = `LAP ${s.timing.lap}/3`;
  $('h-time').textContent = clockText(Math.max(0, s.timing.elapsed));
  $('h-pct').textContent = `P1/1  •  ${Math.round((s.fraction || 0) * 100)}%`;
  $('h-bar').style.setProperty('--v', s.fraction || 0);
  $('h-speed').textContent = Math.round(v.speed * 3.6);
  $('h-gear').textContent = `KM/H   G${v.dyn.gear}`;
  const rpm = Math.min(1, v.dyn.rpm / 7900);
  $('h-rpm').style.setProperty('--v', rpm);
  $('h-rpm').classList.toggle('red', v.dyn.rpm > 6900);
  const warn = s.stuck > 1.5 ? (touchDevice ? 'STUCK: TAP ↺ TO RECOVER' : 'STUCK: PRESS R TO RECOVER')
    : s.wrongWay ? 'WRONG WAY' : s.offRoad ? 'LOW GRIP' : '';
  $('h-warn').textContent = warn; $('h-warn').hidden = !warn;
  $('h-fps').hidden = !settings.showFPS; $('h-fps').textContent = `${budget.fps} FPS`;
  const cd = $('h-count');
  if (phase === 'countdown') { cd.textContent = String(Math.max(1, Math.ceil(s.countdown))); cd.hidden = false; }
  else if (s.timing.lap === 1 && s.timing.elapsed < 0.8) { cd.textContent = 'GO'; cd.hidden = false; }
  else cd.hidden = true;
  $('h-recover').disabled = phase === 'countdown';
}

function renderPanel() {
  const finished = phase === 'finished', s = session;
  $('p-title').textContent = finished ? 'FINISH' : 'PAUSED';
  $('p-total').hidden = !finished;
  $('p-splits').innerHTML = '';
  if (finished && s) {
    $('p-total').textContent = clockText(s.timing.total) + (s.record ? '  •  NEW BEST' : '');
    s.timing.splits.forEach((t, i) => { const li = document.createElement('li'); li.textContent = `LAP 0${i + 1}      ${clockText(t)}`; $('p-splits').appendChild(li); });
  }
  $('p-info').hidden = finished;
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
for (const el of document.querySelectorAll('.radio')) el.addEventListener('click', nextSong);
for (const el of document.querySelectorAll('.mute')) el.addEventListener('click', toggleMute);
for (const el of document.querySelectorAll('.quality')) el.addEventListener('click', toggleQuality);
for (const el of document.querySelectorAll('.fps-toggle')) el.addEventListener('click', () => { settings.showFPS = !settings.showFPS; store.set('fps', settings.showFPS); renderToggles(); });
$('h-recover').addEventListener('click', () => { if (phase === 'racing') recover(); });
$('h-pause').addEventListener('click', togglePause);
$('p-go').addEventListener('click', () => (phase === 'paused' ? togglePause() : startRace()));
$('p-restart').addEventListener('click', startRace);
$('p-menu').addEventListener('click', () => {
  if (session) { scene.remove(session.car.chassis, session.car.blob); session = null; }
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
  track.build(scene, { asphalt: asphaltTexture(renderer) });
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
  setPhase('menu');
  requestAnimationFrame(frame);
}

boot().catch((e) => {
  console.error(e);
  ui.loadText.textContent = 'Could not start: ' + (e?.message || e) + '. WebGL 2 is required.';
});
