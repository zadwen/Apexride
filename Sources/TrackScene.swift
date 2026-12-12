import SceneKit
import UIKit
import simd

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

// ---------- geometry helpers ----------
func source(_ data: [V],_ semantic: SCNGeometrySource.Semantic) -> SCNGeometrySource {
    let bytes = data.withUnsafeBufferPointer { Data(buffer:$0) }
    return SCNGeometrySource(data:bytes,semantic:semantic,vectorCount:data.count,usesFloatComponents:true,
                             componentsPerVector:3,bytesPerComponent:4,dataOffset:0,dataStride:MemoryLayout<V>.stride)
}
func source(_ uv: [SIMD2<Float>]) -> SCNGeometrySource {
    let bytes = uv.withUnsafeBufferPointer { Data(buffer:$0) }
    return SCNGeometrySource(data:bytes,semantic:.texcoord,vectorCount:uv.count,usesFloatComponents:true,
                             componentsPerVector:2,bytesPerComponent:4,dataOffset:0,dataStride:MemoryLayout<SIMD2<Float>>.stride)
}

// A small mesh template in local space (positions, normals, triangle indices).
struct Shape {
    var p = [V](), n = [V](), i = [Int]()
    static func box(_ sx: Float,_ sy: Float,_ sz: Float) -> Shape {
        var s = Shape()
        let h = V(sx,sy,sz)/2
        let faces: [(V,V,V)] = [(V(1,0,0),V(0,1,0),V(0,0,1)),(V(-1,0,0),V(0,1,0),V(0,0,-1)),
                                (V(0,1,0),V(0,0,1),V(1,0,0)),(V(0,-1,0),V(0,0,-1),V(1,0,0)),
                                (V(0,0,1),V(1,0,0),V(0,1,0)),(V(0,0,-1),V(-1,0,0),V(0,1,0))]
        for (nrm,a,b) in faces {
            let base = s.p.count
            for (u,v) in [(-1,-1),(1,-1),(1,1),(-1,1)] as [(Float,Float)] {
                let corner: V = nrm+a*u+b*v
                s.p.append(corner*h)
                s.n.append(nrm)
            }
            // Wind so the face normal matches `nrm`.
            let c = simd_cross(a,b)
            if simd_dot(c,nrm) > 0 { s.i += [base,base+1,base+2,base,base+2,base+3] }
            else { s.i += [base,base+2,base+1,base,base+3,base+2] }
        }
        return s
    }
    // Cone or cylinder along +y, centred on the origin (like three.js).
    static func cylinder(top: Float,bottom: Float,height: Float,segments: Int,caps: Bool = true) -> Shape {
        var s = Shape()
        let h = height/2
        let slope = (bottom-top)/height
        for k in 0...segments {
            let a = Float(k)/Float(segments)*2*Float.pi
            let dir = V(sin(a),0,cos(a))
            let nrm = simd_normalize(V(dir.x,slope,dir.z))
            let lift = V(0,h,0)
            let upper: V = dir*top+lift, lower: V = dir*bottom-lift
            s.p += [upper,lower]
            s.n += [nrm,nrm]
            if k < segments {
                let b = k*2
                s.i += [b,b+1,b+2,b+2,b+1,b+3]
            }
        }
        if caps {
            for (y,r,sign) in [(h,top,Float(1)),(-h,bottom,Float(-1))] where r > 0.001 {
                let centre = s.p.count
                s.p.append(V(0,y,0)); s.n.append(V(0,sign,0))
                for k in 0...segments {
                    let a = Float(k)/Float(segments)*2*Float.pi
                    s.p.append(V(sin(a)*r,y,cos(a)*r)); s.n.append(V(0,sign,0))
                    if k < segments { s.i += sign > 0 ? [centre,centre+1+k,centre+2+k] : [centre,centre+2+k,centre+1+k] }
                }
            }
        }
        return s
    }
    // Faceted icosahedron (rocks, broad-leaf crowns).
    static func icosahedron(_ r: Float) -> Shape {
        let t: Float = (1+Float(5).squareRoot())/2
        let v = [V(-1,t,0),V(1,t,0),V(-1,-t,0),V(1,-t,0),V(0,-1,t),V(0,1,t),V(0,-1,-t),V(0,1,-t),
                 V(t,0,-1),V(t,0,1),V(-t,0,-1),V(-t,0,1)].map { simd_normalize($0)*r }
        let f = [0,11,5, 0,5,1, 0,1,7, 0,7,10, 0,10,11, 1,5,9, 5,11,4, 11,10,2, 10,7,6, 7,1,8,
                 3,9,4, 3,4,2, 3,2,6, 3,6,8, 3,8,9, 4,9,5, 2,4,11, 6,2,10, 8,6,7, 9,8,1]
        var s = Shape()
        for k in stride(from:0,to:f.count,by:3) {
            let a = v[f[k]], b = v[f[k+1]], c = v[f[k+2]]
            let nrm = simd_normalize(simd_cross(b-a,c-a))
            let base = s.p.count
            s.p += [a,b,c]; s.n += [nrm,nrm,nrm]; s.i += [base,base+1,base+2]
        }
        return s
    }
    func moved(_ offset: V) -> Shape { var c = self; c.p = p.map { $0+offset }; return c }
    func scaled(_ k: V) -> Shape { var c = self; c.p = p.map { $0*k }; c.n = n.map { simd_normalize($0/k) }; return c }
}

