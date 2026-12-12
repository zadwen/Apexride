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
