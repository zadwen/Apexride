import SceneKit
import simd

enum Layer {
    static let road = 1, car = 2, rail = 4
}

final class VehicleRig {
    let chassis = SCNNode()
    let body: SCNPhysicsBody
    let spec: CarSpec
    let wheels: [SCNPhysicsVehicleWheel]
    let hubs: [SCNNode]
    let vehicle: SCNPhysicsVehicle
    var dynamics = Dynamics()
    static let rideHeight: Float = 0.586
    static let step = 1.0/120.0
    init(_ scene: SCNScene,_ car: CarSpec) {
        spec = car
        scene.physicsWorld.timeStep = Self.step
        let shape = SCNBox(width:CGFloat(car.width-0.08),height:0.52,length:CGFloat(car.length-0.14),chamferRadius:0.08)
        body = SCNPhysicsBody(type:.dynamic,shape:SCNPhysicsShape(geometry:shape,options:nil))
        body.mass = CGFloat(car.kg)
        body.restitution = 0.015
        body.friction = 0.22
        body.damping = 0.018
        body.angularDamping = 0.52
        body.allowsResting = false
        body.categoryBitMask = Layer.car
        // The four wheel rays support the car. Sweeping the body against road
        // triangles also produced upward impulses near 21.6 m/s in the rig.
        body.collisionBitMask = Layer.rail
        body.contactTestBitMask = Layer.rail
        // Native CCD is sphere-only. The actual box also uses a swept rail guard.
        body.continuousCollisionDetectionThreshold = 0.18
        chassis.physicsBody = body
        scene.rootNode.addChildNode(chassis)
        var nodes = [SCNNode](), tires = [SCNPhysicsVehicleWheel]()
        for z in [car.wheelbase/2,-car.wheelbase/2] {
            for x in [0.135-car.width/2,car.width/2-0.135] {
                let hub = SCNNode()
                hub.simdPosition = SIMD3<Float>(x,Dynamics.radius-Self.rideHeight,z)
                chassis.addChildNode(hub)
                nodes.append(hub)
                let w = SCNPhysicsVehicleWheel(node:hub)
                w.connectionPosition = SCNVector3(SIMD3<Float>(x,0,z))
                w.axle = SCNVector3(-1,0,0)
                w.steeringAxis = SCNVector3(0,-1,0)
                w.radius = CGFloat(Dynamics.radius)
                // Four supported corners at rest. Lower spring rate and cap the
                // largest rebound impulse to avoid launching the chassis on crests.
                w.suspensionRestLength = 0.32
                w.maximumSuspensionTravel = 14
                w.suspensionStiffness = 31
                w.suspensionCompression = 4.5
                w.suspensionDamping = 5.6
                w.maximumSuspensionForce = CGFloat(car.kg*7.25)
                w.frictionSlip = CGFloat(car.grip)
                tires.append(w)
            }
        }
        hubs = nodes
        wheels = tires
        vehicle = SCNPhysicsVehicle(chassisBody:body,wheels:tires)
        scene.physicsWorld.addBehavior(vehicle)
    }
    func reset(_ position: SIMD3<Float>,_ direction: SIMD3<Float>) {
        dynamics = Dynamics()
        let yaw = atan2(direction.x,direction.z)
        let pitch = -asin(bound(direction.y,-1,1))
        chassis.simdOrientation = simd_quatf(angle:yaw,axis:SIMD3(0,1,0))*simd_quatf(angle:pitch,axis:SIMD3(1,0,0))
        chassis.simdPosition = position+SIMD3(0,Self.rideHeight+0.012,0)
        body.clearAllForces()
        body.velocity = SCNVector3Zero
        body.angularVelocity = SCNVector4(0,1,0,0)
        body.resetTransform()
        for i in 0..<4 {
            vehicle.setSteeringAngle(0,forWheelAt:i)
            vehicle.applyBrakingForce(0,forWheelAt:i)
            vehicle.applyEngineForce(0,forWheelAt:i)
            wheels[i].frictionSlip = CGFloat(spec.grip)
        }
    }

