import Foundation

// Rival drivers, shared with web/js/ai.js. The racing line is computed once
// (iterative minimum-curvature smoothing inside the track edges) with a
// grip-limited speed profile and back-propagated braking. Each rival follows
// it with pure pursuit, overtakes, uses nitrous on straights and rejoins after
// an off.
final class RacingLine {
    let track: Track
    let offset: [Float]
    let kappa: [Float]

    init(_ track: Track) {
        self.track = track
        let n = track.count
        var off = [Float](repeating:0,count:n)
        let lim = Track.road-1.35
        let K = 9
        for _ in 0..<260 {
            for i in 0..<n {
                let a = (i-K+n)%n, b = (i+K)%n
                let pa = track.path[a], pb = track.path[b], sa = track.sides[a], sb = track.sides[b]
                let mx = (pa.x+sa.x*off[a]+pb.x+sb.x*off[b])/2
                let mz = (pa.z+sa.z*off[a]+pb.z+sb.z*off[b])/2
                let p = track.path[i], s = track.sides[i]
                let want = (mx-p.x)*s.x+(mz-p.z)*s.z
                off[i] = bound(off[i]+(want-off[i])*0.6,-lim,lim)
            }
        }
        offset = off
        var k = [Float](repeating:0,count:n)
        func point(_ i: Int) -> (Float,Float) {
            let p = track.path[i], s = track.sides[i]
            return (p.x+s.x*off[i],p.z+s.z*off[i])
        }
        for i in 0..<n {
            let a = point((i-4+n)%n), b = point(i), c = point((i+4)%n)
            let ab = hypotf(b.0-a.0,b.1-a.1), bc = hypotf(c.0-b.0,c.1-b.1), ca = hypotf(a.0-c.0,a.1-c.1)
            let cross = (b.0-a.0)*(c.1-b.1)-(b.1-a.1)*(c.0-b.0)
            k[i] = 2*cross/max(1e-6,ab*bc*ca)
        }
        kappa = k
    }

    // Grip-limited speed profile for a car (m/s per sample).
    func profile(_ spec: CarSpec,grip: Float = 1) -> [Float] {
        let n = track.count, ds = track.length/Float(n)
        var v = [Float](repeating:0,count:n)
        let mu = spec.mu*grip
        let aero = spec.cla*0.6/spec.kg
        let lat = mu*gravity*0.93
        for i in 0..<n {
            var k: Float = 0
            for d in -3...3 { k = max(k,abs(kappa[(i+d+n)%n])) }
            let speed = (lat/max(1e-5,k-lat*aero*mu)).squareRoot()
            v[i] = speed.isFinite && speed > 0 ? min(95,speed) : 95
        }
        let brake = mu*gravity*0.82
        for _ in 0..<2 {
            for i in stride(from:n-1,through:0,by:-1) {
                let nx = v[(i+1)%n]
                v[i] = min(v[i],(nx*nx+2*brake*ds).squareRoot())
            }
        }
        return v
    }
}

enum Rivals {
    static let names = ["M. Okafor","L. Brandt","S. Varga","J. Moreau","K. Tanaka","R. Silva","A. Novak","E. Lindqvist","D. Haddad","P. Ruiz"]
    static let paints = [0xe8e8ea,0x1b1d22,0x1f4fbf,0x2f8f4f,0xc8102e,0xf28c28,0x7a7f86,0x0f6f73,0xd4af37,0x6a2c91]
}

final class Driver {
    let v: Vehicle
    let line: RacingLine
    let skill: Float
    let bias: Float
    private(set) var speeds: [Float]
    var rubber: Float = 1
    private var lane: Float = 0
    private var boostCooldown: Float = 0
    private var grip: Float = 1
    private var started = false
    private var stuck: Float = 0
    private(set) var resets = 0

