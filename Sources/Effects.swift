import SceneKit
import UIKit
import simd

// Camera rigs: CHASE (default), FAR and BUMPER. Critically damped follow on
// the interpolated pose; yaw lags a little so slides read on screen.
enum CameraMode: Int, CaseIterable {
    case chase, far, bumper
    var label: String { ["CHASE","FAR","BUMPER"][rawValue] }
}

struct ChaseCamera {
    private var focus = V.zero
    private var yaw: Float = 0
    private var distance: Float = 6.4
    private var initialized = false
    mutating func reset() { initialized = false }
    mutating func follow(_ node: SCNNode,pose: Pose,speed: Float,mode: CameraMode,shake: Float,boost: Float,dt: Float) {
        let p = V(pose.x,pose.y+Dynamics.rideHeight,pose.z)
        if mode == .bumper {
            let q = simd_quatf(angle:pose.yaw,axis:up)*simd_quatf(angle:pose.pitch+pose.bodyPitch,axis:V(1,0,0))
            let seat: V = q.act(V(0,0.62+pose.heave,0.35))
            node.simdPosition = p+seat
            node.simdOrientation = q*simd_quatf(angle:.pi,axis:up)
            node.camera?.fieldOfView = CGFloat(68+boost*6)
            initialized = false
            return
        }
        let far = mode == .far
        if !initialized { focus = p; yaw = pose.yaw; initialized = true }
        let error = atan2(sin(pose.yaw-yaw),cos(pose.yaw-yaw))
        let lag: Float = far ? 5 : 7
        yaw += error*blend(lag,dt)
        let back: Float = far ? 9.2 : 6.2
        let want: Float = back+speed*0.016+boost*0.8
        distance += (want-distance)*blend(4,dt)
        focus += (p-focus)*V(blend(26,dt),blend(7,dt),blend(26,dt))
        let heading = V(sin(yaw),0,cos(yaw))
        let height: Float = far ? 3.3 : 2.2
        let behind: V = heading*distance
        var eye: V = focus-behind+V(0,height,0)
        if shake > 0 {
            let jitter = V(Float.random(in:-1...1),Float.random(in:-1...1),Float.random(in:-1...1))
            eye += jitter*(shake*0.09)
        }
        node.simdPosition = eye
        let ahead: V = focus+heading*4+V(0,0.6,0)
        node.look(at:SCNVector3(ahead))
        let fov: Float = 62+min(10,speed*0.08)+boost*7
        node.camera?.fieldOfView = CGFloat(fov)
    }
}

// Tyre smoke, dust and spray from the rear wheels of one car.
final class Plumes {
    enum Kind { case smoke, dust, spray }
    private var systems = [SCNParticleSystem]()
    private var kind = Kind.smoke
    static let puff: UIImage = {
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        return UIGraphicsImageRenderer(size:CGSize(width:48,height:48),format:fmt).image { ctx in
            for i in 0..<21 {
                UIColor.white.withAlphaComponent(0.08).setFill()
                ctx.cgContext.fillEllipse(in:CGRect(x:0,y:0,width:48,height:48).insetBy(dx:CGFloat(i),dy:CGFloat(i)))
            }
        }
    }()
    init(_ view: CarView,spec: CarSpec) {
        for x in [0.135-spec.width/2,spec.width/2-0.135] {
            let n = SCNNode()
            n.simdPosition = V(x,-0.49,-spec.wheelbase/2-0.25)
            view.chassis.addChildNode(n)
            let p = SCNParticleSystem()
            p.birthRate = 0
            p.loops = true
            p.particleImage = Self.puff
            p.isLocal = false
            p.blendMode = .alpha
            p.emittingDirection = SCNVector3(0,1,-1)
            p.spreadingAngle = 60
            p.particleVelocity = 1.4
            p.particleVelocityVariation = 0.8
            p.acceleration = SCNVector3(0,0.7,0)
            p.particleSizeVariation = 0.2
            p.particleAngularVelocity = 30
            p.particleAngularVelocityVariation = 60
            n.addParticleSystem(p)
            systems.append(p)
        }
        configure(.smoke)
    }
    private func configure(_ k: Kind) {
        kind = k
        for p in systems {
            switch k {
            case .smoke:
                p.particleLifeSpan = 1.6; p.particleSize = 0.7
                p.particleColor = UIColor(white:0.93,alpha:0.5)
                p.propertyControllers = [.size:Self.grow(4.2)]
            case .dust:
                p.particleLifeSpan = 0.9; p.particleSize = 0.5
                p.particleColor = color(0xc7a77a).withAlphaComponent(0.45)
                p.propertyControllers = [.size:Self.grow(2.4)]
            case .spray:
                p.particleLifeSpan = 0.55; p.particleSize = 0.6
                p.particleColor = UIColor(white:0.86,alpha:0.28)
                p.propertyControllers = [.size:Self.grow(2.6)]
            }
        }
    }
    private static func grow(_ k: CGFloat) -> SCNParticlePropertyController {
        let a = CAKeyframeAnimation()
        a.values = [CGFloat(1),k]
        a.keyTimes = [0,1]
        return SCNParticlePropertyController(animation:a)
    }
    // rate: particles per second per wheel.
    func emit(_ k: Kind,rate: Float) {
        if k != kind && rate > 0 { configure(k) }
        for p in systems { p.birthRate = CGFloat(rate) }
    }
}

