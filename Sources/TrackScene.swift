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
    let fill = SCNNode()
    private var lastLight: Double = -1
    let count = RoadMesh.sampleCount
    var path = [V]()
    var sides = [V]()
    var distances: [Float] = [0]
    var length: Float { distances.last! }
    init() {
        path = RoadMesh.circuit()
        for i in 0..<count {
            sides.append(simd_normalize(simd_cross(up, tangent(i))))
            distances.append(distances[i]+simd_distance(path[i], path[(i+1)%count]))
        }
        let root = scene.rootNode
        scene.physicsWorld.timeStep = VehicleRig.step
        scene.physicsWorld.gravity = SCNVector3(0,-9.81,0)
        let sky = color(0x94c9ea)
        scene.background.contents = sky
        scene.fogColor = sky
        scene.fogStartDistance = 105
        scene.fogEndDistance = 245
        if let url = Bundle.main.url(forResource:"Ridge",withExtension:"hdr") {
            scene.lightingEnvironment.contents = url
            scene.background.contents = url
        }
        scene.lightingEnvironment.intensity = 0.64
        let ambient = SCNLight()
        ambient.type = .ambient
        ambient.color = color(0xc7dcff)
        ambient.intensity = 155
        fill.light = ambient
        root.addChildNode(fill)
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
        camera.camera?.zNear = 0.4
        camera.camera?.zFar = 250
        camera.camera?.fieldOfView = 68
        root.addChildNode(camera)
        let white = finish(0xf6f5e6), red = finish(0xff4425)
        let grass = finish(0x839555)
        let asphalt = finish(0x34373a,0.92)
        asphalt.diffuse.contents = Self.paving
        asphalt.diffuse.maxAnisotropy = 4
        asphalt.diffuse.wrapS = .repeat
        asphalt.diffuse.wrapT = .repeat
        asphalt.diffuse.mipFilter = .linear
        strip(-6,6,0,0,asphalt)
        RoadMesh.add(to:scene,path:path,sides:sides,loop:true)
        for s: Float in [-1,1] {
            strip(6*s,11*s,0,0,grass)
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
        addForest()
        // Distinct crash-bar profiles, reflector posts and distance boards.
        let steel = finish(0xbbc8d1,0.38,metal:0.51)
        let graphite = finish(0x28343c)
        for side: Float in [-1,1] {
            for y: Float in [0.24,0.62,0.96] {
                strip(10.466*side,10.466*side,y,y+0.058,steel)
            }
            for i in stride(from:0,to:count,by:6) {
                let base = path[i]+sides[i]*(10.54*side)
                box(decor,V(0.16,1.29,0.16),base+up*0.58,graphite)
                box(decor,V(0.18,0.118,0.18),base+up*1.215,i%18 == 0 ? red : white)
            }
        }
        for i in [12, 219, 474] {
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
        // High-contrast chevrons on the outside of bends and festival flags.
        let acid = finish(0xd6ff3a), night = finish(0x132035)
        for i in stride(from:0,to:count,by:12) {
            let ahead = tangent((i+10)%count)
            let bend = simd_dot(sides[i],ahead)
            let sign: Float = bend > 0 ? -1 : 1
            let marker = SCNNode()
            marker.simdPosition = path[i]+sides[i]*sign*11.2
            marker.eulerAngles.y = yaw(i)-sign*0.62
            decor.addChildNode(marker)
            box(marker,V(0.09,3.2,0.09),up*1.6,night)
            if abs(bend)>0.18 {
                box(marker,V(1.8,1.5,0.12),up*2.25,night)
                for half: Float in [-1,1] {
                    box(marker,V(0.9,0.24,0.04),up*(2.25+half*0.247)+V(0,0,-0.08),acid).eulerAngles.z = sign*half*0.63
                }
            } else {
                box(marker,V(0.75,3.5,0.07),up*3.6,i%24 == 0 ? red : acid)
            }
        }
        root.addChildNode(decor.flattenedClone())
        if let extra = asset("track") { root.addChildNode(extra) }
    }
    func updateSun(_ p: V,time: Double) {
        // The shadow camera follows the car. Moving it by fractions of a
        // shadow-map texel every frame made shadow edges crawl and shimmer at
        // speed. Hold the sun direction in 0.25 s steps and snap the focus to
        // whole texels in light space so static shadows stay pixel-stable.
        let held = (time*4).rounded(.down)/4
        let phase = Float(held)*0.015
        let warmth = (1-cos(phase))/2
        let offset = V(-30*cos(phase),43-25*warmth,21+10*sin(phase))
        let forward = simd_normalize(-offset)
        let right = simd_normalize(simd_cross(forward,up))
        let lift = simd_cross(right,forward)
        let scale = Float(sun.light?.orthographicScale ?? 30)
        let texel = 2*scale/Float(sun.light?.shadowMapSize.width ?? 1024)
        let x = (simd_dot(p,right)/texel).rounded()*texel
        let y = (simd_dot(p,lift)/texel).rounded()*texel
        let focus = right*x+lift*y+forward*simd_dot(p,forward)
        sun.simdPosition = focus+offset
        sun.look(at:SCNVector3(focus))
        guard held != lastLight else { return }
        lastLight = held
        let k = CGFloat(warmth)
        sun.light?.color = UIColor(red:1,green:1-0.35*k,blue:0.96-0.56*k,alpha:1)
        sun.light?.intensity = 1360-450*k
        scene.lightingEnvironment.intensity = 0.64-0.27*k
        scene.background.intensity = 0.94-0.35*k
        scene.fogColor = UIColor(red:0.59+0.33*k,green:0.78-0.16*k,blue:0.91-0.38*k,alpha:1)
    }

    // Precompute the surface once. A full-width tile has two softer rubber
    // bands and a coarse shoulder. Drive its UVs by metres along the circuit.
    private static let paving: UIImage = {
        let width = 512, height = 512
        var rgba = [UInt8](repeating:255,count:width*height*4)
        var seed: UInt32 = 7481
        let bands: [Float] = (0..<width).map { x in
            let u = Float(x)/Float(width)
            let wheel = (abs(u-0.5)-0.077)*33
            let edge = abs(u-0.5)*2
            return 61+8*pow(edge,6)-9*exp(-wheel*wheel)
        }
        for y in 0..<height {
            for x in 0..<width {
                seed = seed &* 1664525 &+ 1013904223
                let grain = Float(seed >> 24)*0.121-15
                let tile = Float(y)*(2*Float.pi/Float(height))
                let mark = sin(tile*4+Float(x)*0.064)+sin(tile+Float(x)*0.177)
                let tone = UInt8(clamping:Int(bands[x]+grain+mark*1.6))
                let i = 4*(x+y*width)
                rgba[i] = tone
                rgba[i+1] = tone+2
                rgba[i+2] = tone+6
            }
        }
        let provider = CGDataProvider(data:Data(rgba) as CFData)!
        let image = CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,
                            bytesPerRow:4*width,space:CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue),
                            provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent)!
        return UIImage(cgImage:image)
    }()

    // One packed triangle mesh for a grove, with irregular branch tips. Small
    // sectors can be culled by SceneKit without drawing the entire forest.
    private func addForest() {
        let foliage = [finish(0x205649),finish(0x306346),finish(0x53713e)]
        let trunk = finish(0x584335)
        for start in stride(from:0,to:count,by:60) {
            var vertices = [SCNVector3](), normals = [SCNVector3]()
            var groups = [[Int32]](repeating:[],count:4)
            func triangle(_ a: V,_ b: V,_ c: V,_ shade: Int) {
                let i = Int32(vertices.count)
                let n = SCNVector3(simd_normalize(simd_cross(b-a,c-a)))
                vertices += [SCNVector3(a),SCNVector3(b),SCNVector3(c)]
                normals += [n,n,n]
                groups[shade] += [i,i+1,i+2]
            }
            for j in 0..<27 {
                let seed = start*7+j*31
                let i = (start+2*j+seed%3)%count
                let sign: Float = j%2 == 0 ? 1 : -1
                if sign > 0 && [12,219,474].contains(where:{ abs($0-i)<11 }) { continue }
                let dist = Float(14+seed%9)
                let anchor = path[i]+sides[i]*sign*dist-up*1.2
                let h = Float(66+seed%49)*0.10
                let levels = 5
                for layer in -1..<levels {
                    let wood = layer < 0
                    let level = Float(layer)
                    let height: Float = wood ? 0 : (0.22+level*0.123)*h
                    let peak = anchor+up*(wood ? h*0.50 : height+h*0.298)
                    let radius: Float = wood ? 0.34 : (0.245-level*0.035)*h
                    let count = wood ? 5 : 15
                    func vertex(_ k: Int) -> V {
                        let step = k%count
                        let theta = Float(step)*2*Float.pi/Float(count)+Float(seed+layer)
                        let r = radius*(wood ? 1 : (step%2 == 0 ? 1 : 0.68))
                        let offset: Float = wood ? 0 : 0.06*Float((step*11+seed)%7)
                        return anchor+V(sin(theta)*r,height+offset,cos(theta)*r)
                    }
                    for k in 0..<count {
                        triangle(vertex(k),vertex(k+1),peak,wood ? 3 : (layer+seed/7)%3)
                    }
                }
            }
            let elements = groups.map { SCNGeometryElement(indices:$0,primitiveType:.triangles) }
            let g = SCNGeometry(sources:[SCNGeometrySource(vertices:vertices),SCNGeometrySource(normals:normals)],elements:elements)
            g.materials = foliage+[trunk]
            let trees = SCNNode(geometry:g)
            trees.castsShadow = false
            scene.rootNode.addChildNode(trees)
        }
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
            // Duplicate the seam vertices so the final quad does not wrap
            // through the whole texture atlas and shimmer at the timing line.
            let copyAtEnd = vertices.count
            vertices.append(vertices[0])
            vertices.append(vertices[1])
            normals.append(normals[0])
            normals.append(normals[1])
            for k in (indices.count-6)..<indices.count where indices[k]<2 {
                indices[k] += Int32(copyAtEnd)
            }
            sources = [SCNGeometrySource(vertices:vertices),SCNGeometrySource(normals:normals)]
            for i in 0...count {
                let t = CGFloat(distances[i]/length)*84
                uv.append(CGPoint(x: 0,y: t))
                uv.append(CGPoint(x: 1,y: t))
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
            node.name = "rail"
            node.physicsBody?.categoryBitMask = Layer.rail
            node.physicsBody?.collisionBitMask = Layer.car
            node.physicsBody?.contactTestBitMask = Layer.car
            node.physicsBody?.restitution = 0
            node.physicsBody?.friction = 0.12
        }
        scene.rootNode.addChildNode(node)
    }
}
