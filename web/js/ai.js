// Rival drivers. A racing line is precomputed once per track (iterative
// minimum-curvature smoothing inside the track edges) together with a speed
// profile (grip-limited corner speed, back-propagated braking). Each rival
// follows it with pure pursuit, its own skill and line, overtakes slower cars,
// uses nitrous on straights and is rubber-banded a little so races stay close.
import { clamp } from './dynamics.js';
import { ROAD } from './track.js';

const G = 9.81;

export class RacingLine {
  constructor(track) {
    this.track = track;
    const n = track.count;
    const off = new Float64Array(n);
    const lim = ROAD - 1.35;
    const K = 9;
    for (let it = 0; it < 260; it++) {
      for (let i = 0; i < n; i++) {
        const a = (i - K + n) % n, b = (i + K) % n;
        const pa = track.path[a], pb = track.path[b], sa = track.sides[a], sb = track.sides[b];
        const mx = (pa.x + sa.x * off[a] + pb.x + sb.x * off[b]) / 2;
        const mz = (pa.z + sa.z * off[a] + pb.z + sb.z * off[b]) / 2;
        const p = track.path[i], s = track.sides[i];
        const want = (mx - p.x) * s.x + (mz - p.z) * s.z;
        off[i] = clamp(off[i] + (want - off[i]) * 0.6, -lim, lim);
      }
    }
    this.offset = off;
    // Curvature of the line itself.
    const pts = track.path.map((p, i) => [p.x + track.sides[i].x * off[i], p.z + track.sides[i].z * off[i]]);
    this.kappa = new Float64Array(n);
    for (let i = 0; i < n; i++) {
      const a = pts[(i - 4 + n) % n], b = pts[i], c = pts[(i + 4) % n];
      const ab = Math.hypot(b[0] - a[0], b[1] - a[1]), bc = Math.hypot(c[0] - b[0], c[1] - b[1]), ca = Math.hypot(a[0] - c[0], a[1] - c[1]);
      const cross = (b[0] - a[0]) * (c[1] - b[1]) - (b[1] - a[1]) * (c[0] - b[0]);
      this.kappa[i] = 2 * cross / Math.max(1e-6, ab * bc * ca);
    }
    this.points = pts;
  }

  // Grip-limited speed profile for a car (m/s per sample).
  profile(spec, grip = 1) {
    const n = this.track.count, ds = this.track.length / n;
    const v = new Float64Array(n);
    const mu = (spec.mu ?? 1.15) * grip;
    for (let i = 0; i < n; i++) {
      let k = 0;
      for (let d = -3; d <= 3; d++) k = Math.max(k, Math.abs(this.kappa[(i + d + n) % n]));
      // Downforce adds grip with speed: solve v² = mu*g*(1+c v²)/k approximately.
      const aero = (spec.cla ?? 0.5) * 0.6 / spec.kg;
      const lat = mu * G * 0.93;
      v[i] = Math.min(95, Math.sqrt(lat / Math.max(1e-5, k - lat * aero * mu)));
      if (!(v[i] > 0)) v[i] = 95;
    }
    const brake = mu * G * 0.82;
    for (let pass = 0; pass < 2; pass++) {
      for (let j = n - 1; j >= 0; j--) {
        const i = j, nx = (j + 1) % n;
        v[i] = Math.min(v[i], Math.sqrt(v[nx] * v[nx] + 2 * brake * ds));
      }
    }
    return v;
  }
}

export const RIVAL_NAMES = ['M. Okafor', 'L. Brandt', 'S. Varga', 'J. Moreau', 'K. Tanaka', 'R. Silva', 'A. Novak', 'E. Lindqvist', 'D. Haddad', 'P. Ruiz'];
export const RIVAL_PAINTS = [0xe8e8ea, 0x1b1d22, 0x1f4fbf, 0x2f8f4f, 0xc8102e, 0xf28c28, 0x7a7f86, 0x0f6f73, 0xd4af37, 0x6a2c91];