// Merges many transformed shapes into one geometry, one element per material,
// with per-vertex colour (white unless tinted).
final class MeshBuilder {
    private var p = [V](), n = [V](), c = [V]()
    private var groups: [[UInt32]]
    init(materials: Int) { groups = Array(repeating:[],count:materials) }
    var isEmpty: Bool { p.isEmpty }
    func add(_ s: Shape,_ m: simd_float4x4,material: Int = 0,tint: V = V(1,1,1)) {
        let base = UInt32(p.count)
        let linear = simd_float3x3(SIMD3(m.columns.0.x,m.columns.0.y,m.columns.0.z),
                                   SIMD3(m.columns.1.x,m.columns.1.y,m.columns.1.z),
                                   SIMD3(m.columns.2.x,m.columns.2.y,m.columns.2.z))
        let normalM = linear.inverse.transpose
        for k in 0..<s.p.count {
            let w = m*SIMD4(s.p[k],1)
            p.append(V(w.x,w.y,w.z))
            n.append(simd_normalize(normalM*s.n[k]))
            c.append(tint)
        }
        groups[material] += s.i.map { base+UInt32($0) }
    }
    func geometry(_ materials: [SCNMaterial]) -> SCNGeometry {
        let used = groups.indices.filter { !groups[$0].isEmpty }
        let g = SCNGeometry(sources:[source(p,.vertex),source(n,.normal),source(c,.color)],
                            elements:used.map { SCNGeometryElement(indices:groups[$0],primitiveType:.triangles) })
        g.materials = used.map { materials[$0] }
        return g
    }
}
func transform(_ p: V,yaw: Float = 0,scale: V = V(1,1,1),tilt: V = .zero) -> simd_float4x4 {
    var q = simd_quatf(angle:yaw,axis:up)
    if tilt != .zero { q = q*simd_quatf(angle:tilt.x,axis:V(1,0,0))*simd_quatf(angle:tilt.z,axis:V(0,0,1)) }
    var m = simd_float4x4(q)
    m.columns.0 *= scale.x; m.columns.1 *= scale.y; m.columns.2 *= scale.z
    m.columns.3 = SIMD4(p,1)
    return m
}

// Pixel-buffer textures (no UIKit drawing on the render thread).
func pixelImage(_ w: Int,_ h: Int,_ fill: (Int,Int) -> (UInt8,UInt8,UInt8)) -> UIImage {
    var rgba = [UInt8](repeating:255,count:w*h*4)
    for y in 0..<h {
        for x in 0..<w {
            let (r,g,b) = fill(x,y)
            let i = 4*(x+y*w)
            rgba[i] = r; rgba[i+1] = g; rgba[i+2] = b
        }
    }
    let provider = CGDataProvider(data:Data(rgba) as CFData)!
    let image = CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:4*w,
                        space:CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue),
                        provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent)!
    return UIImage(cgImage:image)
}
private func clamp8(_ v: Float) -> UInt8 { UInt8(max(0,min(255,v))) }

