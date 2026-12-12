import Foundation
import simd

// Sim-cade four-wheel model, shared with web/js/vehicle.js.
// - Pacejka-style lateral tyre curve with load sensitivity.
// - Longitudinal and lateral load transfer, aero downforce and drag, rolling
//   resistance, engine braking. Top speed comes from power against drag.
// - Friction ellipse: wheelspin, locked brakes and the handbrake eat the
//   lateral budget, which is what makes power oversteer and drifts work.
// - The car follows the analytic road surface: no ray or triangle contacts
//   that could launch or vibrate the chassis. Pitch, roll and heave are damped
//   springs applied to the cosmetic shell only.
let gravity: Float = 9.81
private let rho: Float = 1.2
private let cgHeight: Float = 0.47
private let frontRoll: Float = 0.56

// Lateral force shape: peak near 7-8 deg slip, about 65 % at large angles.
func tyreCurve(_ alpha: Float) -> Float {
    let x = 12*alpha
    return sin(1.55*atan(x-0.3*(x-atan(x))))
}

struct Pose {
    var x: Float = 0, y: Float = 0, z: Float = 0, yaw: Float = 0, pitch: Float = 0
    var bodyPitch: Float = 0, bodyRoll: Float = 0, heave: Float = 0, steer: Float = 0
    var spin = SIMD4<Float>(repeating:0)
}

final class Vehicle {
    static let step: Float = 1.0/120
    struct Wheel {
        let front: Bool
        let pF: Float, pL: Float
        var spin: Float = 0, load: Float = 0, slip: Float = 0, spinV: Float = 0, locked: Float = 0
    }
    let spec: CarSpec
    let track: Track
    var assist: Assist
    let tw: Float
    let inertia: Float
    let rearWeight: Float
    var wet: Float = 0            // 0 dry .. 1 soaked (set by the weather)
    var draft: Float = 0          // slipstream 0..1 (set by the race)
    var q = Track.Query()
    var wheels: [Wheel]
    var dyn = Dynamics()
    var x: Float = 0, y: Float = 0, z: Float = 0, yaw: Float = 0
    var vx: Float = 0, vz: Float = 0, r: Float = 0
    var index = 0
    var aLong: Float = 0, aLat: Float = 0
    var grass = false
    var impact: Float = 0
    var scrape: Float = 0
    private var bodyPitch: Float = 0, bodyRoll: Float = 0, heave: Float = 0
    private var pitchRate: Float = 0, rollRate: Float = 0, heaveRate: Float = 0
    private var roadPitch: Float = 0
    private(set) var prev = Pose()
    private(set) var curr = Pose()

    init(_ spec: CarSpec,track: Track,assist: Assist = .sport) {
        self.spec = spec
        self.track = track
        self.assist = assist
        let tw = spec.width/2-0.135
        self.tw = tw
        inertia = spec.kg*(spec.wheelbase*spec.wheelbase+spec.width*spec.width)/12*1.3
        rearWeight = spec.rearWeight
        let a = spec.wheelbase*spec.rearWeight          // CG -> front axle
        let b = spec.wheelbase*(1-spec.rearWeight)      // CG -> rear axle
        wheels = (0..<4).map { i -> Wheel in Wheel(front:i < 2,pF:i < 2 ? a : -b,pL:i%2 == 0 ? tw : -tw) }
        reset(0)
    }

    func reset(_ index: Int,lateral: Float = 0) {
        let p = track.path[index], s = track.sides[index]
        let tank = dyn.tank
        dyn = Dynamics()
        dyn.tank = tank
        x = p.x+s.x*lateral; z = p.z+s.z*lateral; yaw = track.yaw(index)
        vx = 0; vz = 0; r = 0
        self.index = index
        aLong = 0; aLat = 0
        grass = false; impact = 0; scrape = 0
        for i in 0..<4 { wheels[i].spinV = 0; wheels[i].locked = 0; wheels[i].slip = 0 }
        bodyPitch = 0; bodyRoll = 0; heave = 0; pitchRate = 0; rollRate = 0; heaveRate = 0
        q = track.query(x,z,hint:index)
        y = q.height
        roadPitch = 0
        curr = snapshot()
        prev = curr
    }

