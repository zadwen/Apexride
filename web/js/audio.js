// Race audio (Web Audio), all synthesised at start-up, no samples needed.
// Engines: each car has its own layout. Exhaust pulses (damped pipe resonances
// plus a noise burst) are written into seamless loops recorded at three
// reference rpms, on and off throttle. At runtime the loops are pitched by
// rpm/refRpm and crossfaded, the way sample-based racing games do it.

export const TRACKS = [['Overcrest', 'Overcrest'], ['SaltLight', 'Salt Light'], ['NightSector', 'Night Sector']];

// Firing pattern per engine cycle (fractions of 720 deg) and character.
const ENGINES = {
  velocita: { name: 'V8', fire: [0, 0.115, 0.25, 0.365, 0.5, 0.615, 0.75, 0.865], amp: [1, 0.75, 0.92, 0.7, 1, 0.78, 0.9, 0.72], pipe: 118, body: 520, grit: 0.55, whine: 0 },
  strada:   { name: 'I6', fire: [0, 1, 2, 3, 4, 5].map((k) => k / 6), amp: [1, 0.93, 0.97, 0.94, 1, 0.92], pipe: 165, body: 760, grit: 0.4, whine: 0.05 },
  solara:   { name: 'V10', fire: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9].map((k) => k / 10 + (k % 2) * 0.012), amp: [1, 0.86, 0.95, 0.83, 1, 0.88, 0.94, 0.85, 0.97, 0.84], pipe: 205, body: 980, grit: 0.45, whine: 0.08 },
  vanta:    { name: 'V12', fire: [...Array(12).keys()].map((k) => k / 12), amp: Array(12).fill(1).map((_, k) => 0.9 + 0.1 * Math.cos(k)), pipe: 240, body: 1250, grit: 0.35, whine: 0.22 },
};
const REFS = [1600, 4200, 7200];

function noiseBuffer(ctx, seconds, color = 'white') {
  const n = Math.floor(ctx.sampleRate * seconds), b = ctx.createBuffer(1, n, ctx.sampleRate), d = b.getChannelData(0);
  let last = 0;
  for (let i = 0; i < n; i++) {
    const w = Math.random() * 2 - 1;
    if (color === 'brown') { last = (last + 0.02 * w) / 1.02; d[i] = last * 3.5; } else d[i] = w;
  }
  return b;
}

// One seamless loop of exhaust pulses at a reference rpm.
function engineLoop(ctx, eng, rpm, load) {
  const rate = ctx.sampleRate;
  const cycle = 120 / rpm;                 // seconds per 720 deg
  const cycles = Math.max(6, Math.round(0.9 / cycle));
  const n = Math.round(cycles * cycle * rate);
  const b = ctx.createBuffer(1, n, rate), d = b.getChannelData(0);
  const hi = rpm / 7200;
  const len = Math.round(rate * 0.035);
  const f1 = eng.pipe * (0.92 + 0.15 * hi), f2 = eng.body * (0.9 + 0.3 * hi), f3 = 2900 + 900 * hi;
  const t1 = 0.006 + 0.004 * (1 - hi), t2 = 0.0028, t3 = 0.0011;
  const level = load ? 1 : 0.42;
  let seed = 12345;
  const rnd = () => { seed = (seed * 1103515245 + 12345) & 0x7fffffff; return seed / 0x7fffffff; };
  // Four pulse variants (phase and noise differ); each firing stamps one.
  const variants = [0, 1, 2, 3].map(() => {
    const ph = rnd() * 6.28, p = new Float32Array(len);
    for (let i = 0; i < len; i++) {
      const t = i / rate;
      p[i] = Math.exp(-t / t1) * Math.sin(6.283 * f1 * t + ph)
        + (load ? 0.55 : 0.25) * Math.exp(-t / t2) * Math.sin(6.283 * f2 * t)
        + (load ? eng.grit : eng.grit * 0.4) * Math.exp(-t / t3) * (rnd() * 2 - 1)
        + 0.18 * Math.exp(-t / t3) * Math.sin(6.283 * f3 * t);
    }
    return p;
  });
  for (let c = 0; c < cycles; c++) {
    eng.fire.forEach((f, k) => {
      const start = Math.round((c + f) * cycle * rate + (rnd() - 0.5) * 0.0006 * rate);
      const a = eng.amp[k] * level * (0.86 + 0.28 * rnd());
      const p = variants[Math.floor(rnd() * 4)];
      for (let i = 0; i < len; i++) d[(start + i) % n] += a * p[i];
    });
  }
  // Normalise and soft-clip for grit.
  let peak = 0;
  for (let i = 0; i < n; i++) peak = Math.max(peak, Math.abs(d[i]));
  const g = 1 / (peak || 1);
  for (let i = 0; i < n; i++) d[i] = Math.tanh(d[i] * g * (load ? 1.6 : 1.1)) * 0.8;
  return b;
}

