// Port of Sources/Dynamics.swift. The same tuning drives the iOS and web builds.

export const GARAGE = [
  { id: 'velocita', name: 'Velocita GT', kind: 'GT',       paint: 0xff4817, kg: 1390, torque: 435, lock: 0.47, grip: 1.39, limit: 66, length: 4.45, width: 1.91, wheelbase: 2.68, wing: false },
  { id: 'strada',   name: 'Strada RS',   kind: 'GT',       paint: 0x1ac9e0, kg: 1180, torque: 395, lock: 0.52, grip: 1.54, limit: 63, length: 4.18, width: 1.86, wheelbase: 2.49, wing: true },
  { id: 'solara',   name: 'Solara S',    kind: 'Supercar', paint: 0xf6bf28, kg: 1310, torque: 560, lock: 0.46, grip: 1.48, limit: 77, length: 4.57, width: 2.00, wheelbase: 2.74, wing: false },
  { id: 'vanta',    name: 'Vanta XR',    kind: 'Hypercar', paint: 0xb197ff, kg: 1450, torque: 690, lock: 0.43, grip: 1.56, limit: 86, length: 4.75, width: 2.04, wheelbase: 2.82, wing: true },
];
// Sim-cade tuning for the web build. mu: road-tyre peak friction. cda / cla:
// drag and downforce areas (m², × ½ρv²). aeroFront: share of downforce on the
// front axle. rearWeight: static share of mass on the rear axle.
const TUNE = {
  velocita: { mu: 1.12, cda: 0.66, cla: 0.35, aeroFront: 0.45, rearWeight: 0.50 },
  strada:   { mu: 1.16, cda: 0.70, cla: 0.62, aeroFront: 0.40, rearWeight: 0.52 },
  solara:   { mu: 1.18, cda: 0.62, cla: 0.70, aeroFront: 0.42, rearWeight: 0.58 },
  vanta:    { mu: 1.22, cda: 0.66, cla: 1.15, aeroFront: 0.40, rearWeight: 0.59 },
};
for (const car of GARAGE) { car.fancy = car.kind !== 'GT'; Object.assign(car, TUNE[car.id]); }

// Driver aids: traction control cap (× grip), ABS, stability-control strength.
export const ASSISTS = {
  full:  { label: 'FULL',  tc: 0.95, abs: true,  esc: 1.0,  steer: 1.0, guard: 1.0 },
  sport: { label: 'SPORT', tc: 1.25, abs: true,  esc: 0.35, steer: 0.8, guard: 0.6 },
  off:   { label: 'OFF',   tc: 9,    abs: false, esc: 0,    steer: 0.6, guard: 0 },
};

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
    this.boost = 0; this.tank = 1; this.shifted = 0;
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

  // Returns the requested rear-axle drive force in newtons (negative = engine
  // braking). `spin` is extra rear-wheel speed from wheelspin (m/s), so the
  // revs flare when the tyres break traction, as on a real car.
  update(input, car, speed, lateral, grass, dt, assist = ASSISTS.sport, spin = 0) {
    const v = Math.abs(speed);
    this.brake += (clamp(input.brake) - this.brake) * blend(17, dt);
    this.gas += (clamp(input.gas) * (1 - this.brake) - this.gas) * blend(10, dt);
    this.drift += ((input.drift ? 1 : 0) - this.drift) * blend(14, dt);
    this.dirt += ((grass ? 1 : 0) - this.dirt) * blend(6, dt);
    this.boost += ((input.boost ? 1 : 0) - this.boost) * blend(8, dt);
    // Steering: a real rack angle, reduced with speed only as much as a driver
    // would (keyboard/touch are digital). It always allows opposite lock up to
    // the body slip angle, so slides can be caught.
    const alpha = Math.atan2(lateral, Math.max(5, v));
    this.slip += (alpha - this.slip) * blend(12, dt);
    const reduce = 1 / (1 + v * v / (1100 * assist.steer + 500));
    const maxAngle = Math.min(car.lock, car.lock * reduce + 0.035 + Math.abs(this.slip) * 0.85);
    const want = clamp(input.steer, -1, 1) * maxAngle;
    const rate = 2.6 + 4 * reduce;   // rad/s at the wheels
    this.steering += clamp(want - this.steering, -rate * dt, rate * dt);
    const shaft = (v + Math.max(0, spin)) * 60 / (2 * Math.PI * RADIUS);
    this.shiftDelay = Math.max(0, this.shiftDelay - dt);
    if (this.shiftDelay === 0) {
      if (shaft * this.ratio > 7350 && this.gear < 6) { this.gear += 1; this.shiftDelay = 0.16; this.shifted = 1; }
      else if (shaft * this.ratio < (this.brake > 0.2 ? 4300 : 3300) && this.gear > 1) { this.gear -= 1; this.shiftDelay = 0.18; this.shifted = -1; }
    }
    const target = Math.max(950 + this.gas * 1500 * clamp(1 - v / 3), shaft * this.ratio);
    this.rpm += (Math.min(8050, target) - this.rpm) * blend(16, dt);
    const thrust = Dynamics.engineForce(this.rpm, car.torque, this.ratio);
    const cut = this.shiftDelay > 0.08 ? 0.15 : 1;
    // Nitrous: +55 % torque while held and the tank has charge.
    const nitro = 1 + 0.55 * this.boost * (this.tank > 0 ? 1 : 0);
    const drive = Math.min(thrust * nitro, car.kg * 11) * this.gas * (1 - 0.5 * this.dirt) * cut;
    // Closed-throttle engine braking grows with revs.
    const engineBrake = (1 - this.gas) * this.ratio * 0.9 * (this.rpm / 8000) * 38 / RADIUS * (v > 1 ? 1 : 0);
    return drive - engineBrake;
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
