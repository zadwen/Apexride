import SceneKit
import UIKit
import simd

final class CarLoader {
    // Both garage renders and the live rig use the same geometry and paint.
    static func install(_ car: CarSpec,in scene: SCNScene,detailed: Bool) -> (VehicleRig,SCNNode) {
        let rig = VehicleRig(scene,car)
        let shell = coach(car,detailed:detailed)
        rig.chassis.addChildNode(shell)
        let tire = detailedWheel(car,detailed:detailed)
        // A clone shares immutable geometry and materials. SceneKit still owns
        // each wheel pose and has exactly one physics wheel per hub.
        for hub in rig.hubs { hub.addChildNode(tire.clone()) }
        return (rig,shell)
    }

    static func displayModel(_ car: CarSpec) -> SCNNode {
        let root = SCNNode()
        root.addChildNode(coach(car,detailed:true))
        let wheelTemplate = detailedWheel(car,detailed:true)
        for z in [-car.wheelbase/2,car.wheelbase/2] {
            for x in [0.135-car.width/2,car.width/2-0.135] {
                let tire = wheelTemplate.clone()
                tire.simdPosition = V(x,Dynamics.radius-VehicleRig.rideHeight,z)
                root.addChildNode(tire)
            }
        }
        return root
    }

    private static func detailedWheel(_ car: CarSpec,detailed: Bool) -> SCNNode {
        if detailed, let mesh = builtIn("Wheel",car:car) { return mesh }
        return wheel(car)
    }

    // The bundled metre-scale USDZ files are authored in vehicle coordinates.
    // No centering based on the mirrors or spoiler: the axle centres stay fixed.
    static func builtIn(_ name: String,car: CarSpec) -> SCNNode? {
        guard let scene = asset(name) else { return nil }
        var parts = 0
        scene.enumerateChildNodes { node,_ in
            guard let geometry = node.geometry else { return }
            parts += 1
            let part = node.name ?? ""
            let material: SCNMaterial
            switch part {
            case "paint": material = surface(car.paint,0.2,0.55)
            case "glass": material = surface(0x152433,0.12,0.27)
            case "rubber": material = surface(0x191b1e,0.79,0)
            case "stop":
                material = finish(0xce0d17,0.21,metal:0.17)
                material.emission.contents = color(0xff1420)
                material.emission.intensity = 0.63
                material.name = "brakeLED"
            case "led":
                material = finish(0xe6faff,0.17,metal:0.19)
                material.emission.contents = color(0xe6faff)
                material.emission.intensity = 2.7
            default:
                material = geometry.firstMaterial ?? finish(0x323944)
            }
            material.isDoubleSided = true
            material.lightingModel = .physicallyBased
            geometry.firstMaterial = material
        }
        guard parts > 0 else { return nil }
        scene.name = name
        return scene
    }
    private static func coach(_ car: CarSpec,detailed: Bool) -> SCNNode {
        let holder = SCNNode()
        if let imported = asset(car.id) ?? (car.id == "velocita" ? asset("car") : nil) {
            let bounds = imported.boundingBox
            let lo = V(bounds.min), hi = V(bounds.max)
            let span = hi-lo
            if span.z > 0.001 && span.x > 0.001 {
                let scale = min(car.length/span.z,car.width/span.x)
                imported.simdScale = V(repeating:scale)
                imported.simdPosition = V(-(lo.x+hi.x)*0.5,-lo.y,-(lo.z+hi.z)*0.5)*scale - up*0.32
                holder.addChildNode(imported)
                return holder
            }
        }
        if detailed, let mesh = builtIn("Body_"+car.id,car:car) {
            holder.addChildNode(mesh)
            return holder
        }
        holder.addChildNode(bodywork(car).flattenedClone())
        return holder
    }