const bankCache = new Map();
function engineBank(ctx, id) {
  if (bankCache.has(id)) return bankCache.get(id);
  const eng = ENGINES[id] || ENGINES.velocita;
  const bank = { eng, on: REFS.map((r) => engineLoop(ctx, eng, r, true)), off: REFS.map((r) => engineLoop(ctx, eng, r, false)) };
  bankCache.set(id, bank);
  return bank;
}

// A playing engine: 3 rpm layers x on/off throttle, a tone filter, optional
// turbo whine. `out` is a gain or panner chain supplied by the caller.
class EngineVoice {
  constructor(ctx, id, out) {
    this.ctx = ctx;
    const bank = engineBank(ctx, id);
    this.eng = bank.eng;
    this.filter = ctx.createBiquadFilter(); this.filter.type = 'lowpass'; this.filter.frequency.value = 2400; this.filter.Q.value = 0.7;
    this.gain = ctx.createGain(); this.gain.gain.value = 0;
    this.filter.connect(this.gain).connect(out);
    this.layers = [];
    for (const [key, list] of [['on', bank.on], ['off', bank.off]]) {
      list.forEach((buf, k) => {
        const src = ctx.createBufferSource(); src.buffer = buf; src.loop = true;
        const g = ctx.createGain(); g.gain.value = 0;
        src.connect(g).connect(this.filter);
        src.start(0, Math.random() * buf.duration);
        this.layers.push({ src, g, ref: REFS[k], on: key === 'on' });
      });
    }
    if (this.eng.whine > 0) {
      this.whine = ctx.createOscillator(); this.whine.type = 'sawtooth';
      const bp = ctx.createBiquadFilter(); bp.type = 'bandpass'; bp.Q.value = 9;
      this.whineGain = ctx.createGain(); this.whineGain.gain.value = 0;
      this.whine.connect(bp).connect(this.whineGain).connect(this.gain);
      this.whineBp = bp;
      this.whine.start();
    }
  }
  set(rpm, load, volume, t) {
    const k = 0.04;
    for (const L of this.layers) {
      L.src.playbackRate.setTargetAtTime(Math.max(0.3, rpm / L.ref), t, 0.02);
      // Equal-power crossfade between the neighbouring reference rpms.
      const x = Math.log(rpm / L.ref) / Math.log(REFS[1] / REFS[0]);
      const w = Math.cos(Math.min(1, Math.abs(x)) * Math.PI / 2) ** 2;
      const lw = L.on ? Math.sqrt(load) : Math.sqrt(1 - load);
      L.g.gain.setTargetAtTime(w * lw, t, k);
    }
    this.filter.frequency.setTargetAtTime(900 + rpm * 0.55 + load * 1800, t, 0.05);
    this.gain.gain.setTargetAtTime(volume, t, 0.05);
    if (this.whine) {
      const f = rpm * 0.42 * (1 + this.eng.whine);
      this.whine.frequency.setTargetAtTime(f, t, 0.03);
      this.whineBp.frequency.setTargetAtTime(f, t, 0.03);
      this.whineGain.gain.setTargetAtTime(this.eng.whine * 0.05 * load * Math.min(1, rpm / 5000), t, 0.05);
    }
  }
  stop() {
    for (const L of this.layers) { try { L.src.stop(); } catch { /* stopped */ } }
    try { this.whine?.stop(); } catch { /* stopped */ }
    this.gain.disconnect();
  }
}

export class RaceAudio {
  constructor() { this.ctx = null; this.running = false; this.rivals = new Map(); }

  ensure() {
    if (this.ctx) return;
    const AC = window.AudioContext || window.webkitAudioContext;
    if (!AC) return;
    const ctx = this.ctx = new AC();
    this.master = ctx.createGain(); this.master.gain.value = 0.9;
    const comp = ctx.createDynamicsCompressor();
    comp.threshold.value = -14; comp.ratio.value = 4;
    this.master.connect(comp).connect(ctx.destination);
    this.noise = noiseBuffer(ctx, 2);
    this.brown = noiseBuffer(ctx, 3, 'brown');
    // Impact: a short thump with a metallic edge.
    const hit = ctx.createBuffer(1, ctx.sampleRate * 0.5, ctx.sampleRate), hd = hit.getChannelData(0);
    for (let i = 0; i < hd.length; i++) { const t = i / ctx.sampleRate; hd[i] = Math.exp(-11 * t) * (Math.sin(6.283 * 70 * t) * 0.8 + (Math.random() * 2 - 1) * 0.5 * Math.exp(-30 * t) + Math.sin(6.283 * 1730 * t) * 0.12 * Math.exp(-20 * t)); }
    this.hitBuffer = hit;
  }