    private func snapshot() -> Pose {
        Pose(x:x,y:y,z:z,yaw:yaw,pitch:roadPitch,bodyPitch:bodyPitch,bodyRoll:bodyRoll,heave:heave,
             steer:dyn.steering,spin:SIMD4(wheels[0].spin,wheels[1].spin,wheels[2].spin,wheels[3].spin))
    }

    var speed: Float { (vx*vx+vz*vz).squareRoot() }
    var forwardSpeed: Float { vx*sin(yaw)+vz*cos(yaw) }
    // Body slip angle (rad) between heading and travel. Drift scoring uses it.
    var beta: Float {
        let u = forwardSpeed
        let w = vx*cos(yaw)-vz*sin(yaw)
        return speed < 2 ? 0 : atan2(w,abs(u))
    }

    func step(_ input: Controls,dt: Float = Vehicle.step) {
        prev = curr
        let m = spec.kg, A = assist
        let fx = sin(yaw), fz = cos(yaw)       // forward
        let lx = cos(yaw), lz = -sin(yaw)      // left
        let u = vx*fx+vz*fz
        let w = vx*lx+vz*lz
        let speed = self.speed

        // Nitrous drains while used; the race refills it.
        if input.boost && dyn.tank > 0 && input.gas > 0.2 { dyn.tank = max(0,dyn.tank-dt*0.2) }
        let rearSpin = (wheels[2].spinV+wheels[3].spinV)/2
        let drive = dyn.update(input,car:spec,speed:u,lateral:w,grass:grass,dt:dt,assist:A,spin:rearSpin)
        let d = dyn

        // Vertical loads: static split + aero + longitudinal and lateral transfer.
        let L = spec.wheelbase
        let q2: Float = 0.5*rho*speed*speed
        let down: Float = min(q2*spec.cla,m*gravity*1.2)
        let front0: Float = m*gravity*(1-rearWeight), rear0: Float = m*gravity*rearWeight
        let shift: Float = m*aLong*cgHeight/L
        let axleF: Float = max(0,front0+down*spec.aeroFront-shift)
        let axleR: Float = max(0,rear0+down*(1-spec.aeroFront)+shift)
        let latT: Float = m*aLat*cgHeight/(2*tw)
        let N0: Float = m*gravity/4
        let surface: Float = (1-0.42*d.dirt)*(1-0.3*wet)
        let muBase: Float = spec.mu*surface

        var FF: Float = 0, FL: Float = 0, Mz: Float = 0
        for k in 0..<4 {
            var wh = wheels[k]
            let axle = wh.front ? axleF : axleR
            let share = wh.front ? frontRoll : 1-frontRoll
            // Turning left (aLat > 0) moves load onto the right-hand wheels.
            let sideSign: Float = wh.pL > 0 ? -1 : 1
            let N: Float = max(0,axle/2+sideSign*latT*share)
            wh.load = N
            // Load sensitivity: friction falls as the tyre is loaded.
            let mu: Float = muBase*(1-0.11*(N/N0-1))
            let limit: Float = max(1e-3,mu*N)
            let delta: Float = wh.front ? d.steering : 0
            let c = cos(delta), s = sin(delta)
            let vF: Float = u-r*wh.pL, vL: Float = w+r*wh.pF
            let vl: Float = vF*c+vL*s, vt: Float = -vF*s+vL*c
            let alpha = atan2(vt,max(abs(vl),3))
            wh.slip = alpha
            let roll = bound(vl/0.5,-1,1)

            // Longitudinal request: drive (rear), brakes (62/38), handbrake (rear).
            var Fx: Float = wh.front ? 0 : drive/2
            let brakeReq: Float = d.brake*m*gravity*1.3*(wh.front ? 0.62 : 0.38)/2
            var locked: Float = 0, spinning: Float = 0
            if brakeReq > 0 {
                if A.abs { Fx -= roll*min(brakeReq,0.96*limit) }
                else if brakeReq > limit { Fx -= roll*0.82*limit; locked = 1 }
                else { Fx -= roll*brakeReq }
            }
            if !wh.front && d.drift > 0.05 {
                Fx -= roll*d.drift*0.95*limit
                if d.drift > 0.6 { locked = max(locked,d.drift) }
            }
            // Traction control caps drive at a fraction of grip; past grip the
            // tyre spins (kinetic friction about 0.9) and the wheel speed flares.
            if !wh.front && Fx > 0 {
                Fx = min(Fx,A.tc*limit)
                if Fx > limit {
                    spinning = bound((Fx/limit-1)*3)
                    Fx = limit*0.9
                }
            }
            let spinTarget: Float = spinning > 0 ? 6+spinning*22 : 0
            wh.spinV += (spinTarget-wh.spinV)*blend(spinning > 0 ? 6 : 10,dt)
            wh.locked += (locked-wh.locked)*blend(20,dt)

            // Lateral force from the tyre curve, inside the friction ellipse.
            var Fy: Float = -limit*tyreCurve(alpha)
            let used = bound(abs(Fx)/limit)
            var cap: Float = max(0.04,1-used*used).squareRoot()
            if spinning > 0 { cap = min(cap,0.55-0.15*spinning) }
            if wh.locked > 0.5 { cap = min(cap,0.38) }
            Fy = bound(Fy,-limit*cap,limit*cap)
            Fx -= roll*0.013*N                     // rolling resistance
            let bF: Float = Fx*c-Fy*s, bL: Float = Fx*s+Fy*c
            FF += bF; FL += bL
            Mz += wh.pF*bL-wh.pL*bF
            let omega: Float = wh.locked > 0.6 ? 0 : (vl+(wh.front ? 0 : wh.spinV))/Dynamics.radius
            wh.spin += omega*dt
            wheels[k] = wh
        }

        // Aero drag (cut by slipstream) and extra drag on grass.
        let drag: Float = 0.5*rho*spec.cda*(1-0.4*draft)*speed+160*d.dirt/max(speed,1)
        var ax: Float = (FF*fx+FL*lx)/m-vx*drag/m
        var az: Float = (FF*fz+FL*lz)/m-vz*drag/m
        ax -= gravity*q.slope*q.tanX*0.98
        az -= gravity*q.slope*q.tanZ*0.98

        // Stability control: compare yaw rate with the bicycle-model reference.
        let absU = max(abs(u),1)
        let rLim: Float = muBase*gravity/absU
        let rRef = bound(u*tan(d.steering)/L,-rLim,rLim)
        let excess = abs(r-rRef)-0.1
        if A.esc > 0 && excess > 0 && speed > 5 {
            let sgn: Float = r-rRef > 0 ? 1 : -1
            Mz -= sgn*min(excess,1.2)*inertia*6*A.esc*(1-0.8*d.drift)
        }
        // Drift guard: past about 35 deg of body slip, resist further rotation.
        let betaNow: Float = speed > 6 ? atan2(w,abs(u)) : 0
        let over = abs(betaNow)-0.6
        if A.guardRate > 0 && over > 0 && (-r > 0) == (betaNow > 0) && r != 0 {
            Mz += -r*inertia*A.guardRate*(4+30*over)
        }
        vx += ax*dt; vz += az*dt
        r += Mz/inertia*dt
        r *= 1-0.25*dt
        // No reverse gear: hold a stationary car instead of creeping backwards.
        let uNew = vx*fx+vz*fz
        if uNew < 0 && input.gas < 0.05 && d.brake > 0.05 && speed < 1.5 { vx *= 0.8; vz *= 0.8; r *= 0.8 }
        if speed < 0.3 && input.gas < 0.05 { r *= 0.9 }
        x += vx*dt; z += vz*dt; yaw += r*dt

        let aF = (FF-drag*u)/m, aL = (FL-drag*w)/m
        aLong += (bound(aF,-16,16)-aLong)*blend(8,dt)
        aLat += (bound(aL,-16,16)-aLat)*blend(8,dt)

        collide(dt)
        q = track.query(x,z,hint:index)
        index = q.index
        let off = abs(q.offset)
        grass = off > (grass ? 6.3 : 6.6)
        y = q.height
        let along = sin(yaw)*q.tanX+cos(yaw)*q.tanZ
        roadPitch = -atan(q.slope)*along
        attitude(dt)
        curr = snapshot()
    }