final class TrackScene {
    let scene = SCNScene()
    let camera = SCNNode()
    let sun = SCNNode()
    let fill = SCNNode()
    let model: Track
    let road: SCNMaterial
    private var lastLight: Double = -1
    // Time-of-day light levels; the weather scales them every frame.
    private(set) var base = (sun: CGFloat(1360),env: CGFloat(0.64),bg: CGFloat(0.94),ambient: CGFloat(155),
                             fog: UIColor(red:0.59,green:0.78,blue:0.91,alpha:1))

    init(model: Track,quality: Float) {
        self.model = model
        road = finish(0xffffff,0.9)
        let root = scene.rootNode
        let sky = color(0x94c9ea)
        scene.background.contents = sky
        scene.fogColor = sky
        scene.fogStartDistance = 140
        scene.fogEndDistance = 820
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
        light.castsShadow = true
        light.shadowMapSize = CGSize(width:2048,height:2048)
        light.shadowSampleCount = 4
        light.orthographicScale = 30
        light.zNear = 1
        light.zFar = 110
        light.shadowColor = UIColor.black.withAlphaComponent(0.5)
        sun.light = light
        root.addChildNode(sun)
        camera.camera = SCNCamera()
        camera.camera?.zNear = 0.4
        camera.camera?.zFar = 1200
        camera.camera?.fieldOfView = 62
        root.addChildNode(camera)

        road.diffuse.contents = Self.asphalt
        Self.tile(road.diffuse)
        build(quality)
    }

    static func tile(_ p: SCNMaterialProperty) {
        p.wrapS = .repeat; p.wrapT = .repeat
        p.mipFilter = .linear
        p.maxAnisotropy = 8
    }

    // ---------- world ----------
    private func build(_ quality: Float) {
        let root = scene.rootNode, t = model, n = t.count
        let grass = finish(0xa7b98a,0.97)
        grass.diffuse.contents = Self.grassTexture
        Self.tile(grass.diffuse)
        let gravel = finish(0xd9c9a8,1)
        gravel.diffuse.contents = Self.gravelTexture
        Self.tile(gravel.diffuse)
        let white = finish(0xf2f2ea,0.6)
        let kerbRed = finish(0xd3271d,0.55), kerbWhite = finish(0xf0efe8,0.55)
        for m in [white,kerbRed,kerbWhite,gravel] {
            m.writesToDepthBuffer = true
            m.readsFromDepthBuffer = true
        }
        root.addChildNode(ribbon(0,n,-Track.road,Track.road,0,0,[road],uv:11))
        for s: Float in [-1,1] {
            root.addChildNode(ribbon(0,n,Track.road*s,10.6*s,-0.01,-0.06,[grass],uv:7,uvWide:1.2))
            root.addChildNode(ribbon(0,n,(Track.road-0.32)*s,(Track.road-0.17)*s,0.012,0.012,[white],order:1))
        }
        // Kerbs inside at the apex and outside on exit; gravel beyond the
        // outside of the tightest bends.
        for (i0,i1,side) in t.zones(1.0/140,pad:10)+t.zones(1.0/140,pad:22,outside:true) {
            root.addChildNode(ribbon(i0,i1,(Track.road-0.05)*side,(Track.road+1.05)*side,0.03,0.07,[kerbRed,kerbWhite],kerb:true,order:1))
        }
        for (i0,i1,side) in t.zones(1.0/75,pad:30,outside:true) {
            root.addChildNode(ribbon(i0,i1,(Track.road+1.4)*side,10.3*side,0.005,-0.02,[gravel],uv:6,order:1))
        }
        // Start line and grid boxes.
        root.addChildNode(ribbon(0,1,-Track.road,Track.road,0.014,0.014,[white],order:1))
        for k in 0..<RaceCore.field {
            let g = t.gridSlot(k)
            root.addChildNode(ribbon(g.index,g.index+1,g.lateral-1.2,g.lateral+1.2,0.014,0.014,[white],order:1))
        }
        barriers()
        terrain(grass)
        scenery(quality)
        root.addChildNode(paddock())
    }

