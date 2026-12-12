import SceneKit
import simd
import Foundation

final class Driver: NSObject, SCNSceneRendererDelegate {
    let rig: VehicleRig
    let fps: Int
    var low: Float = 10, high: Float = -10, peak: Float = 0
    var startSpeed: Float = 0, peakY: Float = 0, peakRoll: Float = 0, peakStep: Float = 0
    var y: Float = 0, lateral: Float = 0, endZ: Float = 0
    init(_ rig: VehicleRig,_ fps: Int) { self.rig = rig; self.fps = fps }
    func renderer(_ renderer: SCNSceneRenderer, updateAtTime t: TimeInterval) {
        let time = t-1
        let turn: Float = time > 7 ? 0.06*sin(Float(time-7)*2) : 0
        rig.drive(Controls(steer:turn,gas:time>1 ? 1 : 0,brake:time<1 ? 1 : 0),dt:1/Float(fps),grass:false)
    }
    func renderer(_ renderer: SCNSceneRenderer, didSimulatePhysicsAtTime t: TimeInterval) {
        let time = t-1
        let p = rig.chassis.presentation.simdWorldPosition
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

func exercise(_ car: CarSpec, _ fps: Int,_ k: CGFloat, _ c: CGFloat,_ d: CGFloat) {
    let scene = SCNScene()
    let path = (-10...420).map { SIMD3<Float>(0,0,Float($0)*1.5) }
    RoadMesh.add(to:scene,path:path,sides:Array(repeating:SIMD3<Float>(1,0,0),count:path.count),loop:false)
    let rig = VehicleRig(scene,car)
    if k == 42 { rig.body.continuousCollisionDetectionThreshold = 0 }
    else { rig.body.collisionBitMask = Layer.rail }
    for w in rig.wheels {
        w.suspensionStiffness = 31
        w.suspensionCompression = c
        w.suspensionDamping = d
    }
    rig.reset(.zero,SIMD3<Float>(0,0,1))
    let camera = SCNNode()
    camera.camera = SCNCamera()
    camera.position = SCNVector3(0,6,18)
    scene.rootNode.addChildNode(camera)
    SCNTransaction.flush()
    let driver = Driver(rig,fps)
    let renderer = SCNRenderer(device:nil,options:nil)
    renderer.delegate = driver
    renderer.pointOfView = camera
    renderer.scene = scene
    renderer.isPlaying = true
    SCNTransaction.flush()
    for frame in 0...(fps*10) { renderer.update(atTime:1+Double(frame)/Double(fps)) }
    let a = driver
    print("RIG \(car.id) \(fps)Hz k=\(k) c=\(c) d=\(d) y=\(a.low)...\(a.high) dy=\(a.peakStep) vy=\(a.peakY) forward=\(a.startSpeed) vmax=\(a.peak) roll=\(a.peakRoll) x=\(a.lateral) z=\(a.endZ)")
    fflush(stdout)
}
for car in CarSpec.garage {
    for fps in [60,30] {
        exercise(car,fps,31,4.5,5.6)
        exercise(car,fps,42,4.5,5.6)
    }
}
