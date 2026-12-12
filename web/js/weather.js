// Weather: drifting clouds, rain that builds and clears, a road that gets
// wet (darker, glossy, less grip) and dries slowly, fog and light that follow
// the cloud cover, and lightning in storms.
import * as THREE from 'three';
import { clamp } from './dynamics.js';

export const WEATHER_MODES = {
  dynamic: 'CHANGING',
  clear: 'CLEAR',
  rain: 'RAIN',
  storm: 'STORM',
};

const lerp = (a, b, t) => a + (b - a) * t;

export class Weather {
  constructor(scene, { sun, hemi, road, quality = 1 }) {
    this.scene = scene; this.sun = sun; this.hemi = hemi; this.road = road;
    this.cloud = 0.2; this.rain = 0; this.wet = 0; this.flash = 0; this.time = 0;
    this.target = { cloud: 0.2, rain: 0 };
    this.events = [];
    this.thunder = [];
    // Base light levels from the time-of-day model (main.js updates them).
    this.base = { sun: sun.intensity, hemi: hemi.intensity, env: scene.environmentIntensity, bg: 1, fog: scene.fog.color.clone() };
    this.roadColor = road.color.clone();

    // Cloud dome: procedural clouds drawn over the HDR sky.
    this.dome = new THREE.Mesh(new THREE.SphereGeometry(900, 48, 24), new THREE.ShaderMaterial({
      side: THREE.BackSide, transparent: true, depthWrite: false, fog: false,
      uniforms: { time: { value: 0 }, cover: { value: 0.2 }, dark: { value: 0 }, flash: { value: 0 } },
      vertexShader: 'varying vec3 vDir; void main(){ vDir = normalize(position); gl_Position = projectionMatrix * modelViewMatrix * vec4(position,1.0); }',
      fragmentShader: `
        varying vec3 vDir; uniform float time, cover, dark, flash;
        float h(vec2 p){ return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
        float n(vec2 p){ vec2 i = floor(p), f = fract(p); vec2 u = f*f*(3.0-2.0*f);
          return mix(mix(h(i), h(i+vec2(1,0)), u.x), mix(h(i+vec2(0,1)), h(i+vec2(1,1)), u.x), u.y); }
        float fbm(vec2 p){ float s = 0.0, a = 0.5; for (int i = 0; i < 5; i++){ s += a * n(p); p *= 2.07; a *= 0.5; } return s; }
        void main(){
          float up = vDir.y;
          if (up < -0.05) discard;
          vec2 p = vDir.xz / max(0.12, up + 0.18) * 1.6 + vec2(time * 0.012, time * 0.004);
          float c = fbm(p);
          float edge = 1.0 - cover;
          float body = smoothstep(edge - 0.08, edge + 0.22, c);
          float overcast = smoothstep(0.55, 1.0, cover);
          float a = clamp(body + overcast * 0.85, 0.0, 1.0) * smoothstep(-0.05, 0.12, up);
          vec3 lit = mix(vec3(0.97, 0.98, 1.0), vec3(0.62, 0.66, 0.70), dark);
          vec3 shade = mix(vec3(0.72, 0.76, 0.82), vec3(0.28, 0.31, 0.35), dark);
          vec3 col = mix(lit, shade, smoothstep(0.35, 0.95, c) * 0.8 + overcast * 0.3);
          col += flash * vec3(0.85, 0.88, 1.0);
          gl_FragColor = vec4(col, a);
        }`,
    }));
    this.dome.renderOrder = -1;
    this.dome.frustumCulled = false;
    scene.add(this.dome);

    // Rain streaks: each drop is a short line whose position wraps inside a box
    // around the camera on the GPU (no per-frame CPU updates).
    const count = Math.round(9000 * quality);
    const seed = new Float32Array(count * 2 * 3), end = new Float32Array(count * 2);
    for (let i = 0; i < count; i++) {
      const s = [Math.random(), Math.random(), Math.random()];
      for (let e = 0; e < 2; e++) { seed.set(s, (i * 2 + e) * 3); end[i * 2 + e] = e; }
    }
    const g = new THREE.BufferGeometry();
    g.setAttribute('position', new THREE.BufferAttribute(new Float32Array(count * 2 * 3), 3));
    g.setAttribute('seed', new THREE.BufferAttribute(seed, 3));
    g.setAttribute('end', new THREE.BufferAttribute(end, 1));
    this.drops = new THREE.LineSegments(g, new THREE.ShaderMaterial({
      transparent: true, depthWrite: false,
      uniforms: { time: { value: 0 }, cam: { value: new THREE.Vector3() }, amount: { value: 0 }, wind: { value: new THREE.Vector2(2, 1) }, vel: { value: new THREE.Vector3() } },
      vertexShader: `
        attribute vec3 seed; attribute float end;
        uniform float time, amount; uniform vec3 cam, vel; uniform vec2 wind;
        varying float vA;
        void main(){
          vec3 box = vec3(56.0, 26.0, 56.0);
          float fall = 19.0 + seed.y * 6.0;
          vec3 p = seed * box + vec3(wind.x, -fall, wind.y) * time;
          p = mod(p - cam + box * 0.5, box) + cam - box * 0.5;
          // Streak direction: fall plus the camera's own motion (motion blur).
          vec3 dir = normalize(vec3(wind.x, -fall, wind.y) - vel * 0.6);
          p -= dir * end * (0.55 + length(vel) * 0.012);
          vA = step(seed.z, amount) * (1.0 - end * 0.7);
          gl_Position = projectionMatrix * viewMatrix * vec4(p, 1.0);
        }`,
      fragmentShader: 'varying float vA; void main(){ if (vA < 0.01) discard; gl_FragColor = vec4(0.78, 0.83, 0.9, 0.32 * vA); }',
    }));
    this.drops.frustumCulled = false;
    scene.add(this.drops);
  }

