// Port of RaceAudio.swift (Web Audio) plus the offline radio.

export const TRACKS = [['Overcrest', 'Overcrest'], ['SaltLight', 'Salt Light'], ['NightSector', 'Night Sector']];

export class RaceAudio {
  constructor() { this.ctx = null; this.running = false; }

  ensure() {
    if (this.ctx) return;
    const AC = window.AudioContext || window.webkitAudioContext;
    if (!AC) return;
    const ctx = this.ctx = new AC();
    const rate = ctx.sampleRate;
    // Integer-frequency harmonics loop cleanly over one second (same recipe as iOS).
    const make = (kind) => {
      const n = rate, b = ctx.createBuffer(1, n, rate), data = b.getChannelData(0);
      let low = 0;
      for (let i = 0; i < n; i++) {
        const t = i / rate, a = 2 * Math.PI * t, noise = Math.random() * 2 - 1;
        low += 0.13 * (noise - low);
        if (kind === 0) data[i] = 0.42 * (Math.sin(54 * a) + 0.45 * Math.sin(108 * a) + 0.29 * Math.sin(162 * a)) + 0.08 * Math.sin(270 * a + Math.sin(27 * a));
        else if (kind === 1) data[i] = 0.38 * noise + 0.28 * Math.sin(1120 * a + 13 * Math.sin(8 * a));
        else data[i] = Math.exp(-15 * t) * (low + 0.6 * Math.sin(81 * a));
      }
      return b;
    };
    this.buffers = [make(0), make(1), make(2)];
    this.master = ctx.createGain();
    // A gentle low-pass takes the edge off the synthetic harmonics.
    const tone = ctx.createBiquadFilter();
    tone.type = 'lowpass'; tone.frequency.value = 5200;
    this.master.connect(tone).connect(ctx.destination);
  }

  start() {
    this.ensure();
    if (!this.ctx || this.running) return;
    this.ctx.resume();
    const ctx = this.ctx;
    this.motor = ctx.createBufferSource(); this.motor.buffer = this.buffers[0]; this.motor.loop = true;
    this.tires = ctx.createBufferSource(); this.tires.buffer = this.buffers[1]; this.tires.loop = true;
    this.motorGain = ctx.createGain(); this.motorGain.gain.value = 0.22;
    this.tireGain = ctx.createGain(); this.tireGain.gain.value = 0;
    this.motor.connect(this.motorGain).connect(this.master);
    this.tires.connect(this.tireGain).connect(this.master);
    this.motor.start(); this.tires.start();
    this.running = true;
  }

  mix(rpm, slip, impact) {
    if (!this.running) return;
    const t = this.ctx.currentTime;
    // Varispeed: pitch follows RPM (0.7x idle .. 3.65x at the limiter).
    this.motor.playbackRate.setTargetAtTime(0.7 + Math.min(1, rpm / 7900) * 2.95, t, 0.03);
    this.motorGain.gain.setTargetAtTime(0.16 + 0.08 * Math.min(1, rpm / 7900), t, 0.05);
    this.tireGain.gain.setTargetAtTime(slip * 0.23, t, 0.05);
    if (impact > 0) {
      const hit = this.ctx.createBufferSource();
      hit.buffer = this.buffers[2];
      const g = this.ctx.createGain();
      g.gain.value = Math.min(1.2, 0.4 + impact * 0.08);
      hit.connect(g).connect(this.master);
      hit.start();
    }
  }

  stop() {
    if (!this.running) return;
    try { this.motor.stop(); this.tires.stop(); } catch { /* already stopped */ }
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
      p.volume = 0.36;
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
