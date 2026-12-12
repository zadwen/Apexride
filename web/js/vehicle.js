// Web vehicle model: sim-cade four-wheel dynamics.
// - Pacejka-style lateral tyre curve with load sensitivity (a loaded tyre gains
//   less than proportional grip), so weight transfer shapes the balance.
// - Longitudinal and lateral load transfer, aero downforce and drag, rolling
//   resistance, engine braking. Top speed comes from power against drag.
// - Friction ellipse: wheelspin, locked brakes and the handbrake all eat the
//   lateral budget, which is what makes power oversteer and drifts work.
// - Driver aids (traction control, ABS, stability control) at three levels.
// - The car follows the analytic road surface, so there are no ray/triangle
//   contacts that can launch or vibrate the chassis. Pitch, roll and heave are
//   damped springs on the cosmetic shell.
import { Dynamics, RADIUS, RIDE_HEIGHT, ASSISTS, clamp, blend } from './dynamics.js';
import { RAIL } from './track.js';

export const STEP = 1 / 120;      // fixed physics step (same as VehicleRig.step)
const G = 9.81;
const RHO = 1.2;
const CG_HEIGHT = 0.47;
const FRONT_ROLL = 0.56;          // share of lateral load transfer on the front axle

// Lateral force shape: peak near 7-8 deg slip, ~65 % at large angles.
const MF_B = 12, MF_C = 1.55, MF_E = 0.3;
export function tyreCurve(alpha) {
  const x = MF_B * alpha;
  return Math.sin(MF_C * Math.atan(x - MF_E * (x - Math.atan(x))));
}

export class Vehicle {
  constructor(spec, track, assist = ASSISTS.sport) {
    this.spec = spec;
    this.track = track;
    this.assist = assist;
    this.half = spec.wheelbase / 2;
    this.tw = spec.width / 2 - 0.135;
    this.inertia = spec.kg * (spec.wheelbase ** 2 + spec.width ** 2) / 12 * 1.3;
    this.rearWeight = spec.rearWeight ?? 0.52;
    // CG position from the static weight split.
    this.a = spec.wheelbase * this.rearWeight;          // CG -> front axle
    this.b = spec.wheelbase * (1 - this.rearWeight);    // CG -> rear axle
    this.wet = 0;          // 0 dry .. 1 standing water (set by the weather)
    this.q = {};
    this.wheels = [0, 1, 2, 3].map((i) => ({
      front: i < 2, pF: i < 2 ? this.a : -this.b, pL: i % 2 === 0 ? this.tw : -this.tw,
      spin: 0, load: 0, slip: 0, spinV: 0, locked: 0,
    }));
    this.reset(0);
  }

  reset(index, lateral = 0) {
    const t = this.track, p = t.path[index], s = t.sides[index];
    const tank = this.dyn ? this.dyn.tank : 1;
    this.dyn = new Dynamics();
    this.dyn.tank = tank;
    this.x = p.x + s.x * lateral; this.z = p.z + s.z * lateral; this.yaw = t.yaw(index);
    this.vx = 0; this.vz = 0; this.r = 0;
    this.index = index;
    this.aLong = 0; this.aLat = 0;
    this.grass = false; this.impact = 0; this.scrape = 0;
    for (const w of this.wheels) { w.spinV = 0; w.locked = 0; w.slip = 0; }
    this.att = { pitch: 0, roll: 0, heave: 0, vp: 0, vr: 0, vh: 0 };
    this.track.query(this.x, this.z, index, this.q);
    this.y = this.q.height;
    this.roadPitch = 0;
    this.prev = this.snapshot();
    this.curr = this.snapshot();
  }

  snapshot() {
    return { x: this.x, y: this.y, z: this.z, yaw: this.yaw, pitch: this.roadPitch,
      bodyPitch: this.att.pitch, bodyRoll: this.att.roll, heave: this.att.heave,
      steer: this.dyn.steering, spin: this.wheels.map((w) => w.spin) };
  }