    init(_ vehicle: Vehicle,line: RacingLine,skill: Float = 0.95,bias: Float = 0) {
        v = vehicle
        self.line = line
        self.skill = skill
        self.bias = bias
        speeds = line.profile(vehicle.spec)
    }

    func setGrip(_ g: Float) {
        guard abs(g-grip) >= 0.03 else { return }
        grip = g
        speeds = line.profile(v.spec,grip:g)
    }

    func control(_ cars: [Vehicle],dt: Float) -> Controls {
        let track = line.track, n = track.count
        let i = v.index, sp = v.forwardSpeed
        let fx = sin(v.yaw), fz = cos(v.yaw), lx = cos(v.yaw), lz = -sin(v.yaw)

        // Recovery: stuck, in the barrier or facing the wrong way.
        let stuckNow = started && (abs(sp) < 2.5 || abs(v.q.offset) > 8.6 || abs(v.beta) > 1.3)
        stuck = stuckNow ? stuck+dt : 0
        if stuck > 2.2 { rejoin(cars); return Controls(steer:0,gas:1,brake:0) }
        if sp > 5 { started = true }

        // Traffic: the nearest car ahead within 32 m that overlaps our path.
        var block: (o: Vehicle,side: Float,along: Float)?
        var bestGap: Float = 32
        for o in cars where o !== v {
            let dx = o.x-v.x, dz = o.z-v.z
            let along = dx*fx+dz*fz, side = dx*lx+dz*lz
            if along > 0 && along < bestGap && abs(side) < 2.6 { bestGap = along; block = (o,side,along) }
        }
        var wantLane = bias
        var cap = Float.infinity
        if let b = block {
            let theirs = b.o.forwardSpeed
            if theirs < sp+2 {
                // Pass on the side with more room (offset > 0 is the left).
                func room(_ s: Float) -> Float { s > 0 ? Track.road-1.1-v.q.offset : Track.road-1.1+v.q.offset }
                let dir: Float = b.side > 0.4 ? -1 : (b.side < -0.4 ? 1 : (room(1) > room(-1) ? 1 : -1))
                if room(dir) > 2.4 { wantLane = dir*3.3 }
            }
            // Never drive into the car ahead: match its speed when close.
            if b.along < 14 && abs(b.side) < 2.2 { cap = theirs+(b.along-7)*0.5 }
        }
        let base = line.offset[i]
        wantLane = bound(wantLane,-Track.road+1.1-base,Track.road-1.1-base)
        lane += bound(wantLane-lane,-2.4*dt,2.4*dt)

        let look = 6+abs(sp)*0.42
        let ahead = (i+Int((look/(track.length/Float(n))).rounded()))%n
        let off = bound(line.offset[ahead]+lane,-Track.road+1,Track.road-1)
        let p = track.path[ahead], s = track.sides[ahead]
        let dx = p.x+s.x*off-v.x, dz = p.z+s.z*off-v.z
        let err = atan2(dx*lx+dz*lz,dx*fx+dz*fz)
        let curv = 2*sin(err)/max(0.5,hypotf(dx,dz))
        let maxAngle: Float = v.spec.lock/(1+sp*sp/1600)+0.035+abs(v.dyn.slip)*0.85
        var steer = bound(atan(v.spec.wheelbase*curv)*1.1/max(0.05,maxAngle),-1,1)
        steer = bound(steer+v.beta*0.8,-1,1)      // catch slides

        // Speed target: the profile over the next 60 m, scaled by skill.
        var target = Float.infinity
        for k in stride(from:0,to:48,by:2) { target = min(target,speeds[(i+k)%n]+Float(k)*0.12) }
        target = min(target*skill*rubber,max(cap,6))
        let gas: Float = sp < target-0.5 ? 1 : (sp < target+0.8 ? 0.35 : 0)
        let brake: Float = sp > target+1.2 ? bound((sp-target)/5) : 0
        // Nitrous on the straights when chasing or defending.
        boostCooldown = max(0,boostCooldown-dt)
        let straight = abs(line.kappa[(i+20)%n]) < 1.0/400 && abs(line.kappa[(i+50)%n]) < 1.0/300
        let boost = straight && v.dyn.tank > 0.2 && gas > 0.9 && boostCooldown == 0 && (block != nil || rubber > 1)
        if !straight && v.dyn.boost > 0.5 { boostCooldown = 4 }
        return Controls(steer:steer,gas:gas,brake:brake,drift:false,boost:boost)
    }