  loop(buffer, chain, gain = 0) {
    const src = this.ctx.createBufferSource(); src.buffer = buffer; src.loop = true;
    const g = this.ctx.createGain(); g.gain.value = gain;
    let node = src;
    for (const c of chain) { node.connect(c); node = c; }
    node.connect(g).connect(this.master);
    src.start(0, Math.random() * buffer.duration);
    return { src, g };
  }
  filter(type, f, q = 0.8) { const b = this.ctx.createBiquadFilter(); b.type = type; b.frequency.value = f; b.Q.value = q; return b; }

  start(carId) {
    this.ensure();
    if (!this.ctx) return;
    this.ctx.resume();
    if (this.running && this.carId === carId) return;
    this.stop();
    this.carId = carId;
    this.engineOut = this.ctx.createGain(); this.engineOut.gain.value = 1; this.engineOut.connect(this.master);
    this.engine = new EngineVoice(this.ctx, carId, this.engineOut);
    // Tyre squeal: band-passed noise with a resonant edge; pitch follows load.
    this.squealBp = this.filter('bandpass', 1050, 6);
    this.squeal = this.loop(this.noise, [this.squealBp, this.filter('peaking', 1900, 3)]);
    this.scrub = this.loop(this.brown, [this.filter('lowpass', 500)]);         // gravel/grass rumble
    this.wind = this.loop(this.noise, [this.filter('lowpass', 700), this.filter('highpass', 120)]);
    this.rainHiss = this.loop(this.noise, [this.filter('highpass', 2600), this.filter('lowpass', 9000)]);
    this.rainBody = this.loop(this.brown, [this.filter('lowpass', 900)]);
    this.road = this.loop(this.brown, [this.filter('lowpass', 260)]);         // tyre roar
    this.nos = this.loop(this.noise, [this.filter('bandpass', 1400, 1.2)]);
    this.running = true;
    this.lastGear = null;
  }

  oneShot(buffer, gain, rate = 1, chain = []) {
    const s = this.ctx.createBufferSource(); s.buffer = buffer; s.playbackRate.value = rate;
    const g = this.ctx.createGain(); g.gain.value = gain;
    let node = s; for (const c of chain) { node.connect(c); node = c; } node.connect(g).connect(this.master);
    s.start();
  }

  // Exhaust crackle on lift-off: a few short noise pops.
  crackle(n = 4) {
    const t0 = this.ctx.currentTime;
    for (let i = 0; i < n; i++) {
      const s = this.ctx.createBufferSource(); s.buffer = this.noise;
      const bp = this.filter('bandpass', 400 + Math.random() * 900, 1.5);
      const g = this.ctx.createGain();
      const t = t0 + 0.03 + Math.random() * 0.45;
      g.gain.setValueAtTime(0, t); g.gain.linearRampToValueAtTime(0.35 + Math.random() * 0.3, t + 0.004); g.gain.exponentialRampToValueAtTime(0.001, t + 0.05 + Math.random() * 0.04);
      s.connect(bp).connect(g).connect(this.master);
      s.start(t, Math.random()); s.stop(t + 0.12);
    }
  }

  thunder(strength = 1) {
    const s = this.ctx.createBufferSource(); s.buffer = this.brown;
    const lp = this.filter('lowpass', 180 + Math.random() * 120);
    const g = this.ctx.createGain(), t = this.ctx.currentTime;
    g.gain.setValueAtTime(0, t); g.gain.linearRampToValueAtTime(0.9 * strength, t + 0.12);
    g.gain.exponentialRampToValueAtTime(0.4 * strength, t + 0.8); g.gain.exponentialRampToValueAtTime(0.001, t + 4.5);
    s.connect(lp).connect(g).connect(this.master);
    s.start(t, Math.random()); s.stop(t + 4.6);
  }