  get speed() { return Math.hypot(this.vx, this.vz); }
  get forwardSpeed() { return this.vx * Math.sin(this.yaw) + this.vz * Math.cos(this.yaw); }
  // Body slip angle (rad): angle between heading and travel. Drift scoring uses it.
  get beta() {
    const u = this.forwardSpeed;
    const w = this.vx * Math.cos(this.yaw) - this.vz * Math.sin(this.yaw);
    return this.speed < 2 ? 0 : Math.atan2(w, Math.abs(u));
  }

  step(input, dt = STEP) {
    this.prev = this.curr;
    const spec = this.spec, m = spec.kg, d = this.dyn, A = this.assist;
    const fx = Math.sin(this.yaw), fz = Math.cos(this.yaw);   // forward
    const lx = Math.cos(this.yaw), lz = -Math.sin(this.yaw);  // left
    const u = this.vx * fx + this.vz * fz;
    const w = this.vx * lx + this.vz * lz;
    const speed = Math.hypot(this.vx, this.vz);

    // Nitrous drains while used; the game refills it.
    if (input.boost && d.tank > 0 && input.gas > 0.2) d.tank = Math.max(0, d.tank - dt * 0.2);
    const rearSpin = (this.wheels[2].spinV + this.wheels[3].spinV) / 2;
    const drive = d.update(input, spec, u, w, this.grass, dt, A, rearSpin);

    // Vertical loads: static split + aero + longitudinal and lateral transfer
    // from the (filtered) accelerations of the previous step.
    const L = spec.wheelbase;
    const q2 = 0.5 * RHO * speed * speed;
    const down = Math.min(q2 * (spec.cla ?? 0.5), m * G * 1.2);
    const front0 = m * G * (1 - this.rearWeight), rear0 = m * G * this.rearWeight;
    const shift = m * this.aLong * CG_HEIGHT / L;
    const axleF = Math.max(0, front0 + down * (spec.aeroFront ?? 0.45) - shift);
    const axleR = Math.max(0, rear0 + down * (1 - (spec.aeroFront ?? 0.45)) + shift);
    const latT = m * this.aLat * CG_HEIGHT / (2 * this.tw);
    const N0 = m * G / 4;
    const surface = (1 - 0.42 * d.dirt) * (1 - 0.3 * this.wet);
    const muBase = (spec.mu ?? 1.15) * surface;

    let FF = 0, FL = 0, Mz = 0;
    for (const wh of this.wheels) {
      const axle = wh.front ? axleF : axleR;
      const share = wh.front ? FRONT_ROLL : 1 - FRONT_ROLL;
      // Turning left (aLat > 0) moves load onto the right-hand wheels.
      const N = Math.max(0, axle / 2 + (wh.pL > 0 ? -1 : 1) * latT * share);
      wh.load = N;
      // Load sensitivity: friction coefficient falls as the tyre is loaded.
      const mu = muBase * (1 - 0.11 * (N / N0 - 1));
      const limit = Math.max(1e-3, mu * N);
      const delta = wh.front ? d.steering : 0;
      const c = Math.cos(delta), s = Math.sin(delta);
      const vF = u - this.r * wh.pL, vL = w + this.r * wh.pF;
      const vl = vF * c + vL * s, vt = -vF * s + vL * c;
      const alpha = Math.atan2(vt, Math.max(Math.abs(vl), 3));
      wh.slip = alpha;
      const roll = clamp(vl / 0.5, -1, 1);

      // Longitudinal request: drive (rear), brakes (62/38), handbrake (rear).
      let Fx = wh.front ? 0 : drive / 2;
      const brakeReq = d.brake * m * G * 1.3 * (wh.front ? 0.62 : 0.38) / 2;
      let locked = 0, spinning = 0;
      if (brakeReq > 0) {
        if (A.abs) Fx -= roll * Math.min(brakeReq, 0.96 * limit);
        else if (brakeReq > limit) { Fx -= roll * 0.82 * limit; locked = 1; }
        else Fx -= roll * brakeReq;
      }
      if (!wh.front && d.drift > 0.05) {
        Fx -= roll * d.drift * 0.95 * limit;
        if (d.drift > 0.6) locked = Math.max(locked, d.drift);
      }
      // Traction control caps drive at a fraction of grip; past grip the tyre
      // spins (kinetic friction ~0.88) and the wheel speed flares.
      if (!wh.front && Fx > 0) {
        Fx = Math.min(Fx, A.tc * limit);
        if (Fx > limit) {
          spinning = clamp((Fx / limit - 1) * 3);
          Fx = limit * 0.9;
        }
      }
      wh.spinV += ((spinning ? 6 + spinning * 22 : 0) - wh.spinV) * blend(spinning ? 6 : 10, dt);
      wh.locked += (locked - wh.locked) * blend(20, dt);

      // Lateral force from the tyre curve, inside the friction ellipse.
      let Fy = -limit * tyreCurve(alpha);
      const used = clamp(Math.abs(Fx) / limit, 0, 1);
      let cap = Math.sqrt(Math.max(0.04, 1 - used * used));
      if (spinning) cap = Math.min(cap, 0.55 - 0.15 * spinning);
      if (wh.locked > 0.5) cap = Math.min(cap, 0.38);
      Fy = clamp(Fy, -limit * cap, limit * cap);
      // Rolling resistance.
      Fx -= roll * 0.013 * N;
      const bF = Fx * c - Fy * s, bL = Fx * s + Fy * c;
      FF += bF; FL += bL;
      Mz += wh.pF * bL - wh.pL * bF;
      const omega = wh.locked > 0.6 ? 0 : (vl + (wh.front ? 0 : wh.spinV)) / RADIUS;
      wh.spin += omega * dt;
    }

    // Aero drag and extra drag on grass.
    // Slipstream (this.draft 0..1, set by the game) cuts drag by up to 40 %.
    const drag = 0.5 * RHO * (spec.cda ?? 0.68) * (1 - 0.4 * (this.draft || 0)) * speed + 160 * d.dirt / Math.max(speed, 1);
    let ax = (FF * fx + FL * lx) / m - this.vx * drag / m;
    let az = (FF * fz + FL * lz) / m - this.vz * drag / m;
    const q = this.q;
    ax -= G * q.slope * q.tanX * 0.98;
    az -= G * q.slope * q.tanZ * 0.98;

    // Stability control: compare yaw rate with the bicycle-model reference
    // (capped by grip). Past a margin it adds a corrective yaw moment. The
    // Drift button turns most of it off.
    const absU = Math.max(Math.abs(u), 1);
    const rRef = clamp(u * Math.tan(d.steering) / L, -muBase * G / absU, muBase * G / absU);
    const excess = Math.abs(this.r - rRef) - 0.1;
    if (A.esc > 0 && excess > 0 && speed > 5) Mz -= Math.sign(this.r - rRef) * Math.min(excess, 1.2) * this.inertia * 6 * A.esc * (1 - 0.8 * d.drift);

    // Drift guard (Full/Sport): past ~35 deg of body slip, resist further
    // rotation so a held slide becomes a drift instead of a spin.
    const beta = speed > 6 ? Math.atan2(w, Math.abs(u)) : 0;
    const over = Math.abs(beta) - 0.6;
    if (A.guard > 0 && over > 0 && Math.sign(-this.r) === Math.sign(beta)) {
      Mz += -this.r * this.inertia * A.guard * (4 + 30 * over);
    }
    this.vx += ax * dt; this.vz += az * dt;
    this.r += Mz / this.inertia * dt;
    this.r *= 1 - 0.25 * dt;
    // No reverse gear: hold a stationary car instead of creeping backwards.
    const uNew = this.vx * fx + this.vz * fz;
    if (uNew < 0 && input.gas < 0.05 && d.brake > 0.05 && speed < 1.5) { this.vx *= 0.8; this.vz *= 0.8; this.r *= 0.8; }
    if (speed < 0.3 && input.gas < 0.05) this.r *= 0.9;
    this.x += this.vx * dt; this.z += this.vz * dt; this.yaw += this.r * dt;

    const aF = (FF - drag * u) / m, aL = (FL - drag * w) / m;
    this.aLong += (clamp(aF, -16, 16) - this.aLong) * blend(8, dt);
    this.aLat += (clamp(aL, -16, 16) - this.aLat) * blend(8, dt);

    this.collide(dt);

    this.track.query(this.x, this.z, this.index, q);
    this.index = q.index;
    const off = Math.abs(q.offset);
    this.grass = off > (this.grass ? 6.3 : 6.6);
    this.y = q.height;
    const along = Math.sin(this.yaw) * q.tanX + Math.cos(this.yaw) * q.tanZ;
    this.roadPitch = -Math.atan(q.slope) * along;
    this.attitude(dt);
    this.curr = this.snapshot();
  }