    // Small tileable linear grayscale maps avoid a perfectly uniform gloss.
    private static func surface(_ tint: Int,_ rough: CGFloat,_ metal: CGFloat) -> SCNMaterial {
        let m = finish(tint,rough,metal:metal)
        func grain(_ level: CGFloat,_ amount: CGFloat) -> UIImage {
            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = 1
            fmt.opaque = true
            let renderer = UIGraphicsImageRenderer(size:CGSize(width:24,height:24),format:fmt)
            return renderer.image { (ctx: UIGraphicsImageRendererContext) -> Void in
                for y in 0..<24 {
                    for x in 0..<24 {
                        let a: Int = x*23
                        let b: Int = y*71
                        let c: Int = x*y*37
                        let seed: Int = (a+b+c)%41
                        let offset: CGFloat = CGFloat(seed)/40-0.5
                        let v: CGFloat = min(1,max(0,level+offset*amount))
                        ctx.cgContext.setFillColor(gray:v,alpha:1)
                        ctx.cgContext.fill(CGRect(x:CGFloat(x),y:CGFloat(y),width:1,height:1))
                    }
                }
            }
        }
        m.roughness.contents = grain(rough,0.055)
        m.metalness.contents = grain(metal,metal == 0 ? 0 : 0.04)
        for channel in [m.metalness,m.roughness] {
            channel.wrapS = .repeat
            channel.wrapT = .repeat
            channel.mipFilter = .linear
        }
        return m
    }
    private static func wheel(_ car: CarSpec) -> SCNNode {
        let wheel = SCNNode()
        let rim = finish(0x89939f,0.25,metal:0.85)
        let dark = finish(0x141920,0.4,metal:0.62)
        func cylinder(_ r: CGFloat,_ depth: CGFloat,_ material: SCNMaterial) {
            let shape = SCNCylinder(radius:r,height:depth)
            shape.radialSegmentCount = 32
            shape.firstMaterial = material
            let n = SCNNode(geometry:shape)
            n.eulerAngles.z = .pi/2
            wheel.addChildNode(n)
        }
        cylinder(CGFloat(Dynamics.radius),0.235,surface(0x141516,0.82,0))
        cylinder(0.254,0.239,rim)
        cylinder(0.236,0.242,dark)
        cylinder(0.175,0.244,finish(0x42464a,0.42,metal:0.77))
        for i in 0..<(car.fancy ? 7 : 5) {
            let angle = Float(i)*2*Float.pi/(car.fancy ? 7 : 5)
            let center = V(0,0.134*cos(angle),0.134*sin(angle))
            box(wheel,V(0.258,0.21,0.039),center,rim).eulerAngles.x = angle+0.15
        }
        cylinder(0.052,0.264,finish(car.paint,0.22,metal:0.55))
        return wheel.flattenedClone()
    }

    // Cross sections run tail to nose. Smooth shared normals and narrower
    // sills behind the wheel arches give separate fenders, roof and glass.
    private static func loft(_ parent: SCNNode,_ profiles: [(Float,Float,Float,Float)],
                             _ material: SCNMaterial, taper: Float = 0.78) {
        var vertices = [V](), uv = [CGPoint](), idx = [Int32]()
        let n = 12
        for (j,row) in profiles.enumerated() {
            let (z,w,b,t) = row
            let h = t-b
            let side: [(Float,Float)] = [(0.83,b),(0.95,b+0.18*h),(1,b+0.61*h),(0.97,b+0.83*h),(taper,t-0.024),(0.38,t)]
            for i in 0..<n {
                let (width,y) = side[i < 6 ? i : n-i-1]
                vertices.append(V((i < 6 ? -w : w)*width,y,z))
                uv.append(CGPoint(x:CGFloat(i)*0.25,y:CGFloat(j)*0.3))
                if j == 0 { continue }
                let a = Int32((j-1)*n+i), b = Int32((j-1)*n+(i+1)%n)
                idx += [a,a+12,b,b,a+12,b+12]
            }
        }
        let end = Int32(vertices.count-n)
        for i in 1...10 {
            let k = Int32(i)
            idx += [0,k,k+1,end,end+k+1,end+k]
        }
        var normals = Array(repeating:V.zero,count:vertices.count)
        for k in stride(from:0,to:idx.count,by:3) {
            let a = Int(idx[k]), b = Int(idx[k+1]), c = Int(idx[k+2])
            let normal = simd_cross(vertices[b]-vertices[a],vertices[c]-vertices[a])
            normals[a] += normal
            normals[b] += normal
            normals[c] += normal
        }
        let geo = SCNGeometry(sources:[
            SCNGeometrySource(vertices:vertices.map { SCNVector3($0) }),
            SCNGeometrySource(normals:normals.map { SCNVector3(simd_length_squared($0)>1e-9 ? simd_normalize($0) : up) }),
            SCNGeometrySource(textureCoordinates:uv)
        ],elements:[SCNGeometryElement(indices:idx,primitiveType:.triangles)])
        geo.firstMaterial = material
        parent.addChildNode(SCNNode(geometry:geo))
    }