    // Ribbon over samples [i0,i1] between lateral offsets a..b at heights h..k.
    // Kerbs alternate two materials every 1.6 m.
    private func ribbon(_ i0: Int,_ i1: Int,_ a: Float,_ b: Float,_ h: Float,_ k: Float,_ mats: [SCNMaterial],
                        uv: Float = 0,uvWide: Float = 1,kerb: Bool = false,order: Int = 0) -> SCNNode {
        let t = model, n = t.count
        var p = [V](), nrm = [V](), tex = [SIMD2<Float>]()
        var groups = [[UInt32]](repeating:[],count:mats.count)
        var row = 0
        for i in i0...i1 {
            let j = ((i%n)+n)%n, c = t.path[j], s = t.sides[j]
            let sa: V = s*a, sb: V = s*b
            let pa: V = c+sa+V(0,h,0), pb: V = c+sb+V(0,k,0)
            p += [pa,pb]
            let across = pb-pa, along = t.tangents[j]
            var normal = simd_normalize(simd_cross(along,across))
            if normal.y < 0 { normal = -normal }
            nrm += [normal,normal]
            let dist = Float(i-i0)*Track.spacing
            let v = uv > 0 ? dist/uv : 0
            tex += [SIMD2(0,v),SIMD2(uvWide,v)]
            if i == i1 { break }
            let u = UInt32(row*2), w = UInt32((row+1)*2)
            let g = kerb ? Int(dist/1.6)%2 : 0
            groups[g] += [u,w,u+1,w,w+1,u+1]
            row += 1
        }
        let used = groups.indices.filter { !groups[$0].isEmpty }
        let geo = SCNGeometry(sources:[source(p,.vertex),source(nrm,.normal),source(tex)],
                              elements:used.map { SCNGeometryElement(indices:groups[$0],primitiveType:.triangles) })
        geo.materials = used.map { mats[$0] }
        for m in mats { m.isDoubleSided = true }
        let node = SCNNode(geometry:geo)
        node.castsShadow = false
        node.renderingOrder = order
        if order > 0 {
            // Decals sit a few mm above the road: pull them forward in depth.
            for m in mats { m.shaderModifiers = [.geometry: "_geometry.position.xyz += _geometry.normal * 0.004;"] }
        }
        return node
    }

    // Armco W-beam on both sides, posts every 4 m, tyre walls at hairpins.
    private func barriers() {
        let t = model, n = t.count
        let steel = finish(0xb9c2c8,0.38,metal:0.75)
        steel.isDoubleSided = true
        for s: Float in [-1,1] {
            var p = [V](), nrm = [V](), idx = [UInt32]()
            let prof: [(Float,Float)] = [(0,0.48),(0.05,0.54),(0,0.60),(0.05,0.66),(0,0.72),(0.02,0.78)]
            for i in 0...n {
                let j = i%n, c = t.path[j], sd = t.sides[j]
                for (dx,y) in prof {
                    let o = (10.5+0.06-dx)*s
                    let rail: V = sd*o
                    p.append(c+rail+V(0,y,0))
                    nrm.append(-sd*s)
                }
                if i == n { break }
                let cnt = prof.count
                for q in 0..<(cnt-1) {
                    let a = UInt32(i*cnt+q), b = a+UInt32(cnt)
                    idx += [a,b,a+1,b,b+1,a+1]
                }
            }
            let g = SCNGeometry(sources:[source(p,.vertex),source(nrm,.normal)],elements:[SCNGeometryElement(indices:idx,primitiveType:.triangles)])
            g.firstMaterial = steel
            scene.rootNode.addChildNode(SCNNode(geometry:g))
        }
        let posts = MeshBuilder(materials:1)
        let post = Shape.box(0.1,0.9,0.16).moved(V(0,0.45,0))
        let step = Int((4/Track.spacing).rounded())
        for s: Float in [-1,1] {
            for i in stride(from:0,to:n,by:step) {
                let out: V = t.sides[i]*(10.66*s)
                let at: V = t.path[i]+out-V(0,0.05,0)
                posts.add(post,transform(at,yaw:t.yaw(i)))
            }
        }
        let postNode = SCNNode(geometry:posts.geometry([finish(0x7d868c,0.5,metal:0.6)]))
        postNode.castsShadow = false
        scene.rootNode.addChildNode(postNode)
        let tyres = MeshBuilder(materials:1)
        let tyre = Shape.cylinder(top:0.32,bottom:0.32,height:0.26,segments:12)
        var r = Random(9)
        for (i0,i1,side) in t.zones(1.0/70,pad:20,outside:true) {
            for i in i0..<i1 {
                let j = t.wrap(i)
                for lvl in 0..<3 {
                    let tint: V = lvl == 1 && j%6 < 3 ? V(0.85,0.85,0.82) : V(0.11,0.11,0.12)
                    let height: Float = 0.13+Float(lvl)*0.26
                    let out: V = t.sides[j]*(10.15*side)
                    let at: V = t.path[j]+out+V(0,height,0)
                    tyres.add(tyre,transform(at,yaw:r.next()*3),tint:tint)
                }
            }
        }
        if !tyres.isEmpty { scene.rootNode.addChildNode(SCNNode(geometry:tyres.geometry([finish(0xffffff,0.9)]))) }
    }