  // Swept barrier: project the rotated body box onto the track normal. Never
  // teleport into the barrier; remove outgoing speed and scrub along it.
  collide(dt) {
    const q = this.track.query(this.x, this.z, this.index, this.q);
    const sx = q.sideX, sz = q.sideZ;
    const fx = Math.sin(this.yaw), fz = Math.cos(this.yaw);
    const sF = Math.abs(sx * fx + sz * fz), sL = Math.abs(sx * Math.cos(this.yaw) - sz * Math.sin(this.yaw));
    const extent = (sL * this.spec.width + sF * this.spec.length) / 2;
    const limit = RAIL - extent;
    this.scrape = Math.max(0, this.scrape - dt * 4);
    if (Math.abs(q.offset) <= limit) return;
    const out = Math.sign(q.offset);
    const push = Math.abs(q.offset) - limit;
    this.x -= sx * out * push; this.z -= sz * out * push;
    const vOut = (this.vx * sx + this.vz * sz) * out;
    this.scrape = 1;
    if (vOut > 0) {
      const keep = 0.12;
      this.vx -= sx * out * vOut * (1 + keep);
      this.vz -= sz * out * vOut * (1 + keep);
      const scrub = Math.max(0, 1 - 0.14 * vOut / Math.max(1, this.speed));
      this.vx *= scrub; this.vz *= scrub;
      this.r *= 0.8;
      if (vOut > 1.6) this.impact = Math.max(this.impact, vOut);
    }
  }

