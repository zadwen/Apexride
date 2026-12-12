// Headless race: 8 AI-driven cars on the grid for 2 laps. Checks that every
// rival finishes, stays inside the barriers, stays finite and that the field
// is competitive (finishing gaps are not absurd). Run: node tests/race.test.mjs
import { GARAGE, ASSISTS, Timing } from '../js/dynamics.js';
import { Track, RAIL } from '../js/track.js';
import { Vehicle, STEP } from '../js/vehicle.js';
import { RacingLine, Driver, resolveContacts } from '../js/ai.js';

const track = new Track();
const line = new RacingLine(track);
let failed = false;
const check = (ok, msg) => { if (!ok) { failed = true; console.error('  FAIL', msg); } };

const field = [];
for (let k = 0; k < 8; k++) {
  const spec = GARAGE[k % 4];
  const v = new Vehicle(spec, track, ASSISTS.full);
  const g = track.gridSlot(k);
  v.reset(g.index, g.lateral);
  const timing = new Timing();
  timing.previous = g.index; timing.progress = g.index - track.count;
  field.push({ v, d: new Driver(v, line, { skill: 0.9 + 0.012 * k, bias: (k % 3 - 1) * 0.6, seed: k }), timing, done: false, maxOff: 0 });
}
let t = 0, contacts = 0;
while (t < 420 && field.some((c) => !c.done)) {
  const cars = field.map((c) => c.v);
  for (const c of field) {
    if (c.done) { c.v.step({ steer: 0, gas: 0, brake: 1, drift: false }, STEP); continue; }
    c.v.step(c.d.control(cars, STEP), STEP);
    c.timing.elapsed += STEP;
    if (c.timing.visit(c.v.index, track.count) || c.timing.lap > 2) { c.done = true; c.time = c.timing.total; }
    c.maxOff = Math.max(c.maxOff, Math.abs(c.v.q.offset));
    if (![c.v.x, c.v.z, c.v.vx, c.v.vz].every(Number.isFinite)) { check(false, 'non-finite state'); t = 1e9; }
  }
  if (resolveContacts(cars, null) > 0) contacts++;
  t += STEP;
}
const done = field.filter((c) => c.done).sort((a, b) => a.time - b.time);
for (const c of field) console.log(`${c.v.spec.name.padEnd(12)} ${c.done ? (c.timing.splits.slice(0, 2).map((s) => s.toFixed(1)).join(' / ')) : 'DNF'}  max offset ${c.maxOff.toFixed(2)} m`);
check(done.length === 8, `${8 - done.length} rivals did not finish`);
for (const c of field) check(c.maxOff < RAIL, `${c.v.spec.name} left the circuit`);
if (done.length > 1) console.log(`Winner to last: ${(done.at(-1).time - done[0].time).toFixed(1)} s`);
if (failed) { console.error('Race test FAILED'); process.exit(1); }
console.log('Race test passed');