    // Rolling terrain with vertex colours: lush, dry, darker patches and rock.
    private func terrain(_ grass: SCNMaterial) {
        let t = model
        let size: Float = 2400, cells = 200, cx: Float = -250, cz: Float = 180
        let stride1 = cells+1
        var p = [V](), c = [V](), tex = [SIMD2<Float>]()
        p.reserveCapacity(stride1*stride1)
        let lush = V(0.44,0.54,0.29), dry = V(0.60,0.60,0.38), dark = V(0.27,0.38,0.23), rock = V(0.49,0.47,0.43)
        for zi in 0...cells {
            for xi in 0...cells {
                let x = cx-size/2+Float(xi)*size/Float(cells), z = cz-size/2+Float(zi)*size/Float(cells)
                let near = t.nearest(x,z)
                let y = near.dist < 10.4 ? t.path[near.index].y-0.6 : t.terrainHeight(x,z,near:near)
                p.append(V(x,y,z))
                let a = Float(Noise.fbm(Double(x)*0.01,Double(z)*0.01))
                let b = Float(Noise.fbm(Double(x)*0.03+9,Double(z)*0.03))
                var col = simd_mix(lush,dry,V(repeating:smoothstep(a,0.45,0.75)))
                col = simd_mix(col,dark,V(repeating:smoothstep(b,0.55,0.8)*0.6))
                c.append(col)
                tex.append(SIMD2(Float(xi),Float(zi))*(size/Float(cells)/9))
            }
        }
        var nrm = [V](repeating:up,count:p.count)
        for zi in 0...cells {
            for xi in 0...cells {
                let i = zi*stride1+xi
                let l = p[zi*stride1+max(0,xi-1)], r = p[zi*stride1+min(cells,xi+1)]
                let d = p[max(0,zi-1)*stride1+xi], u = p[min(cells,zi+1)*stride1+xi]
                let normal = simd_normalize(simd_cross(u-d,r-l))
                nrm[i] = normal.y < 0 ? -normal : normal
                c[i] = simd_mix(c[i],rock,V(repeating:smoothstep(1-nrm[i].y,0.18,0.4)))
            }
        }
        var idx = [UInt32]()
        idx.reserveCapacity(cells*cells*6)
        for zi in 0..<cells {
            for xi in 0..<cells {
                let a = UInt32(zi*stride1+xi), b = a+1, d = a+UInt32(stride1), e = d+1
                idx += [a,d,b,b,d,e]
            }
        }
        let g = SCNGeometry(sources:[source(p,.vertex),source(nrm,.normal),source(c,.color),source(tex)],
                            elements:[SCNGeometryElement(indices:idx,primitiveType:.triangles)])
        let m = finish(0xffffff,0.96)
        m.diffuse.contents = Self.grassTexture
        Self.tile(m.diffuse)
        g.firstMaterial = m
        let node = SCNNode(geometry:g)
        node.castsShadow = false
        scene.rootNode.addChildNode(node)
    }

