import SceneKit
import UIKit
import simd

struct Controls {
    var steer: Float = 0
    var gas: Float = 0
    var brake: Float = 0
    var drift = false
}

final class VehicleController {
    let chassis = SCNNode()
    let body: SCNPhysicsBody
    private(set) var vehicle: SCNPhysicsVehicle!
    var wheels = [SCNPhysicsVehicleWheel]()
    var plumes = [SCNParticleSystem]()
    var steering: Float = 0
    var speed: Float = 0
    var gear = 1
    var rpm: Float = 0
    var slide: Float = 0
    var driveSign: CGFloat = 1
    var calibrated = false
    let coach = SCNNode()

    init(_ scene: SCNScene) {
        let shape = SCNPhysicsShape(geometry: SCNBox(width: 1.84,height: 0.68,length: 4.28,chamferRadius: 0.12),options: nil)
        body = SCNPhysicsBody(type: .dynamic,shape: shape)
        // Kilograms. Keep the collision box low for stability over crests.
        body.mass = 1320
        body.damping = 0.025
        body.angularDamping = 0.42
        body.restitution = 0.08
        body.allowsResting = false
        body.categoryBitMask = 2
        body.contactTestBitMask = 4
        body.continuousCollisionDetectionThreshold = 0.35
        chassis.physicsBody = body
        chassis.addChildNode(coach)
        scene.rootNode.addChildNode(chassis)
        let rubber = finish(0x101215), alloy = finish(0x99a3ab,0.23,metal: 0.78)
        // Local +Z is the nose. The two front wheels are indices 0 and 1.
        for z: Float in [1.39,-1.36] {
            for x: Float in [-0.88,0.88] {
                let hub = SCNNode()
                hub.simdPosition = V(x,-0.25,z)
                chassis.addChildNode(hub)
                let tire = SCNCylinder(radius: 0.345,height: 0.26)
                tire.radialSegmentCount = 24
                tire.firstMaterial = rubber
                let node = SCNNode(geometry: tire)
                node.eulerAngles.z = .pi/2
                hub.addChildNode(node)
                let rim = SCNCylinder(radius: 0.235,height: 0.27)
                rim.firstMaterial = alloy
                node.addChildNode(SCNNode(geometry: rim))
                for i in 0..<5 {
                    box(hub,V(0.28,0.04,0.43),.zero,rubber).eulerAngles.x = Float(i)*Float.pi/5
                }
                let w = SCNPhysicsVehicleWheel(node: hub)
                w.connectionPosition = SCNVector3(x,0,z)
                w.axle = SCNVector3(-1,0,0)
                w.steeringAxis = SCNVector3(0,-1,0)
                w.radius = 0.345
                // Rest length in metres, maximum travel in centimetres.
                // More stiffness reduces squat. Damping controls rebound after bumps.
                w.suspensionRestLength = 0.32
                w.maximumSuspensionTravel = 18
                w.suspensionStiffness = 42
                w.suspensionCompression = 4.3
                w.suspensionDamping = 5.2
                w.maximumSuspensionForce = 12500
                w.frictionSlip = 1.85
                wheels.append(w)
            }
        }
        vehicle = SCNPhysicsVehicle(chassisBody: body,wheels: wheels)
        scene.physicsWorld.addBehavior(vehicle)
        if let model = asset("car") { coach.addChildNode(model) }
        else { buildBody(rubber,alloy) }
        for x: Float in [-0.87,0.87] {
            let n = SCNNode()
            n.simdPosition = V(x,-0.49,-1.68)
            chassis.addChildNode(n)
            let particles = SCNParticleSystem()
            particles.birthRate = 0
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
    private func buildBody(_ dark: SCNMaterial,_ metal: SCNMaterial) {
        let paint = finish(0xff4925,0.21,metal: 0.48), glass = finish(0x132236,0.12,metal: 0.45)
        let led = finish(0xfd1912)
        led.emission.contents = color(0xff1910)
        box(coach,V(1.79,0.59,4.36),V(0,0,0),paint,bevel: 0.19)
        box(coach,V(1.83,0.11,4.34),V(0,-0.25,0),dark,bevel: 0.05)
        box(coach,V(1.52,0.55,2.14),V(0,0.42,-0.19),glass,bevel: 0.26)
        box(coach,V(1.31,0.09,1.17),V(0,0.68,-0.25),paint,bevel: 0.04)
        box(coach,V(1.4,0.09,0.82),V(0,0.45,0.77),glass,bevel: 0.04).eulerAngles.x = 0.54
        box(coach,V(1.46,0.08,0.98),V(0,0.46,-1.13),glass,bevel: 0.03).eulerAngles.x = -0.45
        box(coach,V(1.76,0.07,0.3),V(0,0.48,-1.96),dark,bevel: 0.03)
        box(coach,V(1.58,0.21,0.08),V(0,0.03,-2.16),dark,bevel: 0.03)
        for s: Float in [-1,1] {
            box(coach,V(0.08,0.24,0.13),V(s*0.57,0.35,-1.97),metal)
            box(coach,V(0.62,0.07,0.055),V(s*0.45,0.06,-2.2),led,bevel: 0.02)
            box(coach,V(0.43,0.1,0.08),V(s*0.57,0.1,2.14),metal)
            box(coach,V(0.23,0.11,0.17),V(s*0.94,0.36,0.58),paint,bevel: 0.05)
            box(coach,V(0.21,0.1,0.15),V(s*0.59,-0.21,-2.17),metal,bevel: 0.04)
            for z: Float in [1.39,-1.36] {
                box(coach,V(0.36,0.26,1.02),V(s*0.8,0.18,z),paint,bevel: 0.11)
            }
        }
    }
    func reset(_ p: V,_ yaw: Float) {
        chassis.simdOrientation = simd_quatf(angle: yaw,axis: up)
        chassis.simdPosition = p+up*0.72
        body.clearAllForces()
        body.velocity = SCNVector3Zero
        body.angularVelocity = SCNVector4(0,1,0,0)
        body.resetTransform()
        steering = 0
        speed = 0
        for plume in plumes { plume.birthRate = 0; plume.reset() }
    }
    func update(_ input: Controls, dt: Float, grass: Bool) {
        let v = V(body.velocity)
        let q = chassis.presentation.simdOrientation
        let longitudinal = simd_dot(v,q.act(V(0,0,1)))
        let lateral = simd_dot(v,q.act(V(1,0,0)))
        speed = simd_length(v)
        if !calibrated && input.gas > 0.5 && abs(longitudinal) > 1 {
            if longitudinal < 0 { driveSign = -1 }
            calibrated = true
        }
        // 30 degrees at parking speed, about 7 degrees at 140 km/h.
        let target = input.steer * 0.53 / (1+speed*0.082)
        steering += (target-steering)*min(1,dt*7)
        let limits: [Float] = [14,24,35,46,57,72]
        gear = (limits.firstIndex { speed < $0 } ?? 5)+1
        rpm = min(1,speed/limits[gear-1]+input.gas*0.09)
        // Total thrust tapers from 9.2 kN. Split across the rear tires.
        let force = input.gas * 9200 * max(0,1-speed/72) * (grass ? 0.45 : 1)
        for i in 0..<4 {
            let rear = i >= 2
            wheels[i].frictionSlip = rear && input.drift ? 0.32 : (grass ? 0.82 : 1.85)
            vehicle.setSteeringAngle(rear ? 0 : CGFloat(steering),forWheelAt: i)
            vehicle.applyEngineForce(rear && !input.drift ? driveSign*CGFloat(force/2) : 0,forWheelAt: i)
            // Brake impulse per wheel. Forward bias prevents rear lock under normal braking.
            let brake = input.brake * (rear ? 55 : 85)
            vehicle.applyBrakingForce(rear && input.drift ? 145 : CGFloat(brake),forWheelAt: i)
        }
        body.applyForce(SCNVector3(-v*(grass ? 380 : speed*0.46)-up*(speed*speed*0.9)),asImpulse: false)
        slide = min(1,max(0,(abs(lateral)-1.7)/4)+(input.drift && speed > 5 ? 0.8 : 0))
        coach.eulerAngles.z = steering*min(0.2,speed*0.014)
        coach.eulerAngles.x = (input.brake*0.04-input.gas*0.018)*min(1,speed/4)
        for p in plumes {
            p.particleColor = (grass ? color(0xe1bf8e) : UIColor.white).withAlphaComponent(0.42)
            p.birthRate = grass && speed > 3 ? 38 : CGFloat(45*slide)
        }
    }
}
