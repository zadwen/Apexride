// Test driver shared by drive.test.mjs and debugging scripts.
export function makeAutopilot(track) {
  return function autopilot(v) {
  const n = track.count, i = v.index, sp = v.forwardSpeed;
  const look = 7 + Math.abs(sp) * 0.45;
  const ahead = (i + Math.round(look / (track.length / n))) % n;
  const p = track.path[ahead];
  const dx = p.x - v.x, dz = p.z - v.z;
  const fx = Math.sin(v.yaw), fz = Math.cos(v.yaw);
  const lx = Math.cos(v.yaw), lz = -Math.sin(v.yaw);
  const err = Math.atan2(dx * lx + dz * lz, dx * fx + dz * fz);
  const curvature = 2 * Math.sin(err) / Math.hypot(dx, dz);
  const maxAngle = Math.min(v.spec.lock, Math.atan(v.spec.wheelbase * 13 / Math.max(1, sp * sp)) + 0.044);
  // Corner speed from the sharpest bend over the next ~80 m: v = sqrt(a * R).
  let kappa = 0;
  for (let k = 6; k < 60; k += 3) {
    const a = track.tangents[(i + k) % n], b = track.tangents[(i + k + 6) % n];
    kappa = Math.max(kappa, Math.acos(Math.min(1, a.dot(b))) / (6 * track.length / n));
  }
  const target = Math.min(v.spec.limit - 2, Math.sqrt(9.5 / Math.max(kappa, 1e-4)));
  return { steer: Math.max(-1, Math.min(1, Math.atan(v.spec.wheelbase * curvature) * 1.15 / maxAngle)), gas: sp < target ? 1 : 0, brake: sp > target + 2 ? 1 : 0, drift: false };
};
}