    // Pines and broad-leaf trees with colour variation, plus rocks, merged
    // into one mesh per 300 m sector so off-screen sectors are culled.
    private func scenery(_ quality: Float) {
        let t = model, n = t.count
        var r = Random(20251212)
        var tiers = Shape()
        for k in 0..<3 {
            let cone = Shape.cylinder(top:0,bottom:1.7-Float(k)*0.42,height:2.6,segments:9,caps:false).moved(V(0,2.2+Float(k)*1.45,0))
            let base = tiers.p.count
            tiers.p += cone.p; tiers.n += cone.n; tiers.i += cone.i.map { $0+base }
        }
        let trunk = Shape.cylinder(top:0.16,bottom:0.22,height:2.4,segments:6,caps:false).moved(V(0,1.2,0))
        let leafy = Shape.icosahedron(2.1).scaled(V(1,0.85,1)).moved(V(0,3.6,0))
        let rockShape = Shape.icosahedron(1)
        let greens = [0x2e4f2c,0x355a30,0x284423,0x3d6034,0x47672f].map { h in
            V(Float(h >> 16)/255,Float((h >> 8)&255)/255,Float(h&255)/255)
        }
        var sectors = [SIMD2<Int>: MeshBuilder]()
        func builder(_ x: Float,_ z: Float) -> MeshBuilder {
            let key = SIMD2(Int(floor(x/300)),Int(floor(z/300)))
            if let b = sectors[key] { return b }
            let b = MeshBuilder(materials:3)
            sectors[key] = b
            return b
        }
        let total = Int(2600*quality)
        var placed = 0, tries = 0
        while tries < total*3 && placed < total {
            tries += 1
            let i = Int(r.next()*Float(n))%n, side: Float = r.next() < 0.5 ? -1 : 1
            let dist: Float = 15+pow(r.next(),1.6)*230
            let c = t.path[i], sd = t.sides[i]
            let jx: Float = (r.next()-0.5)*8, jz: Float = (r.next()-0.5)*8
            let x: Float = c.x+sd.x*dist*side+jx
            let z: Float = c.z+sd.z*dist*side+jz
            let near = t.nearest(x,z)
            if near.dist < 14 { continue }
            if abs(x) < 48 && z > -20 && z < 150 { continue }       // grandstand and pits
            let y = t.terrainHeight(x,z,near:near)
            let s: Float = 0.8+r.next()*0.9
            let m = transform(V(x,y-0.2,z),yaw:r.next()*6.28,scale:V(s,s*(0.9+r.next()*0.5),s))
            let shade: Float = 0.85+r.next()*0.3
            var tint: V = greens[Int(r.next()*Float(greens.count))%greens.count]*shade
            let b = builder(x,z)
            if r.next() < 0.72 { b.add(tiers,m,material:0,tint:tint) }
            else {
                tint = simd_mix(tint,V(0.42,0.48,0.18),V(repeating:r.next()*0.5))
                b.add(leafy,m,material:0,tint:tint)
            }
            b.add(trunk,m,material:1,tint:V(0.29,0.22,0.16))
            placed += 1
        }
        var rocks = 0
        tries = 0
        while tries < 1200 && rocks < Int(400*quality) {
            tries += 1
            let x: Float = -250+(r.next()-0.5)*1500
            let z: Float = 180+(r.next()-0.5)*1500
            let near = t.nearest(x,z)
            if near.dist < 16 { continue }
            let s: Float = 0.4+r.next()*r.next()*3
            let ground: Float = t.terrainHeight(x,z,near:near)-s*0.3
            let tilt = V(r.next()*3,0,r.next()*3)
            let m = transform(V(x,ground,z),yaw:r.next()*3,scale:V(s,s*0.7,s*1.1),tilt:tilt)
            builder(x,z).add(rockShape,m,material:2,tint:V(0.54,0.52,0.48))
            rocks += 1
        }
        let mats = [finish(0xffffff,0.9),finish(0xffffff,1),finish(0xffffff,0.95)]
        for (_,b) in sectors where !b.isEmpty {
            let node = SCNNode(geometry:b.geometry(mats))
            node.castsShadow = quality >= 1
            scene.rootNode.addChildNode(node)
        }
    }

