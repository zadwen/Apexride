import SceneKit
import simd
import Foundation

// Exercise the production wheel rig without a camera, UI or artwork.
// Use update(atTime:) so a macOS runner doesn't need a visible window.
func exercise(_ car: CarSpec, _ fps: Int) {
    let scene = SCNScene()
    let road = SCNNode(geometry:SCNBox(width:1600,height:1,length:1600,chamferRadius:0))
    road.position = SCNVector3(0,-0.5,0)
    road.physicsBody = SCNPhysicsBody(type:.static,shape:nil)
    road.physicsBody!.categoryBitMask = Layer.road
    scene.rootNode.addChildNode(road)
    let rig = VehicleRig(scene,car)
    rig.reset(.zero,SIMD3<Float>(0,0,1))
    let camera = SCNNode()
    camera.camera = SCNCamera()
    camera.position = SCNVector3(0,6,18)
    scene.rootNode.addChildNode(camera)
    SCNTransaction.flush()
    let renderer = SCNRenderer(device:nil,options:nil)
    renderer.pointOfView = camera
    renderer.scene = scene
    renderer.isPlaying = true
    SCNTransaction.flush()
    renderer.update(atTime:1)
    print("Initial pose",rig.chassis.simdPosition,rig.chassis.presentation.simdPosition,"device",renderer.device?.name ?? "none")
    var low: Float = 10, high: Float = -10, peak: Float = 0
    var startSpeed: Float = 0, peakY: Float = 0
    for frame in 1...(fps*10) {
        let time = Double(frame)/Double(fps)
        let turn: Float = time > 7 ? 0.2*sin(Float(time-7)*2) : 0
        rig.drive(Controls(steer:turn,gas:time>1 ? 1 : 0,brake:time<1 ? 1 : 0),dt:1/Float(fps),grass:false)
        SCNTransaction.flush()
        renderer.update(atTime:1+time)
        let p = rig.chassis.presentation.simdWorldPosition
        let v = SIMD3<Float>(rig.body.velocity)
        precondition(p.y.isFinite && v.z.isFinite)
        if frame == fps { print("Settled",p,v) }
        if frame == 7*fps { startSpeed = v.z }
        if time>2 {
            low = min(p.y,low)
            high = max(p.y,high)
            peak = max(peak,simd_length(v))
            peakY = max(peakY,abs(v.y))
        }
    }
    print("RIG \(car.id) \(fps)Hz height=\(low)...\(high) peakVertical=\(peakY) forward=\(startSpeed) peak=\(peak)")
    fflush(stdout)
    precondition(startSpeed > 10 && low > 0.38 && high-low < 0.10 && peakY < 1.2,"Unstable or stalled chassis")
}
for car in CarSpec.garage {
    for fps in [60,30] { exercise(car,fps) }
}