    // Called once before simulation. SceneKit handles the fixed substeps and
    // integrates forces, so engine newtons must not be multiplied by dt again.
    func drive(_ input: Controls,dt: Float,grass: Bool) {
        let velocity = SIMD3<Float>(body.velocity)
        let q = chassis.presentation.simdOrientation
        let local = q.inverse.act(velocity)
        let force = dynamics.update(input,car:spec,speed:local.z,lateral:local.x,grass:grass,dt:dt)
        let d = dynamics
        let base = spec.grip*(1-0.51*d.dirt)
        let load = spec.kg*9.81/4
        let lateral = Dynamics.lateralForce(d.slip,load:load,mu:base)
        let use = abs(lateral)/(base*load)
        let grip = base*(1-0.15*use)
        for i in 0..<4 {
            let rear = i >= 2
            let target = rear ? grip*(1-0.73*d.drift) : grip
            let old = Float(wheels[i].frictionSlip)
            if abs(old-target) > 0.002 {
                wheels[i].frictionSlip = CGFloat(old+(target-old)*blend(16,dt))
            }
            vehicle.setSteeringAngle(rear ? 0 : CGFloat(d.steering),forWheelAt:i)
            vehicle.applyEngineForce(rear ? CGFloat(force/2) : 0,forWheelAt:i)
            let brake = d.brake*(rear ? 32 : 48)+(rear ? 72*d.drift : 0)
            vehicle.applyBrakingForce(CGFloat(brake),forWheelAt:i)
        }
        // Horizontal drag only. Vertical velocity is for the springs to damp.
        let flat = SIMD3<Float>(velocity.x,0,velocity.z)
        let speed = simd_length(flat)
        let drag = -flat*(speed*0.39+175*d.dirt)
        let downforce = min(speed*speed*0.43,spec.kg*1.9)
        body.applyForce(SCNVector3(drag-SIMD3<Float>(0,downforce,0)),asImpulse:false)
    }
}

enum RoadMesh {
    static let sampleCount = 720
    static func circuit() -> [SIMD3<Float>] {
        let count = sampleCount
        var path = [SIMD3<Float>]()
        for i in 0..<count {
            let a = 2 * Float.pi * Float(i) / Float(count)
            let r: Float = 162 + 23*cos(3*a) + 11*cos(5*a)
            path.append(SIMD3<Float>(r*cos(a)-196, 4*(1-cos(2*a)) + 2*(1-cos(3*a)), 0.83*r*sin(a)))
        }
        return path
    }

    // One welded mesh from shoulder to shoulder. Each visual strip used to
    // be a separate collision body with a seam right under the outside wheel.
    static func add(to scene: SCNScene, path: [SIMD3<Float>], sides: [SIMD3<Float>], loop: Bool) {
        let count = path.count
        var points = [SCNVector3](), indices = [Int32]()
        let widths: [Float] = [-11,-8,-6,-4,-2,0,2,4,6,8,11]
        for i in path.indices {
            for x in widths { points.append(SCNVector3(path[i]+sides[i]*x)) }
            if i == count-1 && !loop { break }
            for j in 0..<(widths.count-1) {
                let a = Int32(i*widths.count+j)
                let b = Int32(((i+1)%count)*widths.count+j)
                indices += [a,b,a+1,b,b+1,a+1]
            }
        }
        let mesh = SCNGeometry(sources:[SCNGeometrySource(vertices:points)],elements:[SCNGeometryElement(indices:indices,primitiveType:.triangles)])
        let shape = SCNPhysicsShape(geometry:mesh,options:[.type:SCNPhysicsShape.ShapeType.concavePolyhedron])
        let floor = SCNNode()
        floor.name = "road"
        let body = SCNPhysicsBody(type:.static,shape:shape)
        body.categoryBitMask = Layer.road
        body.collisionBitMask = Layer.car | Layer.road
        body.restitution = 0
        floor.physicsBody = body
        scene.rootNode.addChildNode(floor)
    }

}