  // Pick the starting conditions and, for changing weather, a schedule.
  reset(mode) {
    this.mode = mode;
    this.time = 0;
    this.events = [];
    const r = Math.random;
    if (mode === 'clear') { this.cloud = 0.18; this.rain = 0; this.wet = 0; this.target = { cloud: 0.25, rain: 0 }; }
    else if (mode === 'rain') { this.cloud = 0.85; this.rain = 0.55; this.wet = 0.8; this.target = { cloud: 0.88, rain: 0.6 }; }
    else if (mode === 'storm') { this.cloud = 1; this.rain = 0.95; this.wet = 1; this.target = { cloud: 1, rain: 1 }; }
    else {
      // Dry start, clouds build, a shower (sometimes a storm), then it clears.
      this.cloud = 0.25 + r() * 0.2; this.rain = 0; this.wet = 0;
      this.target = { cloud: this.cloud, rain: 0 };
      const t0 = 25 + r() * 25, heavy = r() < 0.4;
      this.events = [
        [t0, { cloud: 0.7, rain: 0 }],
        [t0 + 25, { cloud: 0.9, rain: heavy ? 0.6 : 0.4 }],
        [t0 + 60, { cloud: heavy ? 1 : 0.9, rain: heavy ? 1 : 0.65 }],
        [t0 + 150 + r() * 40, { cloud: 0.6, rain: 0.1 }],
        [t0 + 190 + r() * 40, { cloud: 0.35, rain: 0 }],
      ];
    }
  }

  get label() {
    if (this.rain > 0.8) return 'STORM';
    if (this.rain > 0.35) return 'HEAVY RAIN';
    if (this.rain > 0.05) return 'LIGHT RAIN';
    if (this.wet > 0.25) return 'DRYING';
    if (this.cloud > 0.6) return 'OVERCAST';
    if (this.cloud > 0.35) return 'CLOUDY';
    return 'CLEAR';
  }

  // Returns grip multiplier for the cars (1 dry).
  update(dt, camera, vel, live) {
    this.time += dt;
    while (this.events.length && this.events[0][0] <= this.time) this.target = this.events.shift()[1];
    this.cloud += clamp(this.target.cloud - this.cloud, -dt / 20, dt / 20);
    this.rain += clamp(this.target.rain - this.rain, -dt / 14, dt / 14);
    // The track soaks quickly in rain and dries slowly afterwards.
    const soak = this.rain > 0.03 ? dt * (0.02 + this.rain * 0.05) : -dt * (0.009 + (1 - this.cloud) * 0.01);
    this.wet = clamp(this.wet + soak);

    // Lightning in heavy rain.
    this.flash = Math.max(0, this.flash - dt * 5);
    if (live && this.rain > 0.8 && Math.random() < dt * 0.06) {
      this.flash = 1;
      this.thunder.push(0.6 + Math.random() * 2.5);
    }
    for (let i = 0; i < this.thunder.length; i++) this.thunder[i] -= dt;

    const c = this.cloud, w = this.wet;
    const dome = this.dome.material.uniforms;
    dome.time.value = this.time; dome.cover.value = c; dome.dark.value = clamp((c - 0.5) * 2) * 0.8 + this.rain * 0.2; dome.flash.value = this.flash * 0.5;
    this.dome.position.copy(camera.position);
    const rainU = this.drops.material.uniforms;
    rainU.time.value = this.time; rainU.cam.value.copy(camera.position); rainU.amount.value = this.rain; rainU.vel.value.copy(vel);
    this.drops.visible = this.rain > 0.01;

    // Light levels are derived from the sun's base values every frame.
    const base = this.base;
    const dim = clamp((c - 0.35) / 0.65);
    this.dim = dim;
    this.sun.intensity = base.sun * (1 - 0.82 * dim);
    if (this.sun.shadow.intensity !== undefined) this.sun.shadow.intensity = 1 - 0.75 * dim;
    this.hemi.intensity = base.hemi * (1 - 0.2 * dim) + this.flash * 2.4;
    this.scene.environmentIntensity = base.env * (1 - 0.45 * dim);
    this.scene.backgroundIntensity = base.bg * (1 - 0.55 * dim);
    const fog = this.scene.fog;
    fog.near = lerp(140, 18, this.rain * 0.85 + dim * 0.1);
    fog.far = lerp(820, 230, this.rain * 0.8 + dim * 0.15);
    fog.color.copy(base.fog).lerp(new THREE.Color(0.47, 0.5, 0.54), dim * 0.85);
    // Wet asphalt: darker, glossy, reflecting the sky.
    const r = this.road;
    r.roughness = lerp(0.9, 0.16, w);
    r.color.copy(this.roadColor).multiplyScalar(lerp(1, 0.55, w));
    r.envMapIntensity = lerp(1, 2.6, w);
    return 1 - 0.3 * w;
  }

  // Thunder whose delay has run out this frame (for the audio).
  takeThunder() {
    const due = this.thunder.filter((t) => t <= 0).length;
    this.thunder = this.thunder.filter((t) => t > 0);
    return due;
  }
}
