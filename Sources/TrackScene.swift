import SceneKit
import UIKit
import simd

typealias V = SIMD3<Float>
let up = V(0,1,0)
func color(_ hex: Int) -> UIColor {
    UIColor(red: CGFloat(hex >> 16)/255, green: CGFloat((hex >> 8)&255)/255,
            blue: CGFloat(hex&255)/255, alpha: 1)
}
func finish(_ hex: Int, _ roughness: CGFloat = 0.75, metal: CGFloat = 0) -> SCNMaterial {
    let m = SCNMaterial()
    m.lightingModel = .physicallyBased
    m.diffuse.contents = color(hex)
    m.metalness.contents = metal
    m.roughness.contents = roughness
    return m
}
@discardableResult
func box(_ parent: SCNNode, _ size: V, _ p: V, _ m: SCNMaterial, bevel: CGFloat = 0) -> SCNNode {
    let g = SCNBox(width: CGFloat(size.x), height: CGFloat(size.y), length: CGFloat(size.z), chamferRadius: bevel)
    g.firstMaterial = m
    let n = SCNNode(geometry: g)
    n.simdPosition = p
    parent.addChildNode(n)
    return n
}
func asset(_ name: String) -> SCNNode? {
    let urls = ["scn","usdz"].compactMap { Bundle.main.url(forResource: name,withExtension: $0) }
    guard let url = urls.first,
          let scene = try? SCNScene(url: url, options: nil) else { return nil }
    let holder = SCNNode()
    for node in scene.rootNode.childNodes { holder.addChildNode(node.clone()) }
    holder.enumerateChildNodes { node, _ in
        node.physicsBody = nil
        node.camera = nil
        node.light = nil
    }
    return holder
}

final class TrackScene {
    let scene = SCNScene()
    let camera = SCNNode()
    let sun = SCNNode()
    let count = 480
    var path = [V]()
    var sides = [V]()
    var distances: [Float] = [0]
    var length: Float { distances.last! }
    init() {
        for i in 0..<count {
            let a = 2 * Float.pi * Float(i) / Float(count)
            let r: Float = 162 + 23*cos(3*a) + 11*cos(5*a)
            path.append(V(r*cos(a)-196, 4*(1-cos(2*a)) + 2*(1-cos(3*a)), 0.83*r*sin(a)))
        }
        for i in 0..<count {
            sides.append(simd_normalize(simd_cross(up, tangent(i))))
            distances.append(distances[i]+simd_distance(path[i], path[(i+1)%count]))
        }
        let root = scene.rootNode
        scene.physicsWorld.timeStep = 1.0/120
        scene.physicsWorld.gravity = SCNVector3(0,-9.81,0)
        let sky = color(0x94c9ea)
        scene.background.contents = sky
        scene.fogColor = sky
        scene.fogStartDistance = 105
        scene.fogEndDistance = 245
        let env = UIGraphicsImageRenderer(size: CGSize(width: 256,height: 128)).image { ctx in
            for (y,c) in [(0,0x94c9ea),(47,0xffffff),(64,0x716e60)] {
                color(c).setFill()
                ctx.fill(CGRect(x: 0,y: CGFloat(y),width: 256,height: 128))
            }
        }
        scene.lightingEnvironment.contents = env
        scene.lightingEnvironment.intensity = 0.72
        let light = SCNLight()
        light.type = .directional
        light.intensity = 1350
        light.shadowMapSize = CGSize(width: 1024,height: 1024)
        light.shadowSampleCount = 4
        light.orthographicScale = 30
        light.zNear = 1
        light.zFar = 110
        light.shadowColor = UIColor.black.withAlphaComponent(0.45)
        sun.light = light
        root.addChildNode(sun)
        camera.camera = SCNCamera()
        camera.camera?.zNear = 0.08
        camera.camera?.zFar = 265
        camera.camera?.fieldOfView = 68
        root.addChildNode(camera)
        let white = finish(0xf6f5e6), red = finish(0xff4425)
        let grass = finish(0x839555)
        let asphalt = finish(0x34373a,0.92)
        // Generate a small repeating aggregate map once. The mip chain limits shimmer.
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        let grain = UIGraphicsImageRenderer(size: CGSize(width: 128,height: 128),format: fmt).image { ctx in
            var state: UInt32 = 2347
            for y in 0..<128 {
                for x in 0..<128 {
                    state = state &* 1664525 &+ 1013904223
                    let g = CGFloat(state >> 24)/2550 + 0.16
                    ctx.cgContext.setFillColor(red: g,green: g+0.01,blue: g+0.025,alpha: 1)
                    ctx.cgContext.fill(CGRect(x: CGFloat(x),y: CGFloat(y),width: 1,height: 1))
                }
            }
        }
        asphalt.diffuse.contents = grain
        asphalt.diffuse.wrapS = .repeat
        asphalt.diffuse.wrapT = .repeat
        asphalt.diffuse.mipFilter = .linear
        strip(-6,6,0,0,asphalt,solid: true)
        for s: Float in [-1,1] {
            strip(6*s,11*s,0,0,grass,solid: true)
            strip(11*s,23*s,0,-1,grass)
            strip(5.68*s,5.85*s,0.025,0.025,white)
            strip(5.9*s,6.55*s,0.018,0.018,white)
            strip(5.9*s,6.55*s,0.032,0.032,red, alternating: true)
            strip(10.5*s,10.5*s,-0.1,1.05,finish(0x89959a,0.4,metal: 0.45),solid: true)
            strip(10.35*s,10.65*s,1.05,1.05,white)
        }
        strip(-0.07,0.07,0.025,0.025,white,alternating: true)
        box(root,V(700,1,700),V(-196,-1.6,0),grass)
        let decor = SCNNode()
        for i in 0..<24 {
            for j in 0..<2 {
                box(decor,V(0.5,0.025,0.5),V(Float(i)*0.5-5.75,0.025,Float(j)*0.5),
                    (i+j)%2 == 0 ? white : finish(0x111111))
            }
        }
        let forest = finish(0x245944), bark = finish(0x54382b)
        for i in stride(from: 0,to: count,by: 5) {
            let p = path[i]+sides[i]*(i%2 == 0 ? 15 : -16)
            box(decor,V(0.45,4,0.45),p+up,bark)
            let cone = SCNCone(topRadius: 0.12,bottomRadius: 2,height: CGFloat(5+i%4))
            cone.radialSegmentCount = 8
            cone.firstMaterial = forest
            let tree = SCNNode(geometry: cone)
            tree.simdPosition = p+up*4
            decor.addChildNode(tree)
        }
        for i in [8, 146, 316] {
            let stand = SCNNode()
            stand.simdPosition = path[i]+sides[i]*16
            stand.eulerAngles.y = yaw(i)
            decor.addChildNode(stand)
            for j in 0..<7 {
                let h = Float(j)*0.55
                box(stand,V(0.95,h+2,19),V(Float(j)-3,h/2-0.5,0), j%2 == 0 ? red : white)
            }
            for z: Float in [-9,9] { box(stand,V(0.3,9,0.3),V(3,3,z),white) }
            box(stand,V(9,0.28,21),V(0,7.5,0),white)
        }
        for x: Float in [-7,7] { box(decor,V(0.4,6,0.4),V(x,3,0),white) }
        box(decor,V(14.5,0.9,0.5),V(0,6,0),red)
        root.addChildNode(decor.flattenedClone())
        if let extra = asset("track") { root.addChildNode(extra) }
    }
    func tangent(_ i: Int) -> V {
        simd_normalize(path[(i+1)%count]-path[(i+count-1)%count])
    }
    func yaw(_ i: Int) -> Float { let t = tangent(i); return atan2(t.x,t.z) }