export class Driver {
  constructor(vehicle, line, { skill = 0.95, bias = 0, seed = 1 } = {}) {
    this.v = vehicle;
    this.line = line;
    this.skill = skill;
    this.bias = bias;              // preferred lateral shift of the line (m)
    this.speeds = line.profile(vehicle.spec);
    this.lane = 0;                 // current overtaking shift (m)
    this.boostCooldown = 0;
    this.rubber = 1;
    this.seed = seed;
    this.grip = 1;
  }

  setGrip(g) {
    if (Math.abs(g - this.grip) < 0.03) return;
    this.grip = g;
    this.speeds = this.line.profile(this.v.spec, g);
  }

  control(cars, dt) {
    const v = this.v, track = this.line.track, n = track.count;
    const i = v.index, sp = v.forwardSpeed;
    const fx = Math.sin(v.yaw), fz = Math.cos(v.yaw), lx = Math.cos(v.yaw), lz = -Math.sin(v.yaw);

    // Recovery: stuck, in the barrier or facing the wrong way -> rejoin on the line.
    const racing = this.started;
    const stuckNow = racing && (Math.abs(sp) < 2.5 || Math.abs(v.q.offset) > 8.6 || Math.abs(v.beta) > 1.3);
    this.stuck = stuckNow ? (this.stuck || 0) + dt : 0;
    if (this.stuck > 2.2) { this.rejoin(cars); return { steer: 0, gas: 1, brake: 0, drift: false, boost: false }; }
    if (sp > 5) this.started = true;

    // Traffic: the nearest car ahead within 32 m that overlaps our path.
    let block = null, bestGap = 32;
    for (const o of cars) {
      if (o === v) continue;
      const dx = o.x - v.x, dz = o.z - v.z;
      const along = dx * fx + dz * fz, side = dx * lx + dz * lz;
      if (along > 0 && along < bestGap && Math.abs(side) < 2.6) { bestGap = along; block = { o, side, along }; }
    }
    let wantLane = this.bias;
    let cap = Infinity;
    if (block) {
      const theirs = block.o.forwardSpeed;
      if (theirs < sp + 2) {
        // Pass on the side with more room (offset > 0 is the driver's left).
        const room = (s) => s > 0 ? ROAD - 1.1 - v.q.offset : ROAD - 1.1 + v.q.offset;
        const dir = block.side > 0.4 ? -1 : block.side < -0.4 ? 1 : (room(1) > room(-1) ? 1 : -1);
        if (room(dir) > 2.4) wantLane = dir * 3.3;
      }
      // Never drive into the car ahead: match its speed when close.
      if (block.along < 14 && Math.abs(block.side) < 2.2) cap = theirs + (block.along - 7) * 0.5;
    }
    const base = this.line.offset[i];
    wantLane = clamp(wantLane, -ROAD + 1.1 - base, ROAD - 1.1 - base);
    this.lane += clamp(wantLane - this.lane, -2.4 * dt, 2.4 * dt);

    const look = 6 + Math.abs(sp) * 0.42;
    const ahead = (i + Math.round(look / (track.length / n))) % n;
    const off = clamp(this.line.offset[ahead] + this.lane, -ROAD + 1, ROAD - 1);
    const p = track.path[ahead], s = track.sides[ahead];
    const tx = p.x + s.x * off, tz = p.z + s.z * off;
    const dx = tx - v.x, dz = tz - v.z;
    const err = Math.atan2(dx * lx + dz * lz, dx * fx + dz * fz);
    const curv = 2 * Math.sin(err) / Math.hypot(dx, dz);
    const maxAngle = v.spec.lock / (1 + sp * sp / 1600) + 0.035 + Math.abs(v.dyn.slip) * 0.85;
    let steer = clamp(Math.atan(v.spec.wheelbase * curv) * 1.1 / Math.max(0.05, maxAngle), -1, 1);
    // Catch slides.
    steer = clamp(steer + v.beta * 0.8, -1, 1);

    // Speed target: the profile over the next 60 m, scaled by skill.
    let target = Infinity;
    for (let k = 0; k < 48; k += 2) target = Math.min(target, this.speeds[(i + k) % n] + k * 0.12);
    target = Math.min(target * this.skill * this.rubber, Math.max(cap, 6));
    const gas = sp < target - 0.5 ? 1 : sp < target + 0.8 ? 0.35 : 0;
    const brake = sp > target + 1.2 ? clamp((sp - target) / 5) : 0;
    // Nitrous on the straights when chasing or defending.
    this.boostCooldown = Math.max(0, this.boostCooldown - dt);
    const straight = Math.abs(this.line.kappa[(i + 20) % n]) < 1 / 400 && Math.abs(this.line.kappa[(i + 50) % n]) < 1 / 300;
    const boost = straight && v.dyn.tank > 0.2 && gas > 0.9 && this.boostCooldown === 0 && (block || this.rubber > 1);
    if (!straight && v.dyn.boost > 0.5) this.boostCooldown = 4;
    return { steer, gas, brake, drift: false, boost };
  }

