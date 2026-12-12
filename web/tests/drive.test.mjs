// Headless regression test for the web vehicle model (the web counterpart of
// Tests/Rig). An autopilot drives every car three laps at the fixed 120 Hz
// step, then a drift and a full-lock barrier test. Run: cd web && npm test
import { GARAGE, Timing } from '../js/dynamics.js';
import { Track, RAIL } from '../js/track.js';
import { Vehicle, STEP } from '../js/vehicle.js';
import { makeAutopilot } from './autopilot.mjs';

const track = new Track();
let failed = false;
const autopilot = makeAutopilot(track);
const check = (ok, msg) => { if (!ok) { failed = true; console.error('  FAIL', msg); } };

for (const spec of GARAGE) {
  const v = new Vehicle(spec, track);
  const timing = new Timing();
  let t = 0, maxOff = 0, maxRoll = 0, maxPitch = 0, jerk = 0, top = 0, prevPitch = 0, prevRoll = 0, prevDP = 0, prevDR = 0;
  let finished = false;
  while (t < 600 && !finished) {
    const input = autopilot(v);
    v.step(input, STEP);
    t += STEP; timing.elapsed += STEP;
    finished = timing.visit(v.index, track.count);
    const pos = [v.x, v.y, v.z, v.vx, v.vz, v.yaw, v.r];
    if (!pos.every(Number.isFinite)) { check(false, `${spec.name}: non-finite state at t=${t.toFixed(2)}`); break; }
    maxOff = Math.max(maxOff, Math.abs(v.q.offset));
    maxRoll = Math.max(maxRoll, Math.abs(v.att.roll));
    maxPitch = Math.max(maxPitch, Math.abs(v.att.pitch));
    top = Math.max(top, v.speed);
    // Second difference of body attitude per step: large values = visible shake.
    const dP = v.att.pitch - prevPitch, dR = v.att.roll - prevRoll;
    if (t > 0.5) jerk = Math.max(jerk, Math.abs(dP - prevDP), Math.abs(dR - prevDR));
    prevPitch = v.att.pitch; prevRoll = v.att.roll; prevDP = dP; prevDR = dR;
  }
  console.log(`${spec.name.padEnd(12)} ${finished ? 'laps ' + timing.splits.map((s) => s.toFixed(2)).join(' / ') : 'DNF'}  top ${(top * 3.6).toFixed(0)} km/h  max offset ${maxOff.toFixed(2)} m  roll ${(maxRoll * 57.3).toFixed(2)} deg  pitch ${(maxPitch * 57.3).toFixed(2)} deg  jerk ${jerk.toExponential(1)}`);
  check(finished, `${spec.name}: did not finish 3 laps in 600 s`);
  check(maxOff < RAIL, `${spec.name}: left the barriers (${maxOff.toFixed(2)} m)`);
  check(maxRoll < 0.09 && maxPitch < 0.09, `${spec.name}: body attitude too large`);
  check(jerk < 2e-4, `${spec.name}: attitude jitter ${jerk}`);
  check(top * 3.6 > 120, `${spec.name}: never exceeded 120 km/h`);
  if (finished) check(timing.splits[2] > 60 && timing.splits[2] < 160, `${spec.name}: implausible lap ${timing.splits[2]}`);
}

// Drift: holding drift mid-corner must raise the slip angle without spinning out forever.
{
  const v = new Vehicle(GARAGE[3], track);
  // Drive until a proper corner is coming up, then tap Drift at turn-in.
  for (let k = 0; k < 120 * 6; k++) v.step(autopilot(v), STEP);
  for (let k = 0; k < 120 * 60 && Math.abs(track.curvature[track.wrap(v.index + 12)]) < 1 / 70; k++) v.step(autopilot(v), STEP);
  let peak = 0;
  // A brief tap at turn-in, as the README describes, then drive on.
  // Turn in, tap the handbrake, then countersteer on the throttle (Sport assists).
  const dir = Math.sign(track.curvature[track.wrap(v.index + 12)]);
  for (let k = 0; k < 120 * 2.2; k++) {
    const steer = k < 120 * 0.35 ? dir : Math.max(-1, Math.min(1, v.beta * 2.2 + dir * 0.25));
    v.step({ steer, gas: k < 120 * 0.35 ? 0.6 : 1, brake: 0, drift: k < 120 * 0.4 }, STEP);
    peak = Math.max(peak, Math.abs(v.beta));
  }
  for (let k = 0; k < 120 * 4; k++) v.step(autopilot(v), STEP);
  const fwd = v.forwardSpeed;
  console.log(`Drift test    peak slip ${(peak * 57.3).toFixed(1)} deg, recovered forward speed ${(fwd * 3.6).toFixed(0)} km/h`);
  check(peak > 0.26, 'drift did not get past 15 deg');
  check(peak < 1.0, 'the drift turned into a spin');
  check(fwd > 8, 'car did not recover from the drift');
}

// Barrier: full lock into the wall at speed must stay inside and finite.
{
  const v = new Vehicle(GARAGE[2], track);
  for (let k = 0; k < 120 * 6; k++) v.step({ steer: 0, gas: 1, brake: 0, drift: false }, STEP);
  let maxOff = 0, hits = 0;
  for (let k = 0; k < 120 * 4; k++) { v.step({ steer: 1, gas: 1, brake: 0, drift: false }, STEP); maxOff = Math.max(maxOff, Math.abs(v.q.offset)); if (v.impact) { hits++; v.impact = 0; } }
  console.log(`Barrier test  max offset ${maxOff.toFixed(2)} m, impacts ${hits}`);
  check(maxOff < RAIL && [v.x, v.z, v.vx, v.vz].every(Number.isFinite), 'barrier containment failed');
}

if (failed) { console.error('Web drive test FAILED'); process.exit(1); }
console.log('Web drive test passed');
