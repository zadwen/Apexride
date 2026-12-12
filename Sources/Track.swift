import Foundation
import simd

// Ridge Circuit model, shared with the web build (web/js/track.js). Pure Swift
// with no SceneKit, so the headless race test can run it on macOS.
typealias V = SIMD3<Float>
let up = V(0,1,0)

func smoothstep(_ x: Float,_ lo: Float,_ hi: Float) -> Float {
    if x <= lo { return 0 }
    if x >= hi { return 1 }
    let t = (x-lo)/(hi-lo)
    return t*t*(3-2*t)
}

// Deterministic value noise for terrain and scenery placement.
enum Noise {
    static func hash(_ x: Double,_ z: Double) -> Double {
        let s = sin(x*127.1+z*311.7)*43758.5453
        return s-floor(s)
    }
    static func value(_ x: Double,_ z: Double) -> Double {
        let xi = floor(x), zi = floor(z), xf = x-xi, zf = z-zi
        let u = xf*xf*(3-2*xf), v = zf*zf*(3-2*zf)
        let a = hash(xi,zi), b = hash(xi+1,zi), c = hash(xi,zi+1), d = hash(xi+1,zi+1)
        let ab = a+(b-a)*u
        return ab+(c-a)*v+(a-b-c+d)*u*v
    }
    static func fbm(_ x: Double,_ z: Double) -> Double {
        var s = 0.0, a = 0.5, f = 1.0
        for _ in 0..<5 { s += a*value(x*f,z*f); f *= 2.03; a *= 0.5 }
        return s
    }
}

// Same LCG as the web build.
struct Random {
    private var s: UInt32
    init(_ seed: UInt32) { s = seed }
    mutating func next() -> Float {
        s = s &* 1664525 &+ 1013904223
        return Float(Double(s)/4294967296.0)
    }
}

final class Track {
    static let rail: Float = 10.48     // inner face of the crash barrier
    static let road: Float = 6         // half width of the asphalt
    static let spacing: Float = 1.25

    // x, z, height (m). The start straight runs along +z.
    static let control: [(Float,Float,Float)] = [
        (0,0,0),(0,140,0),(0,300,0.4),(-2,440,1.2),(-22,522,2.2),(-72,556,3.2),(-118,528,4.6),
        (-136,452,7.5),(-180,392,11),(-214,312,14.5),(-268,258,16.5),(-340,262,18),(-414,318,16.5),
        (-478,304,13.5),(-508,228,10.5),(-492,152,8.5),(-522,104,7.4),(-502,36,6),(-470,-64,4),
        (-482,-160,2.2),(-436,-228,1.2),(-372,-204,1),(-332,-124,1.6),(-250,-88,2),(-122,-110,1.2),
        (-58,-164,0.6),(12,-150,0.2),(24,-82,0),
    ]

    let count: Int
    let path: [V]
    let tangents: [V]
    let sides: [V]
    let distances: [Float]
    let curvature: [Float]
    var length: Float { distances[count] }

    struct Query {
        var index = 0
        var distance2: Float = 0
        var height: Float = 0
        var offset: Float = 0
        var sideX: Float = 1, sideZ: Float = 0
        var tanX: Float = 0, tanZ: Float = 1
        var slope: Float = 0
        var progress: Float = 0
    }

    init() {
        // Centripetal Catmull-Rom through the control points, densely sampled.
        let P = Self.control.map { V($0.0,$0.2,$0.1) }
        let m = P.count
        var dense = [V]()
        dense.reserveCapacity(m*240)
        for seg in 0..<m {
            let p0 = P[(seg+m-1)%m], p1 = P[seg], p2 = P[(seg+1)%m], p3 = P[(seg+2)%m]
            let t0: Float = 0
            let t1 = t0+max(1e-4,pow(simd_distance(p0,p1),0.5))
            let t2 = t1+max(1e-4,pow(simd_distance(p1,p2),0.5))
            let t3 = t2+max(1e-4,pow(simd_distance(p2,p3),0.5))
            for k in 0..<240 {
                let t = t1+(t2-t1)*Float(k)/240
                let a1 = p0*((t1-t)/(t1-t0))+p1*((t-t0)/(t1-t0))
                let a2 = p1*((t2-t)/(t2-t1))+p2*((t-t1)/(t2-t1))
                let a3 = p2*((t3-t)/(t3-t2))+p3*((t-t2)/(t3-t2))
                let b1 = a1*((t2-t)/(t2-t0))+a2*((t-t0)/(t2-t0))
                let b2 = a2*((t3-t)/(t3-t1))+a3*((t-t1)/(t3-t1))
                dense.append(b1*((t2-t)/(t2-t1))+b2*((t-t1)/(t2-t1)))
            }
        }
        // Resample at even spacing along the arc.
        var cum: [Float] = [0]
        cum.reserveCapacity(dense.count+1)
        for i in 1...dense.count { cum.append(cum[i-1]+simd_distance(dense[i-1],dense[i%dense.count])) }
        let total = cum[dense.count]
        let n = Int((total/Self.spacing).rounded())
        count = n
        var pts = [V]()
        pts.reserveCapacity(n)
        var k = 0
        for i in 0..<n {
            let s = Float(i)*total/Float(n)
            while cum[k+1] < s { k += 1 }
            let f = (s-cum[k])/(cum[k+1]-cum[k])
            pts.append(simd_mix(dense[k],dense[(k+1)%dense.count],V(repeating:f)))
        }
        path = pts
        var tan = [V](), side = [V](), dist: [Float] = [0]
        for i in 0..<n {
            var t = pts[(i+1)%n]-pts[(i+n-1)%n]
            t.y = 0
            t = simd_normalize(t)
            tan.append(t)
            side.append(simd_normalize(simd_cross(up,t)))      // driver's left
            dist.append(dist[i]+simd_distance(pts[i],pts[(i+1)%n]))
        }
        tangents = tan; sides = side; distances = dist
        // Signed curvature (1/m, + = left-hand bend), smoothed over +/-8 m.
        var raw = [Float](repeating:0,count:n)
        for i in 0..<n {
            let a = tan[(i+n-3)%n], b = tan[(i+3)%n]
            raw[i] = (a.z*b.x-a.x*b.z)/(6*Self.spacing)
        }
        var smooth = [Float](repeating:0,count:n)
        for i in 0..<n {
            var s: Float = 0
            for d in -6...6 { s += raw[(i+d+n)%n] }
            smooth[i] = s/13
        }
        curvature = smooth
    }