    // Shared vertices across adjacent segments keep the tire raycasts on a continuous surface.
    private func strip(_ a: Float,_ b: Float,_ h: Float,_ k: Float,_ m: SCNMaterial,
                       solid: Bool = false, alternating: Bool = false) {
        var vertices = [SCNVector3](), normals = [SCNVector3](), indices = [Int32]()
        for i in 0..<count {
            let edge = sides[i]*(b-a)+up*(k-h)
            let reverse = b < a || (a == b && a < 0)
            let n = simd_normalize(simd_cross(tangent(i),edge)) * (reverse ? -1 : 1)
            vertices.append(SCNVector3(path[i]+sides[i]*a+up*h))
            vertices.append(SCNVector3(path[i]+sides[i]*b+up*k))
            normals += [SCNVector3(n),SCNVector3(n)]
            if alternating && i%2 == 1 { continue }
            let u = Int32(i*2), v = Int32(((i+1)%count)*2)
            indices += reverse ? [u,u+1,v,v,u+1,v+1] : [u,v,u+1,v,v+1,u+1]
        }
        var sources = [SCNGeometrySource(vertices: vertices),SCNGeometrySource(normals: normals)]
        if m.diffuse.contents is UIImage {
            var uv = [CGPoint]()
            for i in 0..<count {
                let t = CGFloat(i)/2
                uv.append(CGPoint(x: 0,y: t))
                uv.append(CGPoint(x: 3,y: t))
            }
            sources.append(SCNGeometrySource(textureCoordinates: uv))
        }
        let g = SCNGeometry(sources: sources,
                            elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
        m.isDoubleSided = true
        g.firstMaterial = m
        let node = SCNNode(geometry: g)
        node.castsShadow = false
        if solid {
            let shape = SCNPhysicsShape(geometry: g,options: [.type: SCNPhysicsShape.ShapeType.concavePolyhedron])
            node.physicsBody = SCNPhysicsBody(type: .static,shape: shape)
            if a == b { node.name = "rail"; node.physicsBody?.categoryBitMask = 4 }
        }
        scene.rootNode.addChildNode(node)
    }
}
