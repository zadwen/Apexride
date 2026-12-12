// Web vehicle model. Planar four-wheel dynamics with a slip-angle tire curve,
// longitudinal and lateral load transfer, a friction circle and the shared
// drivetrain from dynamics.js. The car follows the analytic road surface, so
// there are no ray/triangle contacts that can launch or vibrate the chassis.
// Body roll, pitch and heave are a damped spring acting on the cosmetic shell.
import { Dynamics, RADIUS, RIDE_HEIGHT, clamp, blend } from './dynamics.js';
import { RAIL } from './track.js';

export const STEP = 1 / 120;      // fixed physics step (same as VehicleRig.step)
const G = 9.81;
const CG_HEIGHT = 0.46;

export class Vehicle {
  constructor(spec, track) {
    this.spec = spec;
    this.track = track;
    this.half = spec.wheelbase / 2;
    this.tw = spec.width / 2 - 0.135;
    this.inertia = spec.kg * (spec.wheelbase ** 2 + spec.width ** 2) / 12 * 1.35;
    this.q = {};
    this.wheels = [0, 1, 2, 3].map((i) => ({
      front: i < 2, pF: i < 2 ? this.half : -this.half, pL: i % 2 === 0 ? this.tw : -this.tw,
      spin: 0, load: 0, slip: 0,
    }));
    this.reset(0);
  }

