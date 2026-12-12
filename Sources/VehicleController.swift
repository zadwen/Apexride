import SceneKit
import UIKit
import simd

final class VehicleController {
    let rig: VehicleRig
    let coach: SCNNode
    private let contactShade = SCNNode()
    private var plumes = [SCNParticleSystem]()
    private var lights: [SCNMaterial] = []
    private var brightness: CGFloat = 0.63
    private var previous = V.zero
    private var filtered = V.zero
    private var wasDirt = false
    private(set) var speed: Float = 0
    private(set) var slide: Float = 0
    // SceneKit has no public wheel rollInfluence property. This gain only
    // moves the cosmetic shell. Wheel transforms always belong to SceneKit.
    private let rollInfluence: Float = 0.58

    init(_ scene: SCNScene,spec: CarSpec,detailed: Bool) {
        (rig,coach) = CarLoader.install(spec,in:scene,detailed:detailed)
        coach.enumerateChildNodes { node,_ in
            for lamp in node.geometry?.materials ?? [] where lamp.name == "brakeLED" {
                self.lights.append(lamp)
            }
        }
        // A soft contact shadow anchors tires even in the shadow-free Eco mode.
        let shade = SCNPlane(width:CGFloat(spec.width+0.56),height:CGFloat(spec.length+0.4))
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.writesToDepthBuffer = false
        material.diffuse.contents = UIGraphicsImageRenderer(size:CGSize(width:96,height:144)).image { ctx in
            for i in 0..<16 {
                UIColor.black.withAlphaComponent(0.064).setFill()
                let rect = CGRect(x:0,y:0,width:96,height:144).insetBy(dx:CGFloat(i),dy:CGFloat(i))
                ctx.cgContext.addPath(UIBezierPath(roundedRect:rect,cornerRadius:22).cgPath)
                ctx.cgContext.fillPath()
            }
        }
        shade.firstMaterial = material
        contactShade.geometry = shade
        contactShade.castsShadow = false
        contactShade.renderingOrder = 2
        scene.rootNode.addChildNode(contactShade)
        for x in [0.135-spec.width/2,spec.width/2-0.135] {
            let n = SCNNode()
            n.simdPosition = V(x,-0.49,-spec.wheelbase/2-0.3)
            rig.chassis.addChildNode(n)
            let particles = SCNParticleSystem()
            particles.birthRate = 0
            particles.particleColor = UIColor.white.withAlphaComponent(0.43)
            particles.loops = true
            particles.particleLifeSpan = 0.47
            particles.particleSize = 0.44
            particles.particleSizeVariation = 0.21
            particles.particleVelocity = 1.6
            particles.spreadingAngle = 55
            particles.emittingDirection = SCNVector3(0,1,-1)
            particles.isLocal = false
            particles.blendMode = .alpha
            particles.particleImage = UIGraphicsImageRenderer(size: CGSize(width: 48,height: 48)).image { ctx in
                for i in 0..<21 {
                    UIColor.white.withAlphaComponent(0.08).setFill()
                    ctx.cgContext.fillEllipse(in: CGRect(x: 0,y: 0,width: 48,height: 48).insetBy(dx: CGFloat(i),dy: CGFloat(i)))
                }
            }
            n.addParticleSystem(particles)
            plumes.append(particles)
        }
    }
    func reset(_ p: V,_ direction: V) {
        rig.reset(p,direction)
        speed = 0
        slide = 0
        previous = .zero
        filtered = .zero
        coach.simdOrientation = simd_quatf(angle:0,axis:up)
        for plume in plumes { plume.birthRate = 0; plume.reset() }
    }

    // Sweep the projected half-extents of the entire oriented box along the
    // local track normal. A contact impulse removes only outgoing speed.
    // Never teleport the dynamic chassis or force its vertical position.
    func guardRail(_ offset: Float,side: V,dt: Float) -> Bool {
        let outward = offset < 0 ? -side : side
        let v = simd_dot(V(rig.body.velocity),outward)
        guard v > 0.05 && abs(offset) > 4 else { return false }
        let q = rig.chassis.presentation.simdOrientation
        let axes = simd_abs(q.inverse.act(outward))
        let extent = (axes.x*rig.spec.width+axes.z*rig.spec.length)/2
        let gap = max(0,10.48-abs(offset)-extent)
        let allowed = gap/max(dt,Float(VehicleRig.step))
        guard v > allowed else { return false }
        let lost = v-allowed
        rig.body.applyForce(SCNVector3(-outward*(rig.spec.kg*lost)),asImpulse:true)
        return lost > 1.6
    }
    func afterPhysics(dt: Float,grass: Bool,road: V,tangent: V,side: V) {
        let normal = simd_normalize(simd_cross(tangent,side))
        let p = rig.chassis.presentation.simdWorldPosition
        let height = simd_dot(p-road,normal)
        contactShade.simdPosition = p-normal*(height-0.038)
        let heading = rig.chassis.presentation.simdOrientation.act(V(0,0,1))
        let cross = simd_normalize(simd_cross(normal,heading))
        let forward = simd_cross(cross,normal)
        contactShade.simdOrientation = simd_quatf(simd_float3x3(columns:(cross,-forward,normal)))
        contactShade.opacity = CGFloat(bound(1.68-height*1.13))
        let v = V(rig.body.velocity)
        speed = simd_length(v)
        let local = rig.chassis.presentation.simdOrientation.inverse
        let raw = local.act((v-previous)/max(dt,0.008))
        previous = v
        let limited = simd_clamp(raw,V(repeating:-13),V(repeating:13))
        filtered += (limited-filtered)*blend(7,dt)
        coach.eulerAngles = SCNVector3(-filtered.z*0.002,0,filtered.x*0.005*rollInfluence)
        let state = rig.dynamics
        let target = CGFloat(0.63+3.8*max(state.brake,state.drift))
        if abs(target-brightness)>0.008 {
            brightness = target
            for lamp in lights { lamp.emission.intensity = target }
        }
        slide = bound((abs(state.slip)-0.065)*4+state.drift*0.73)*bound(speed/7)
        for p in plumes {
            if grass != wasDirt {
                p.particleColor = (grass ? color(0xe1bf8e) : UIColor.white).withAlphaComponent(0.43)
            }
            p.birthRate = grass && speed > 3 ? 28 : CGFloat(35*slide)
        }
        wasDirt = grass
    }
}

struct ChaseCamera {
    private var focus = V.zero
    private var yaw: Float = 0
    private var distance: Float = 6.8
    private var initialized = false
    mutating func follow(_ node: SCNNode,position p: V,forward f: V,speed: Float,dt: Float) {
        let desired = atan2(f.x,f.z)
        if !initialized { focus = p; yaw = desired; initialized = true }
        // Shortest arc across +/- pi. Ignore chassis roll and isolate suspension travel.
        let error = atan2(sin(desired-yaw),cos(desired-yaw))
        yaw += error*blend(8,dt)
        distance += (6.8+speed*0.012-distance)*blend(4,dt)
        let rates = V(blend(27,dt),blend(7,dt),blend(27,dt))
        focus += (p-focus)*rates
        let heading = V(sin(yaw),0,cos(yaw))
        node.simdPosition = focus-heading*distance+up*2.62
        node.look(at:SCNVector3(focus+heading*4+up*0.5))
    }
}