    func wrap(_ i: Int) -> Int { ((i%count)+count)%count }
    func yaw(_ i: Int) -> Float { let t = tangents[i]; return atan2(t.x,t.z) }

    // Nearest centreline sample within +/-15 of a hint, projected onto the
    // segment for a continuous height and lateral offset.
    func query(_ x: Float,_ z: Float,hint: Int) -> Query {
        let n = count
        var best = Float.infinity, index = hint
        for d in -15...15 {
            let i = (hint+d+n)%n, p = path[i]
            let dx = x-p.x, dz = z-p.z, dd = dx*dx+dz*dz
            if dd < best { best = dd; index = i }
        }
        let a = path[index], t = tangents[index]
        let ahead = (x-a.x)*t.x+(z-a.z)*t.z >= 0
        let i0 = ahead ? index : (index+n-1)%n, i1 = (i0+1)%n
        let p0 = path[i0], p1 = path[i1]
        let sx = p1.x-p0.x, sz = p1.z-p0.z, len2 = sx*sx+sz*sz
        let u = min(1,max(0,((x-p0.x)*sx+(z-p0.z)*sz)/len2))
        let cx = p0.x+sx*u, cz = p0.z+sz*u
        let s0 = sides[i0], s1 = sides[i1]
        let lx = s0.x+(s1.x-s0.x)*u, lz = s0.z+(s1.z-s0.z)*u
        let ll = (lx*lx+lz*lz).squareRoot()
        let seg = len2.squareRoot()
        var q = Query()
        q.index = index
        q.distance2 = best
        q.height = p0.y+(p1.y-p0.y)*u
        q.offset = ((x-cx)*lx+(z-cz)*lz)/ll
        q.sideX = lx/ll; q.sideZ = lz/ll
        q.tanX = sx/seg; q.tanZ = sz/seg
        q.slope = (p1.y-p0.y)/seg
        q.progress = distances[i0]+seg*u
        return q
    }

    // Global nearest sample, coarse then fine (scenery placement only).
    func nearest(_ x: Float,_ z: Float) -> (index: Int,dist: Float) {
        let n = count
        var best = Float.infinity, bi = 0
        for i in stride(from:0,to:n,by:8) {
            let p = path[i], d = (p.x-x)*(p.x-x)+(p.z-z)*(p.z-z)
            if d < best { best = d; bi = i }
        }
        let coarse = bi
        for d in -8...8 {
            let i = (coarse+d+n)%n, p = path[i], dd = (p.x-x)*(p.x-x)+(p.z-z)*(p.z-z)
            if dd < best { best = dd; bi = i }
        }
        return (bi,best.squareRoot())
    }

    // Terrain follows the circuit near the road and rolls into hills and a
    // ring of mountains further out.
    func terrainHeight(_ x: Float,_ z: Float,near: (index: Int,dist: Float)? = nil) -> Float {
        let nr = near ?? nearest(x,z)
        let base = path[nr.index].y
        let dx = Double(x), dz = Double(z)
        let hills = Float((Noise.fbm(dx*0.0042+3.1,dz*0.0042-7.7)-0.35)*70+Noise.fbm(dx*0.017,dz*0.017)*9)
        let ring = max(0,((x+250)*(x+250)+(z-180)*(z-180)).squareRoot()-620)*0.32
        let mix = smoothstep(nr.dist,14,170)
        let ditch: Float = nr.dist < 11 ? -0.35 : -0.12
        return base+ditch+mix*(hills+ring)
    }

    // Standing-start grid behind the line: two columns, 8 m apart.
    func gridSlot(_ k: Int) -> (index: Int,lateral: Float) {
        let back = 10+Float(k)*8
        return (wrap(-Int((back/Self.spacing).rounded())),k%2 == 0 ? 2.6 : -2.6)
    }

    // Index ranges (i0,i1,side) where |curvature| exceeds k, grown by pad.
    func zones(_ k: Float,pad: Int,outside: Bool = false) -> [(Int,Int,Float)] {
        var out = [(Int,Int,Float)]()
        var i = 0
        while i < count {
            if abs(curvature[i]) < k { i += 1; continue }
            let sign: Float = curvature[i] > 0 ? 1 : -1
            var j = i
            while j < count && abs(curvature[j]) >= k*0.8 && (curvature[j] > 0 ? 1 : -1) == sign { j += 1 }
            out.append((i-pad,j+(outside ? pad*2 : pad),outside ? -sign : sign))
            i = j+1
        }
        return out
    }
}