// Sky, rain streaks around the camera, wet road, fog and lightning.
final class WeatherView {
    private let scene: TrackScene
    private let rain = SCNParticleSystem()
    private let emitter = SCNNode()
    init(_ track: TrackScene) {
        scene = track
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        rain.particleImage = UIGraphicsImageRenderer(size:CGSize(width:4,height:32),format:fmt).image { ctx in
            for y in 0..<32 {
                UIColor.white.withAlphaComponent(CGFloat(y)/32*0.9).setFill()
                ctx.fill(CGRect(x:1,y:y,width:2,height:1))
            }
        }
        rain.birthRate = 0
        rain.loops = true
        rain.particleLifeSpan = 0.7
        rain.particleSize = 0.035
        rain.stretchFactor = 0.045
        rain.emitterShape = SCNBox(width:34,height:1,length:34,chamferRadius:0)
        rain.birthLocation = .volume
        rain.emittingDirection = SCNVector3(0.08,-1,0.05)
        rain.particleVelocity = 24
        rain.particleVelocityVariation = 3
        rain.particleColor = UIColor(white:0.82,alpha:0.5)
        rain.blendMode = .alpha
        rain.isLocal = false
        rain.isAffectedByGravity = false
        emitter.addParticleSystem(rain)
        track.scene.rootNode.addChildNode(emitter)
    }

    func apply(_ w: WeatherState,eye: V,carVelocity: V,quality: Float) {
        // Rain falls around and ahead of the camera.
        let lead: V = carVelocity*0.35
        emitter.simdPosition = eye+V(0,11,0)+lead
        rain.birthRate = CGFloat(w.rain*w.rain*5200*quality)
        let dim = CGFloat(w.dim), base = scene.base, flash = CGFloat(w.flash)
        scene.sun.light?.intensity = base.sun*(1-0.82*dim)
        scene.fill.light?.intensity = base.ambient*(1-0.35*dim)+flash*1400
        scene.scene.lightingEnvironment.intensity = base.env*(1-0.45*dim)+flash*1.2
        scene.scene.background.intensity = base.bg*(1-0.55*dim)+flash*0.8
        scene.sun.light?.shadowColor = UIColor.black.withAlphaComponent(0.5*(1-dim))
        let grey = UIColor(white:0.52,alpha:1)
        scene.scene.fogColor = Self.mix(base.fog,grey,dim)
        scene.scene.fogStartDistance = 140-CGFloat(w.rain)*110
        scene.scene.fogEndDistance = 820-CGFloat(w.rain)*560
        // Wet asphalt: darker, glossier, with stronger reflections.
        let wet = CGFloat(w.wet)
        scene.road.roughness.contents = NSNumber(value:Double(0.9-0.62*wet))
        scene.road.multiply.contents = UIColor(white:1-0.38*wet,alpha:1)
    }
    private static func mix(_ a: UIColor,_ b: UIColor,_ t: CGFloat) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        a.getRed(&r1,green:&g1,blue:&b1,alpha:&a1)
        b.getRed(&r2,green:&g2,blue:&b2,alpha:&a2)
        return UIColor(red:r1+(r2-r1)*t,green:g1+(g2-g1)*t,blue:b1+(b2-b1)*t,alpha:1)
    }
}