    // Swept barrier: project the rotated body box onto the track normal.
    // Remove outgoing speed and scrub along the rail; never bounce wildly.
    private func collide(_ dt: Float) {
        q = track.query(x,z,hint:index)
        let sx = q.sideX, sz = q.sideZ
        let fx = sin(yaw), fz = cos(yaw)
        let sF = abs(sx*fx+sz*fz), sL = abs(sx*cos(yaw)-sz*sin(yaw))
        let extent = (sL*spec.width+sF*spec.length)/2
        let limit = Track.rail-extent
        scrape = max(0,scrape-dt*4)
        guard abs(q.offset) > limit else { return }
        let out: Float = q.offset > 0 ? 1 : -1
        let push = abs(q.offset)-limit
        x -= sx*out*push; z -= sz*out*push
        let vOut = (vx*sx+vz*sz)*out
        scrape = 1
        if vOut > 0 {
            vx -= sx*out*vOut*1.12
            vz -= sz*out*vOut*1.12
            let scrub = max(0,1-0.14*vOut/max(1,speed))
            vx *= scrub; vz *= scrub
            r *= 0.8
            if vOut > 1.6 { impact = max(impact,vOut) }
        }
    }

    // Damped springs (zeta about 0.6) for pitch, roll and heave.
    private func attitude(_ dt: Float) {
        func spring(_ val: Float,_ vel: Float,_ target: Float,_ omega: Float,_ zeta: Float) -> (Float,Float) {
            let acc = omega*omega*(target-val)-2*zeta*omega*vel
            let v = vel+acc*dt
            return (val+v*dt,v)
        }
        (bodyPitch,pitchRate) = spring(bodyPitch,pitchRate,-aLong*0.0045,8.0,0.6)
        (bodyRoll,rollRate) = spring(bodyRoll,rollRate,aLat*0.0058,7.5,0.58)
        let heaveT: Float = -0.0025*abs(aLat)-0.002*max(0,-aLong)
        (heave,heaveRate) = spring(heave,heaveRate,heaveT,10,0.7)
    }