    // Put the car back on the racing line a little behind, rolling, in a gap.
    private func rejoin(_ cars: [Vehicle]) {
        let track = line.track
        var index = track.wrap(v.index-4)
        for _ in 0..<12 {
            let p = track.path[index]
            let clear = cars.allSatisfy { (o: Vehicle) -> Bool in
                if o === v { return true }
                let dx: Float = o.x-p.x, dz: Float = o.z-p.z
                return dx*dx+dz*dz > 64
            }
            if clear { break }
            index = track.wrap(index-6)
        }
        v.reset(index,lateral:line.offset[index])
        let t = track.tangents[index], go = min(14,speeds[index]*0.6)
        v.vx = t.x*go; v.vz = t.z*go
        lane = 0; stuck = 0
        resets += 1
    }
}

// Car-to-car contact: each car is two discs (nose and tail). Overlaps are
// pushed apart by mass; closing speed is removed with a little bounce.
// Returns the strongest impact speed that involves `focus`.
@discardableResult
func resolveContacts(_ cars: [Vehicle],focus: Vehicle?) -> Float {
    var hit: Float = 0
    struct Discs { var nose: (Float,Float); var tail: (Float,Float); let r: Float }
    let discs = cars.map { v -> Discs in
        let r = v.spec.width/2*0.98, h = v.spec.length/2-r
        let fx = sin(v.yaw), fz = cos(v.yaw)
        return Discs(nose:(v.x+fx*h,v.z+fz*h),tail:(v.x-fx*h,v.z-fz*h),r:r)
    }
    for a in 0..<cars.count {
        for b in (a+1)..<cars.count {
            let A = cars[a], B = cars[b]
            if (A.x-B.x)*(A.x-B.x)+(A.z-B.z)*(A.z-B.z) > 49 { continue }
            for (ia,pa) in [discs[a].nose,discs[a].tail].enumerated() {
                for pb in [discs[b].nose,discs[b].tail] {
                    let dx = pb.0-pa.0, dz = pb.1-pa.1
                    let dist = hypotf(dx,dz), minD = discs[a].r+discs[b].r
                    if dist >= minD || dist < 1e-6 { continue }
                    let nx = dx/dist, nz = dz/dist, pen = minD-dist
                    let ma = A.spec.kg, mb = B.spec.kg, wa = mb/(ma+mb), wb = ma/(ma+mb)
                    A.x -= nx*pen*wa; A.z -= nz*pen*wa
                    B.x += nx*pen*wb; B.z += nz*pen*wb
                    let rv = (B.vx-A.vx)*nx+(B.vz-A.vz)*nz
                    guard rv < 0 else { continue }
                    let j = -1.25*rv/(1/ma+1/mb)
                    A.vx -= j*nx/ma; A.vz -= j*nz/ma
                    B.vx += j*nx/mb; B.vz += j*nz/mb
                    // A little yaw from off-centre hits.
                    let lever: Float = ia == 0 ? 1 : -1
                    let lateral = nx*cos(A.yaw)-nz*sin(A.yaw)
                    A.r += lever*0.06*(lateral >= 0 ? 1 : -1)*min(3,-rv)
                    if A === focus || B === focus { hit = max(hit,-rv) }
                    if -rv > 1.5 { A.impact = max(A.impact,-rv*0.5); B.impact = max(B.impact,-rv*0.5) }
                }
            }
        }
    }
    return hit
}