    private static func bodywork(_ c: CarSpec) -> SCNNode {
        let node = SCNNode()
        let l = c.length/2, w = c.width/2, axle = c.wheelbase/2
        let roof: Float = c.fancy ? (c.wing ? 0.56 : 0.61) : (c.wing ? 0.76 : 0.70)
        let paint = surface(c.paint,0.22,0.57), glass = surface(0x142337,0.11,0.08)
        let carbon = finish(0x10141c,0.36,metal:0.23)
        let lamp = finish(0xe71a0e), beam = finish(0xe7f8ff)
        lamp.emission.contents = color(0xff1808)
        lamp.emission.intensity = 0.63
        lamp.name = "brakeLED"
        beam.emission.contents = color(0xc4eeff)
        beam.emission.intensity = 2.4
        loft(node,[(-l,w*0.87,-0.23,0.21),(-l+0.18,w*0.96,-0.27,0.28),
                   (-axle,w*0.81,-0.24,0.32),(-0.76,w*0.92,-0.31,0.31),
                   (0.48,w*0.91,-0.31,0.28),(axle,w*0.81,-0.23,0.20),
                   (l-0.24,w*0.95,-0.27,0.14),(l,w*0.77,-0.24,0.035)],paint)
        let cab: Float = c.fancy ? 0.09 : -0.24
        loft(node,[(cab-1.34,w*0.65,0.22,0.33),(cab-0.63,w*0.77,0.22,roof-0.07),
                   (cab-0.29,w*0.78,0.2,roof),(cab+0.27,w*0.79,0.18,roof-0.016),
                   (cab+1.02,w*0.76,0.14,0.26)],glass,taper:0.69)
        loft(node,[(cab-0.58,w*0.54,roof-0.08,roof-0.035),(cab-0.29,w*0.56,roof-0.05,roof+0.019),
                   (cab+0.28,w*0.55,roof-0.055,roof+0.003)],c.fancy ? carbon : paint)
        box(node,V(w*1.71,0.22,0.11),V(0,0.021,-l),carbon,bevel:0.05)
        box(node,V(w*1.5,0.11,0.15),V(0,-0.235,-l),carbon)
        box(node,V(w*1.7,0.055,0.32),V(0,-0.265,l-0.11),carbon,bevel:0.025)
        box(node,V(w*0.86,0.158,0.065),V(0,-0.138,l-0.002),carbon,bevel:0.03)
        for fin in -2...2 {
            box(node,V(0.028,0.106,0.26),V(Float(fin)*0.16,-0.27,-l+0.012),carbon)
        }
        if c.wing {
            box(node,V(w*1.9,0.055,0.28),V(0,0.5,-l+0.16),carbon,bevel:0.025)
        }
        for sign: Float in [-1,1] {
            let x = w*sign
            for z in [-axle,axle] {
                let fender = SCNNode()
                fender.simdPosition = V(x*0.806,0,z)
                node.addChildNode(fender)
                loft(fender,[(-0.58,0.12,-0.10,0.16),(-0.34,0.18,0.065,0.26),
                             (0,0.198,0.155,z<0 ? 0.34 : 0.29),(0.34,0.17,0.052,0.23),
                             (0.58,0.138,-0.1,0.115)],paint)
            }
            box(node,V(0.15,0.095,c.wheelbase-0.85),V(x*0.875,-0.269,0),carbon,bevel:0.035)
            box(node,V(0.245,0.092,0.175),V(x,0.329,cab+0.5),paint,bevel:0.045)
            box(node,V(0.255,0.107,0.065),V(x*0.626,-0.135,l-0.004),carbon,bevel:0.027)
            box(node,V(0.205,0.032,0.30),V(x*0.414,0.206,axle),carbon,bevel:0.016).eulerAngles.x = 0.105
            box(node,V(0.036,0.344,0.077),V(x*0.722,0.42,cab-0.23),carbon).eulerAngles.z = sign*0.20
            box(node,V(0.17,0.031,0.05),V(x*0.88,0.104,-0.37),carbon,bevel:0.014)
            let lens: Float = c.fancy ? 0.76 : 0.49
            box(node,V(lens,0.045,0.042),V(sign*(0.8-lens/2),0.056,-l-0.055),lamp,bevel:0.018)
            box(node,V(0.365,0.046,0.145),V(x*0.66,0.042,l-0.041),beam,bevel:0.019).eulerAngles.y = sign*0.24
            box(node,V(0.24,0.085,0.13),V(x*0.56,-0.183,-l-0.045),finish(0x515966,0.26,metal:0.87),bevel:0.035)
            if c.wing {
                box(node,V(0.049,0.27,0.12),V(x*0.54,0.36,-l+0.19),carbon)
                box(node,V(0.03,0.116,0.33),V(x*0.935,0.5,-l+0.16),paint)
            }
            if c.fancy {
                for k in 0...3 {
                    box(node,V(0.08,0.045,0.55),V(sign*(0.19+Float(k)*0.105),0.306,-l+0.62),carbon)
                }
            }
        }
        return node
    }
}