    // Grandstand with a crowd, pit building, start gantry and trackside boards.
    private func paddock() -> SCNNode {
        let decor = SCNNode()
        let concrete = finish(0xb4b2ab,0.9), dark = finish(0x2a2f36,0.7), glass = finish(0x203040,0.15,metal:0.6)
        let roofM = finish(0xd9dcdf,0.5,metal:0.4)
        let crowd = finish(0xffffff,0.9)
        crowd.diffuse.contents = Self.crowdTexture
        // The start straight runs along +z at x = 0. Grandstand on the left (+x).
        let stand = SCNNode(); stand.simdPosition = V(19,0,60); decor.addChildNode(stand)
        for j in 0..<9 {
            let h = 0.5+Float(j)*0.62
            box(stand,V(1.2,h,90),V(Float(j)*1.2,h/2,0),concrete)
            box(stand,V(1.0,0.42,88),V(Float(j)*1.2-0.05,h+0.2,0),crowd)
        }
        for z: Float in [-44,-22,0,22,44] { box(stand,V(0.4,11,0.4),V(11,5.5,z),dark) }
        box(stand,V(14,0.3,94),V(5,11,0),roofM).eulerAngles.z = 0.08
        // Pit building on the right (-x) with garages and a pit wall.
        let pits = SCNNode(); pits.simdPosition = V(-24,0,70); decor.addChildNode(pits)
        box(pits,V(12,7,120),V(-6,3.5,0),finish(0xe8e8e4,0.6))
        for k in -5...5 { box(pits,V(0.2,3.6,8.4),V(0.05,1.8,Float(k)*10.5),dark) }
        box(pits,V(12.6,1.6,121),V(-6,6.2,0),glass)
        box(pits,V(0.6,1.1,118),V(12.9,0.55,0),concrete)
        // Start gantry.
        let red = finish(0x9a1810,0.4)
        for x: Float in [-11.6,11.6] { box(decor,V(0.6,7,0.6),V(x,3.5,0),dark) }
        box(decor,V(24,1.4,0.9),V(0,6.6,0),dark)
        for k in 0..<5 { box(decor,V(0.5,0.5,0.2),V(-2.4+Float(k)*1.2,6.6,-0.5),red) }
        // Advertising boards along the main straight (fictional brands).
        for (k,name) in ["APEX","NORDA TYRES","KESTREL OIL","VOLTA","RIDGE FM","HALCYON","STRATA"].enumerated() {
            let m = finish(0xffffff,0.6)
            m.diffuse.contents = Self.board(name,k)
            let b = box(decor,V(0.15,1.1,12),V(-11.4,1.0,150+Float(k)*40),m)
            b.geometry?.materials = [m,m,m,m,m,m]
        }
        // Braking boards before the tight corners: 150 / 100 / 50 m.
        for (i0,_,side) in model.zones(1.0/60,pad:0) {
            for (metres,label) in [(Float(150),"150"),(100,"100"),(50,"50")] {
                let i = model.wrap(i0-Int((metres/Track.spacing).rounded()))
                let p = model.path[i], sd = model.sides[i]
                let holder = SCNNode()
                let out: V = sd*(-11.6*side)
                holder.simdPosition = p+out
                holder.eulerAngles.y = model.yaw(i) + Float.pi
                box(holder,V(0.1,1.7,0.1),V(0,0.85,0),dark)
                let m = finish(0xffffff,0.6)
                m.diffuse.contents = Self.board(label,-1)
                box(holder,V(1.1,0.8,0.06),V(0,1.9,0),m)
                decor.addChildNode(holder)
            }
        }
        return decor.flattenedClone()
    }

    // ---------- lighting ----------
    func updateSun(_ p: V,time: Double) {
        // Hold the sun direction in 0.25 s steps and snap the shadow focus to
        // whole shadow-map texels so static shadows stay pixel-stable.
        let held = (time*4).rounded(.down)/4
        let phase = Float(held)*0.012
        let warmth = (1-cos(phase))/2
        let ox: Float = -30*cos(phase), oy: Float = 43-25*warmth, oz: Float = 21+10*sin(phase)
        let offset = V(ox,oy,oz)
        let forward = simd_normalize(-offset)
        let right = simd_normalize(simd_cross(forward,up))
        let lift = simd_cross(right,forward)
        let scale = Float(sun.light?.orthographicScale ?? 30)
        let texel = 2*scale/Float(sun.light?.shadowMapSize.width ?? 2048)
        let x = (simd_dot(p,right)/texel).rounded()*texel
        let y = (simd_dot(p,lift)/texel).rounded()*texel
        let focus = right*x+lift*y+forward*simd_dot(p,forward)
        sun.simdPosition = focus+offset
        sun.look(at:SCNVector3(focus))
        guard held != lastLight else { return }
        lastLight = held
        let k = CGFloat(warmth)
        sun.light?.color = UIColor(red:1,green:1-0.35*k,blue:0.96-0.56*k,alpha:1)
        base = (sun:1360-450*k,env:0.64-0.27*k,bg:0.94-0.35*k,ambient:155-40*k,
                fog:UIColor(red:0.59+0.33*k,green:0.78-0.16*k,blue:0.91-0.38*k,alpha:1))
    }