    // Interpolated pose between the last two physics states.
    func pose(_ alpha: Float) -> Pose {
        let p = prev, c = curr
        func mix(_ a: Float,_ b: Float) -> Float { a+(b-a)*alpha }
        let dy = atan2(sin(c.yaw-p.yaw),cos(c.yaw-p.yaw))
        return Pose(x:mix(p.x,c.x),y:mix(p.y,c.y),z:mix(p.z,c.z),yaw:p.yaw+dy*alpha,pitch:mix(p.pitch,c.pitch),
                    bodyPitch:mix(p.bodyPitch,c.bodyPitch),bodyRoll:mix(p.bodyRoll,c.bodyRoll),heave:mix(p.heave,c.heave),
                    steer:mix(p.steer,c.steer),spin:p.spin+(c.spin-p.spin)*alpha)
    }

    // 0..1 slide amount for smoke and tyre audio: rear slip, wheelspin, lock-ups.
    var slide: Float {
        let slipR = max(abs(wheels[2].slip),abs(wheels[3].slip))
        let slipF = max(abs(wheels[0].slip),abs(wheels[1].slip))
        let spin = (wheels[2].spinV+wheels[3].spinV)/2
        let lock = wheels.map { $0.locked }.max() ?? 0
        return bound((max(slipR,slipF*0.8)-0.11)*4.5+spin/14+lock*0.8)*bound(speed/6)
    }
}