  // Called ~24 times a second with the player car state and environment.
  mix(st) {
    if (!this.running) return;
    const t = this.ctx.currentTime, d = st.dyn;
    const load = Math.max(d.gas, 0.08) * (d.shiftDelay > 0.06 ? 0.15 : 1);
    this.engine.set(d.rpm, Math.min(1, load + d.boost * 0.3), 0.34 + 0.14 * Math.min(1, d.rpm / 7500), t);
    // Lift-off crackles at high revs, and on upshifts.
    if (this.prevGas > 0.7 && d.gas < 0.2 && d.rpm > 5200 && Math.random() < 0.85) this.crackle(3 + Math.floor(Math.random() * 4));
    if (this.lastGear !== null && d.gear > this.lastGear && d.rpm > 4500) this.crackle(2);
    this.prevGas = d.gas; this.lastGear = d.gear;
    const v = st.speed;
    this.squeal.g.gain.setTargetAtTime(st.slide * (0.34 - 0.2 * st.wet) * (st.grass ? 0.2 : 1), t, 0.05);
    this.squealBp.frequency.setTargetAtTime(900 + st.slide * 500 + v * 3, t, 0.08);
    this.scrub.g.gain.setTargetAtTime(st.grass ? Math.min(0.6, v / 25) : 0, t, 0.08);
    this.wind.g.gain.setTargetAtTime(Math.min(0.32, (v / 70) ** 2 * 0.32), t, 0.1);
    this.road.g.gain.setTargetAtTime(Math.min(0.3, v / 90 * 0.3) * (1 + st.wet * 0.8), t, 0.1);
    this.rainHiss.g.gain.setTargetAtTime(st.rain * 0.16 + st.wet * Math.min(1, v / 30) * 0.1, t, 0.3);
    this.rainBody.g.gain.setTargetAtTime(st.rain * 0.22, t, 0.3);
    this.nos.g.gain.setTargetAtTime(d.boost > 0.3 && d.tank > 0 ? 0.22 : 0, t, 0.08);
    if (st.impact > 0) this.oneShot(this.hitBuffer, Math.min(1.3, 0.3 + st.impact * 0.09), 0.85 + Math.random() * 0.3);
    if (st.scrape > 0.5 && v > 4) this.squeal.g.gain.setTargetAtTime(0.2, t, 0.02);
    for (let i = 0; i < st.thunder; i++) this.thunder(0.6 + Math.random() * 0.5);
  }

  // Up to three nearby rivals, positioned in 3D around the listener.
  rivalsMix(list, listener) {
    if (!this.running) return;
    const ctx = this.ctx, t = ctx.currentTime, L = ctx.listener;
    if (L.positionX) {
      L.positionX.setTargetAtTime(listener.pos.x, t, 0.03); L.positionY.setTargetAtTime(listener.pos.y, t, 0.03); L.positionZ.setTargetAtTime(listener.pos.z, t, 0.03);
      L.forwardX.setTargetAtTime(listener.fwd.x, t, 0.03); L.forwardY.setTargetAtTime(listener.fwd.y, t, 0.03); L.forwardZ.setTargetAtTime(listener.fwd.z, t, 0.03);
      L.upX.value = 0; L.upY.value = 1; L.upZ.value = 0;
    } else L.setPosition?.(listener.pos.x, listener.pos.y, listener.pos.z);
    const keep = new Set(list.map((r) => r.key));
    for (const [key, voice] of this.rivals) if (!keep.has(key)) { voice.engine.stop(); voice.panner.disconnect(); this.rivals.delete(key); }
    for (const r of list) {
      let voice = this.rivals.get(r.key);
      if (!voice) {
        const panner = ctx.createPanner();
        Object.assign(panner, { panningModel: 'equalpower', distanceModel: 'inverse', refDistance: 6, maxDistance: 300, rolloffFactor: 1.3 });
        panner.connect(this.master);
        voice = { panner, engine: new EngineVoice(ctx, r.id, panner) };
        this.rivals.set(r.key, voice);
      }
      const p = voice.panner;
      if (p.positionX) { p.positionX.setTargetAtTime(r.pos.x, t, 0.03); p.positionY.setTargetAtTime(r.pos.y, t, 0.03); p.positionZ.setTargetAtTime(r.pos.z, t, 0.03); }
      else p.setPosition(r.pos.x, r.pos.y, r.pos.z);
      voice.engine.set(r.rpm, r.gas, 0.42, t);
    }
  }

  stop() {
    if (!this.running) return;
    this.engine?.stop();
    for (const k of ['squeal', 'scrub', 'wind', 'rainHiss', 'rainBody', 'road', 'nos']) { try { this[k].src.stop(); } catch { /* stopped */ } }
    for (const [, v] of this.rivals) { v.engine.stop(); v.panner.disconnect(); }
    this.rivals.clear();
    this.engineOut?.disconnect();
    this.running = false;
  }
}

export class Radio {
  constructor() {
    this.player = null; this.index = 0; this.enabled = true; this.active = false;
    this.onTrack = null;
  }
  configure(id, enabled, active) {
    this.enabled = enabled; this.active = active;
    if (id !== this.index) { this.player?.pause(); this.player = null; this.index = id; }
    if (this.index < 0 || !enabled || !active) { this.player?.pause(); return; }
    if (!this.player) {
      const p = new Audio(`assets/audio/${TRACKS[this.index][0]}.m4a`);
      p.volume = 0.3;
      p.addEventListener('ended', () => {
        if (p !== this.player || !this.active || !this.enabled) return;
        const next = (this.index + 1) % TRACKS.length;
        this.configure(next, true, true);
        this.onTrack?.(next);
      });
      this.player = p;
    }
    if (this.player.paused) this.player.play().catch(() => { /* needs a user gesture first */ });
  }
}
