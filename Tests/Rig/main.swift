import SceneKit
import simd
import Foundation

final class Driver: NSObject, SCNSceneRendererDelegate {
    let rig: VehicleRig
    let fps: Int
    let hills: Bool
    var low: Float = 10, high: Float = -10, peak: Float = 0
    var startSpeed: Float = 0, peakY: Float = 0, peakRoll: Float = 0, peakStep: Float = 0
    var y: Float = 0, lateral: Float = 0, endZ: Float = 0
    init(_ rig: VehicleRig,_ fps: Int,_ hills: Bool) { self.rig = rig; self.fps = fps; self.hills = hills }
    func renderer(_ renderer: SCNSceneRenderer, updateAtTime t: TimeInterval) {
        let time = t-1
        let turn: Float = time > 7 ? (hills ? 0.45 : 0.06)*cos(Float(time-7)*4) : 0
        rig.drive(Controls(steer:turn,gas:time>1 ? 1 : 0,brake:time<1 ? 1 : 0),dt:1/Float(fps),grass:false)
    }
    func renderer(_ renderer: SCNSceneRenderer, didSimulatePhysicsAtTime t: TimeInterval) {
        let time = t-1
        var p = rig.chassis.presentation.simdWorldPosition
        if hills { p.y -= elevation(p.z) }
        let v = SIMD3<Float>(rig.body.velocity)
        precondition(p.y.isFinite && v.z.isFinite)
        if abs(time-7)<0.001 { startSpeed = v.z }
        if time>2 {
            low = min(p.y,low)
            high = max(p.y,high)
            peak = max(peak,simd_length(v))
            peakY = max(peakY,abs(v.y))
            peakStep = max(peakStep,abs(p.y-y))
            lateral = max(lateral,abs(p.x))
            peakRoll = max(peakRoll,abs(rig.chassis.presentation.simdWorldUp.x))
        }
        y = p.y
        endZ = p.z
    }
}

func elevation(_ z: Float) -> Float { 1.5*(1-cos(z/30)) }

func exercise(_ car: CarSpec, _ fps: Int,_ hills: Bool) {
    let scene = SCNScene()
    let path = (-10...420).map { n -> SIMD3<Float> in
        let z = Float(n)*1.5
        return SIMD3<Float>(0,hills ? elevation(z) : 0,z)
    }
    RoadMesh.add(to:scene,path:path,sides:Array(repeating:SIMD3<Float>(1,0,0),count:path.count),loop:false)
    let rig = VehicleRig(scene,car)
    rig.reset(.zero,SIMD3<Float>(0,0,1))
    let camera = SCNNode()
    camera.camera = SCNCamera()
    camera.position = SCNVector3(0,6,18)
    scene.rootNode.addChildNode(camera)
    SCNTransaction.flush()
    let driver = Driver(rig,fps,hills)
    let renderer = SCNRenderer(device:nil,options:nil)
    renderer.delegate = driver
    renderer.pointOfView = camera
    renderer.scene = scene
    renderer.isPlaying = true
    SCNTransaction.flush()
    for frame in 0...(fps*10) { renderer.update(atTime:1+Double(frame)/Double(fps)) }
    let a = driver
    print("RIG \(car.id) \(fps)Hz hills=\(hills) y=\(a.low)...\(a.high) dy=\(a.peakStep) vy=\(a.peakY) forward=\(a.startSpeed) vmax=\(a.peak) roll=\(a.peakRoll) x=\(a.lateral) z=\(a.endZ)")
    fflush(stdout)
    precondition(a.startSpeed > 25 && a.peak > 35 && a.lateral > 0.15,"Stalled or no steering")
    precondition(a.low > 0.46 && a.high < 0.72 && a.peakRoll < 0.2,"Lost suspension support")
    precondition(a.peakStep < (hills ? 0.028 : 0.005),"Excessive heave")
}
for car in CarSpec.garage {
    for fps in [60,30] {
        exercise(car,fps,false)
        exercise(car,fps,true)
    }
}

// Steer around the production route using a test-only lookahead controller.
final class CircuitCheck: NSObject, SCNSceneRendererDelegate {
    let rig: VehicleRig
    let path = RoadMesh.circuit()
    let fps: Int
    var index = 0
    var maxError: Float = 0, minHeight: Float = 1, maxHeight: Float = 0
    var sign: Float = 1
    init(scene: SCNScene,car: CarSpec,fps: Int) {
        self.fps = fps
        rig = VehicleRig(scene,car)
        super.init()
        let sides = path.indices.map { i -> SIMD3<Float> in
            let tangent = point(i+1)-point(i-1)
            return simd_normalize(simd_cross(SIMD3<Float>(0,1,0),tangent))
        }
        RoadMesh.add(to:scene,path:path,sides:sides,loop:true)
        rig.reset(path[0],SIMD3<Float>(0,0,1))
    }
    func point(_ i: Int) -> SIMD3<Float> { path[(i+path.count)%path.count] }
    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        let node = rig.chassis.presentation
        let p = node.simdWorldPosition
        let v = simd_length(SIMD3<Float>(rig.body.velocity))
        let target = node.simdOrientation.inverse.act(point(index+8)-p)
        let angle = atan2(target.x,target.z)
        let active = time > 2
        let error = 17-v
        rig.drive(Controls(steer:bound(sign*1.55*angle,-1,1),gas:active ? bound(error*0.52) : 0,
                           brake:active ? bound(-error*0.4) : 1),dt:1/Float(fps),grass:false)
    }
    func renderer(_ renderer: SCNSceneRenderer,didSimulatePhysicsAtTime t: TimeInterval) {
        let p = rig.chassis.presentation.simdWorldPosition
        let start = index
        for i in start...(start+4) {
            if simd_distance_squared(p,point(i)) < simd_distance_squared(p,point(index)) { index = i }
        }
        let tangent = simd_normalize(point(index+1)-point(index-1))
        let delta = p-point(index)
        let h = delta.y - tangent.y*simd_dot(delta,tangent)
        minHeight = min(h,minHeight)
        maxHeight = max(h,maxHeight)
        maxError = max(maxError,simd_length(delta))
    }
}
func circuit(_ spec: CarSpec,_ fps: Int) {
    let scene = SCNScene()
    let check = CircuitCheck(scene:scene,car:spec,fps:fps)
    let camera = SCNNode()
    camera.camera = SCNCamera()
    scene.rootNode.addChildNode(camera)
    SCNTransaction.flush()
    let renderer = SCNRenderer(device:nil,options:nil)
    renderer.scene = scene
    renderer.pointOfView = camera
    renderer.delegate = check
    renderer.isPlaying = true
    SCNTransaction.flush()
    for frame in 0...(fps*80) {
        renderer.update(atTime:1+Double(frame)/Double(fps))
        if check.index >= check.path.count || check.maxError > 10 { break }
    }
    print("CIRCUIT \(spec.id) \(fps)Hz segments=\(check.index) maxOffset=\(check.maxError) height=\(check.minHeight)...\(check.maxHeight)")
    fflush(stdout)
    precondition(check.index>=check.path.count && check.maxError < 6 && check.minHeight > 0.4 && check.maxHeight < 0.78,"Circuit tracking failed")
}
for spec in CarSpec.garage { circuit(spec,60); circuit(spec,30) }
