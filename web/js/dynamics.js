// Port of Sources/Dynamics.swift. The same tuning drives the iOS and web builds.

export const GARAGE = [
  { id: 'velocita', name: 'Velocita GT', kind: 'GT',       paint: 0xff4817, kg: 1390, torque: 435, lock: 0.47, grip: 1.39, limit: 66, length: 4.45, width: 1.91, wheelbase: 2.68, wing: false },
  { id: 'strada',   name: 'Strada RS',   kind: 'GT',       paint: 0x1ac9e0, kg: 1180, torque: 395, lock: 0.52, grip: 1.54, limit: 63, length: 4.18, width: 1.86, wheelbase: 2.49, wing: true },
  { id: 'solara',   name: 'Solara S',    kind: 'Supercar', paint: 0xf6bf28, kg: 1310, torque: 560, lock: 0.46, grip: 1.48, limit: 77, length: 4.57, width: 2.00, wheelbase: 2.74, wing: false },
  { id: 'vanta',    name: 'Vanta XR',    kind: 'Hypercar', paint: 0xb197ff, kg: 1450, torque: 690, lock: 0.43, grip: 1.56, limit: 86, length: 4.75, width: 2.04, wheelbase: 2.82, wing: true },
];
for (const car of GARAGE) car.fancy = car.kind !== 'GT';

export const clamp = (v, lo = 0, hi = 1) => Math.min(hi, Math.max(lo, v));
// Exact exponential response to a held target: same time constant at any frame rate.
export const blend = (rate, dt) => 1 - Math.exp(-rate * dt);

export const RATIOS = [3.24, 2.19, 1.6, 1.26, 1.02, 0.83];
export const RADIUS = 0.345;
export const FINAL_DRIVE = 3.52;
export const RIDE_HEIGHT = 0.586;

export class Dynamics {
  constructor() {
    this.gear = 1; this.rpm = 980; this.steering = 0; this.gas = 0; this.brake = 0;
    this.drift = 0; this.dirt = 0; this.slip = 0; this.shiftDelay = 0;
  }
  get ratio() { return RATIOS[this.gear - 1] * FINAL_DRIVE; }

  // Crank torque peaks at 4650 rpm. Transmission efficiency, gear reduction and
  // tire radius convert it to total tractive force at the rear axle (N).
  static engineForce(rpm, torque, ratio) {
    const x = (rpm - 4650) / 4100;
    const curve = Math.max(0.38, 1 - 0.43 * x * x);
    const limiter = clamp((7900 - rpm) / 500);
    return torque * curve * ratio * 0.87 * limiter / RADIUS;
  }

  // Saturating lateral force with progressive breakaway past ~8 degrees.
  static lateralCurve(angle) {
    const peak = Math.tanh(angle * 11);
    const falloff = 1 - 0.28 * clamp((Math.abs(angle) - 0.14) / 0.36);
    return peak * falloff;
  }

  // Returns the requested rear-axle drive force in newtons.
  update(input, car, speed, lateral, grass, dt) {
    const v = Math.abs(speed);
    const s = blend(9, dt);
    this.brake += (clamp(input.brake) - this.brake) * blend(17, dt);
    this.gas += (clamp(input.gas) * (1 - this.brake) - this.gas) * s;
    this.drift += ((input.drift ? 1 : 0) - this.drift) * blend(12, dt);
    this.dirt += ((grass ? 1 : 0) - this.dirt) * blend(6, dt);
    // Speed-sensitive steering: no parking-lock turn at 200 km/h. When the car
    // slides, the limit opens up by the body slip angle so the driver can
    // apply opposite lock and catch it, as a real driver would.
    const alpha = Math.atan2(lateral, Math.max(5, v));
    this.slip += (alpha - this.slip) * blend(12, dt);
    const maxAngle = Math.min(car.lock, Math.atan(car.wheelbase * 13 / Math.max(1, v * v)) + 0.044 + Math.abs(this.slip) * 0.9);
    this.steering += (clamp(input.steer, -1, 1) * maxAngle - this.steering) * s;
    const shaft = v * 60 / (2 * Math.PI * RADIUS);
    this.shiftDelay = Math.max(0, this.shiftDelay - dt);
    if (this.shiftDelay === 0) {
      if (shaft * this.ratio > 7150 && this.gear < 6) { this.gear += 1; this.shiftDelay = 0.21; }
      else if (shaft * this.ratio < 3450 && this.gear > 1) { this.gear -= 1; this.shiftDelay = 0.22; }
    }
    const target = Math.max(980 + this.gas * 1400, shaft * this.ratio);
    this.rpm += (Math.min(8000, target) - this.rpm) * blend(14, dt);
    const thrust = Dynamics.engineForce(this.rpm, car.torque, this.ratio);
    const cut = this.shiftDelay > 0.13 ? 0.65 : 1;
    const traction = (1 - 0.57 * this.dirt) * (1 - this.drift) * clamp((car.limit - v) / 4) * cut;
    return Math.min(thrust, car.kg * 8.7) * this.gas * traction;
  }
}

// Port of Timing.swift: unwraps the closed centreline into lap progress.
export class Timing {
  constructor() { this.lap = 1; this.elapsed = 0; this.splits = []; this.progress = 0; this.previous = 0; }
  get total() { return this.splits.reduce((a, b) => a + b, 0); }
  visit(index, count) {
    let delta = index - this.previous;
    if (delta < -count / 2) delta += count;
    if (delta > count / 2) delta -= count;
    this.previous = index;
    if (Math.abs(delta) <= 12) this.progress += delta;
    if (this.progress < count) return false;
    this.progress -= count;
    this.splits.push(this.elapsed);
    this.elapsed = 0;
    if (this.lap === 3) return true;
    this.lap += 1;
    return false;
  }
}

export function clockText(time) {
  const ms = Math.max(0, Math.floor(time * 1000));
  const pad = (n, w) => String(n).padStart(w, '0');
  return `${pad(Math.floor(ms / 60000), 2)}:${pad(Math.floor(ms / 1000) % 60, 2)}.${pad(ms % 1000, 3)}`;
}