  // Damped springs (zeta ~0.6) for pitch, roll and heave: visible weight
  // transfer with one soft overshoot and no oscillation.
  attitude(dt) {
    const a = this.att;
    const spring = (val, vel, target, omega, zeta) => {
      const acc = omega * omega * (target - val) - 2 * zeta * omega * vel;
      vel += acc * dt;
      return [val + vel * dt, vel];
    };
    [a.pitch, a.vp] = spring(a.pitch, a.vp, -this.aLong * 0.0045, 8.0, 0.6);
    [a.roll, a.vr] = spring(a.roll, a.vr, this.aLat * 0.0058, 7.5, 0.58);
    const heaveT = -0.0025 * Math.abs(this.aLat) - 0.002 * Math.max(0, -this.aLong);
    [a.heave, a.vh] = spring(a.heave, a.vh, heaveT, 10, 0.7);
  }

  // Interpolated pose between the last two physics states. Rendering at any
  // refresh rate (60/90/120/144 Hz) shows smooth motion with a 120 Hz step.
  pose(alpha) {
    const p = this.prev, c = this.curr, mix = (a, b) => a + (b - a) * alpha;
    let dy = c.yaw - p.yaw;
    dy = Math.atan2(Math.sin(dy), Math.cos(dy));
    return {
      x: mix(p.x, c.x), y: mix(p.y, c.y), z: mix(p.z, c.z), yaw: p.yaw + dy * alpha,
      pitch: mix(p.pitch, c.pitch), bodyPitch: mix(p.bodyPitch, c.bodyPitch), bodyRoll: mix(p.bodyRoll, c.bodyRoll),
      heave: mix(p.heave, c.heave), steer: mix(p.steer, c.steer), spin: c.spin.map((s, i) => mix(p.spin[i], s)),
      rideHeight: RIDE_HEIGHT,
    };
  }

  // 0..1 slide amount for smoke and tyre audio: rear slip, wheelspin, lock-ups.
  get slide() {
    const r = this.wheels;
    const slipR = Math.max(Math.abs(r[2].slip), Math.abs(r[3].slip));
    const slipF = Math.max(Math.abs(r[0].slip), Math.abs(r[1].slip));
    const spin = (r[2].spinV + r[3].spinV) / 2;
    const lock = Math.max(...r.map((x) => x.locked));
    return clamp((Math.max(slipR, slipF * 0.8) - 0.11) * 4.5 + spin / 14 + lock * 0.8) * clamp(this.speed / 6);
  }
}