    // ---------- textures ----------
    static let asphalt: UIImage = {
        var seed: UInt32 = 7481
        let bands: [Float] = (0..<512).map { x in
            let u = Float(x)/512
            let wheel = (abs(u-0.5)-0.12)*18
            let edge = abs(u-0.5)*2
            return 64+10*pow(edge,6)-10*exp(-wheel*wheel)
        }
        return pixelImage(512,512) { x,y in
            seed = seed &* 1664525 &+ 1013904223
            let grain = Float(seed >> 24)*0.14-18
            let patch = Float(Noise.value(Double(x)*0.02,Double(y)*0.02)-0.5)*14
            let tone = bands[x]+grain+patch
            return (clamp8(tone),clamp8(tone+1),clamp8(tone+4))
        }
    }()
    static let grassTexture: UIImage = {
        var r = Random(77)
        return pixelImage(256,256) { x,y in
            let n: Float = Float(Noise.value(Double(x)*0.08,Double(y)*0.08)-0.5)*50
            let grain: Float = (r.next()-0.5)*70
            let v: Float = 150+grain+n
            return (clamp8(v*0.86),clamp8(v),clamp8(v*0.7))
        }
    }()
    static let gravelTexture: UIImage = {
        var r = Random(31)
        return pixelImage(256,256) { _,_ in
            let v = 170+(r.next()-0.5)*110
            return (clamp8(v),clamp8(v*0.95),clamp8(v*0.86))
        }
    }()
    static let crowdTexture: UIImage = {
        let size = CGSize(width:512,height:16)
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        return UIGraphicsImageRenderer(size:size,format:fmt).image { ctx in
            var r = Random(5)
            let cols = [0xd23b2f,0xe8e2d0,0x2b5fb0,0xf0c330,0x1d2229,0x7c8a96,0x3a8a4a,0xe07a2a]
            color(0x3a4048).setFill(); ctx.fill(CGRect(origin:.zero,size:size))
            for _ in 0..<1400 {
                color(cols[Int(r.next()*Float(cols.count))%cols.count]).setFill()
                ctx.fill(CGRect(x:CGFloat(Int(r.next()*512)),y:CGFloat(Int(r.next()*11)),width:2,height:CGFloat(3+r.next()*2)))
            }
        }
    }()
    static func board(_ text: String,_ k: Int) -> UIImage {
        let size = CGSize(width:512,height:128)
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        let palette = [0x0e2a4a,0xf2f2ea,0xc21f1f,0x111418,0x1d6b4a,0xf0c330,0x2a2f8a]
        let bg = k < 0 ? 0xf4f4f0 : palette[((k%7)+7)%7]
        let ink = k < 0 || bg == 0xf2f2ea || bg == 0xf0c330 ? 0x111418 : 0xffffff
        return UIGraphicsImageRenderer(size:size,format:fmt).image { ctx in
            color(bg).setFill(); ctx.fill(CGRect(origin:.zero,size:size))
            let style = NSMutableParagraphStyle(); style.alignment = .center
            let attrs: [NSAttributedString.Key: Any] = [.font:UIFont.systemFont(ofSize:70,weight:.black),.foregroundColor:color(ink),.paragraphStyle:style]
            let s = NSAttributedString(string:text,attributes:attrs)
            let h = s.size().height
            s.draw(in:CGRect(x:10,y:(size.height-h)/2,width:size.width-20,height:h))
        }
    }
}