  reset(index) {
    const t = this.track, p = t.path[index];
    this.dyn = new Dynamics();
    this.x = p.x; this.z = p.z; this.yaw = t.yaw(index);
    this.vx = 0; this.vz = 0; this.r = 0;
    this.index = index;
    this.aLong = 0; this.aLat = 0;
    this.grass = false; this.impact = 0;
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

  step(input, dt = STEP) {
    this.prev = this.curr;
    const spec = this.spec, m = spec.kg, d = this.dyn;
    const fx = Math.sin(this.yaw), fz = Math.cos(this.yaw);   // forward
    const lx = Math.cos(this.yaw), lz = -Math.sin(this.yaw);  // left
    const u = this.vx * fx + this.vz * fz;
    const w = this.vx * lx + this.vz * lz;
    const speed = Math.hypot(this.vx, this.vz);

    const drive = d.update(input, spec, u, w, this.grass, dt);

    // Vertical loads: static split + downforce + load transfer from the
    // previous step's (filtered) accelerations. This is the weight transfer
    // that makes braking add front grip and power-on oversteer possible.
    const down = Math.min(speed * speed * 0.43, m * 1.9);
    const L = spec.wheelbase;
    const axleF = Math.max(0, m * G / 2 + down / 2 - m * this.aLong * CG_HEIGHT / L);
    const axleR = Math.max(0, m * G / 2 + down / 2 + m * this.aLong * CG_HEIGHT / L);
    const lat = m * this.aLat * CG_HEIGHT / (2 * this.tw);
    const mu0 = spec.grip * (1 - 0.51 * d.dirt);

    let FF = 0, FL = 0, Mz = 0;
    for (const wh of this.wheels) {
      const axle = wh.front ? axleF : axleR;
      const share = 0.5;
      // Turning left (aLat > 0) moves load onto the right-hand wheels.
      const N = Math.max(0, axle / 2 + (wh.pL > 0 ? -1 : 1) * lat * share);
      wh.load = N;
      const delta = wh.front ? d.steering : 0;
      const c = Math.cos(delta), s = Math.sin(delta);
      const vF = u - this.r * wh.pL, vL = w + this.r * wh.pF;
      const vl = vF * c + vL * s, vt = -vF * s + vL * c;
      // 7 % rear grip bias: a stable setup understeers gently at the limit
      // instead of snapping into oversteer. Drift strips that margin away.
      const mu = wh.front ? mu0 : mu0 * 1.07 * (1 - 0.5 * d.drift);
      const limit = mu * N;
      const alpha = Math.atan2(vt, Math.max(Math.abs(vl), 4));
      wh.slip = alpha;
      // Slip-angle curve: linear-ish grip, peak near 8-10°, gentle breakaway.
      let Fy = -limit * Math.tanh(alpha * 11) * (1 - 0.18 * clamp((Math.abs(alpha) - 0.14) / 0.36));
      const roll = clamp(vl / 0.4, -1, 1);
      // Light traction control: rear drive is capped below the grip limit
      // unless Drift is held, so full throttle mid-corner doesn't spin the car.
      let Fx = wh.front ? 0 : Math.min(drive / 2, limit * (0.85 + 0.25 * d.drift));
      const brakeShare = wh.front ? 0.62 : 0.38;
      // ABS-like cap keeps some steering available under full braking.
      Fx -= roll * (Math.min(d.brake * limit * 1.9 * brakeShare, limit * 0.9) + 0.012 * N);
      if (!wh.front) Fx -= roll * 0.5 * d.drift * limit;  // handbrake
      // Friction circle: longitudinal force eats into the lateral budget, so
      // wheelspin and locked brakes cost cornering grip.
      const fxMax = Math.max(limit, 1e-3);   // an unloaded wheel must not divide by zero
      Fx = clamp(Fx, -fxMax, fxMax);
      const left = Math.sqrt(Math.max(0.15, 1 - (Fx / fxMax) ** 2));
      Fy = clamp(Fy, -limit * left, limit * left);
      const bF = Fx * c - Fy * s, bL = Fx * s + Fy * c;
      FF += bF; FL += bL;
      Mz += wh.pF * bL - wh.pL * bF;
      wh.spin += vl / RADIUS * dt;
    }

    // Horizontal drag (and extra rolling drag on grass), as in VehicleRig.drive.
    const drag = speed * 0.39 + 175 * d.dirt;
    let ax = (FF * fx + FL * lx) / m - this.vx * drag / m;
    let az = (FF * fz + FL * lz) / m - this.vz * drag / m;
    // Gravity along the slope of the road.
    const q = this.q;
    ax -= G * q.slope * q.tanX * 0.98;
    az -= G * q.slope * q.tanZ * 0.98;

    // Light stability control: compare yaw rate with what the steering asks
    // for (bicycle model, capped by available grip). Past a margin, add a
    // corrective yaw moment. Holding Drift turns most of it off.
    const absU = Math.max(Math.abs(u), 1);
    const rRef = clamp(u * Math.tan(d.steering) / L, -mu0 * G / absU, mu0 * G / absU);
    const excess = Math.abs(this.r - rRef) - 0.12;
    if (excess > 0 && speed > 4) Mz -= Math.sign(this.r - rRef) * Math.min(excess, 1.2) * this.inertia * 7 * (1 - 0.7 * d.drift);

    this.vx += ax * dt; this.vz += az * dt;
    this.r += Mz / this.inertia * dt;
    this.r *= 1 - 0.4 * dt;          // small yaw damping from tire scrub
    // No reverse gear: hold a stationary car instead of creeping backwards.
    const uNew = this.vx * fx + this.vz * fz;
    if (uNew < 0 && input.gas < 0.05 && d.brake > 0.05 && speed < 1.5) { this.vx *= 0.8; this.vz *= 0.8; this.r *= 0.8; }
    this.x += this.vx * dt; this.z += this.vz * dt; this.yaw += this.r * dt;

    // Filtered body-frame accelerations for load transfer and the shell.
    const aF = (FF - drag * u) / m, aL = (FL - drag * w) / m;
    this.aLong += (clamp(aF, -14, 14) - this.aLong) * blend(9, dt);
    this.aLat += (clamp(aL, -14, 14) - this.aLat) * blend(9, dt);

    this.collide(dt);

    // Surface and attitude.
    this.track.query(this.x, this.z, this.index, q);
    this.index = q.index;
    const off = Math.abs(q.offset);
    this.grass = off > (this.grass ? 5.85 : 6.1);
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
    if (Math.abs(q.offset) <= limit) return;
    const out = Math.sign(q.offset);
    const push = Math.abs(q.offset) - limit;
    this.x -= sx * out * push; this.z -= sz * out * push;
    const vOut = (this.vx * sx + this.vz * sz) * out;
    if (vOut > 0) {
      const keep = 0.08;  // tiny restitution
      this.vx -= sx * out * vOut * (1 + keep);
      this.vz -= sz * out * vOut * (1 + keep);
      const scrub = Math.max(0, 1 - 0.12 * vOut / Math.max(1, this.speed));
      this.vx *= scrub; this.vz *= scrub;
      this.r *= 0.82;
      if (vOut > 1.6) this.impact = Math.max(this.impact, vOut);
    }
  }

  // Critically-ish damped springs (zeta ~0.6) for pitch, roll and heave. They
  // give visible weight transfer with one soft overshoot and no oscillation.
  attitude(dt) {
    const a = this.att;
    const spring = (val, vel, target, omega, zeta) => {
      const acc = omega * omega * (target - val) - 2 * zeta * omega * vel;
      vel += acc * dt;
      return [val + vel * dt, vel];
    };
    [a.pitch, a.vp] = spring(a.pitch, a.vp, -this.aLong * 0.0042, 8.5, 0.62);
    [a.roll, a.vr] = spring(a.roll, a.vr, this.aLat * 0.0052, 8.0, 0.6);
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

  // 0..1 visual slide amount for smoke and tire audio (same as VehicleController).
  get slide() {
    const d = this.dyn;
    return clamp((Math.abs(d.slip) - 0.065) * 4 + d.drift * 0.73) * clamp(this.speed / 7);
  }
}