  // Put the car back on the racing line a little behind, rolling, in a gap.
  rejoin(cars) {
    const v = this.v, track = this.line.track;
    let index = track.wrap(v.index - 4);
    for (let tries = 0; tries < 12; tries++) {
      const p = track.path[index];
      const clear = cars.every((o) => o === v || (o.x - p.x) ** 2 + (o.z - p.z) ** 2 > 64);
      if (clear) break;
      index = track.wrap(index - 6);
    }
    v.reset(index, this.line.offset[index]);
    const t = track.tangents[index], go = Math.min(14, this.speeds[index] * 0.6);
    v.vx = t.x * go; v.vz = t.z * go;
    this.lane = 0; this.stuck = 0;
    this.resets = (this.resets || 0) + 1;
  }
}

// Car-to-car contact: each car is two discs (nose and tail). Overlaps are
// pushed apart by mass and the closing speed is removed with a little bounce
// and friction. Returns the strongest impact speed involving `focus`.
export function resolveContacts(cars, focus) {
  let hit = 0;
  const discs = cars.map((v) => {
    const r = v.spec.width / 2 * 0.98, h = v.spec.length / 2 - r;
    const fx = Math.sin(v.yaw), fz = Math.cos(v.yaw);
    return [[v.x + fx * h, v.z + fz * h], [v.x - fx * h, v.z - fz * h], r];
  });
  for (let a = 0; a < cars.length; a++) for (let b = a + 1; b < cars.length; b++) {
    const A = cars[a], B = cars[b];
    if ((A.x - B.x) ** 2 + (A.z - B.z) ** 2 > 49) continue;
    for (const pa of [discs[a][0], discs[a][1]]) for (const pb of [discs[b][0], discs[b][1]]) {
      const dx = pb[0] - pa[0], dz = pb[1] - pa[1];
      const dist = Math.hypot(dx, dz), min = discs[a][2] + discs[b][2];
      if (dist >= min || dist < 1e-6) continue;
      const nx = dx / dist, nz = dz / dist, pen = min - dist;
      const ma = A.spec.kg, mb = B.spec.kg, wa = mb / (ma + mb), wb = ma / (ma + mb);
      A.x -= nx * pen * wa; A.z -= nz * pen * wa;
      B.x += nx * pen * wb; B.z += nz * pen * wb;
      const rv = (B.vx - A.vx) * nx + (B.vz - A.vz) * nz;
      if (rv < 0) {
        const j = -(1 + 0.25) * rv / (1 / ma + 1 / mb);
        A.vx -= j * nx / ma; A.vz -= j * nz / ma;
        B.vx += j * nx / mb; B.vz += j * nz / mb;
        // A little yaw from off-centre hits.
        const lever = (pa === discs[a][0] ? 1 : -1);
        A.r += lever * 0.06 * Math.sign(nx * Math.cos(A.yaw) - nz * Math.sin(A.yaw)) * Math.min(3, -rv);
        if (A === focus || B === focus) hit = Math.max(hit, -rv);
        if (-rv > 1.5) { A.impact = Math.max(A.impact, -rv * 0.5); B.impact = Math.max(B.impact, -rv * 0.5); }
      }
    }
  }
  return hit;
}
