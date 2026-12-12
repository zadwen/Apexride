import Foundation

struct CarSpec: Identifiable {
    let id: String
    let name: String
    let kind: String
    let paint: Int
    let kg, torque, lock, grip, limit: Float
    let length, width, wheelbase: Float
    let wing: Bool
    var fancy: Bool { kind != "GT" }
    static let garage: [CarSpec] = [
        .init(id:"velocita",name:"Velocita GT",kind:"GT",paint:0xff4817,kg:1390,torque:435,lock:0.47,grip:1.39,limit:66,length:4.45,width:1.91,wheelbase:2.68,wing:false),
        .init(id:"strada",name:"Strada RS",kind:"GT",paint:0x1ac9e0,kg:1180,torque:395,lock:0.52,grip:1.54,limit:63,length:4.18,width:1.86,wheelbase:2.49,wing:true),
        .init(id:"solara",name:"Solara S",kind:"Supercar",paint:0xf6bf28,kg:1310,torque:560,lock:0.46,grip:1.48,limit:77,length:4.57,width:2.0,wheelbase:2.74,wing:false),
        .init(id:"vanta",name:"Vanta XR",kind:"Hypercar",paint:0xb197ff,kg:1450,torque:690,lock:0.43,grip:1.56,limit:86,length:4.75,width:2.04,wheelbase:2.82,wing:true)
    ]
}

struct Controls {
    var steer: Float = 0
    var gas: Float = 0
    var brake: Float = 0
    var drift = false
}

func bound(_ value: Float,_ lower: Float = 0,_ upper: Float = 1) -> Float {
    min(upper,max(lower,value))
}
// Exact exponential response to a held target. Same time constant at 30 and 60 Hz.
func blend(_ rate: Float,_ dt: Float) -> Float { 1-exp(-rate*dt) }

struct Dynamics {
    static let ratios: [Float] = [3.24,2.19,1.6,1.26,1.02,0.83]
    static let radius: Float = 0.345
    static let finalDrive: Float = 3.52
    var gear = 1
    var rpm: Float = 980
    var steering: Float = 0
    var gas: Float = 0
    var brake: Float = 0
    var drift: Float = 0
    var dirt: Float = 0
    var slip: Float = 0
    var shiftDelay: Float = 0
    var ratio: Float { Self.ratios[gear-1]*Self.finalDrive }

    // Crank torque peaks at 4650 rpm. Transmission efficiency, gear reduction
    // and tire radius convert it to total tractive force at the rear axle (N).
    static func engineForce(rpm: Float, torque: Float, ratio: Float) -> Float {
        let x = (rpm-4650)/4100
        let curve = max(0.38,1-0.43*x*x)
        let limiter = bound((7900-rpm)/500)
        return torque*curve*ratio*0.87*limiter/radius
    }

    // Saturating force estimate with progressive breakaway past 8 degrees.
    // SceneKit supplies the actual cornering impulse. Use this curve to limit
    // wheel grip, avoiding a second competing lateral force on the chassis.
    static func lateralForce(_ angle: Float,load: Float,mu: Float) -> Float {
        let peak = tanh(angle*11)
        let falloff = 1-0.28*bound((abs(angle)-0.14)/0.36)
        return -mu*load*peak*falloff
    }
    mutating func update(_ input: Controls,car: CarSpec,speed: Float,lateral: Float,
                         grass: Bool,dt: Float) -> Float {
        let v = abs(speed)
        let s = blend(9,dt)
        brake += (bound(input.brake)-brake)*blend(17,dt)
        gas += (bound(input.gas)*(1-brake)-gas)*s
        drift += ((input.drift ? 1 : 0)-drift)*blend(12,dt)
        dirt += ((grass ? 1 : 0)-dirt)*blend(6,dt)
        // Avoid asking for a parking-lock turn at 200 km/h.
        let maxAngle = min(car.lock,atan(car.wheelbase*13/max(1,v*v))+0.044)
        steering += (bound(input.steer,-1,1)*maxAngle-steering)*s
        let alpha = atan2(lateral,max(5,v))
        slip += (alpha-slip)*blend(12,dt)
        let shaft = v*60/(2*Float.pi*Self.radius)
        shiftDelay = max(0,shiftDelay-dt)
        if shiftDelay == 0 {
            if shaft*ratio > 7150 && gear < 6 { gear += 1; shiftDelay = 0.21 }
            else if shaft*ratio < 3450 && gear > 1 { gear -= 1; shiftDelay = 0.22 }
        }
        let target = max(980+gas*1400,shaft*ratio)
        rpm += (min(8000,target)-rpm)*blend(14,dt)
        let thrust = Self.engineForce(rpm:rpm,torque:car.torque,ratio:ratio)
        let cut = shiftDelay > 0.13 ? Float(0.65) : 1
        let traction = (1-0.57*dirt)*(1-drift)*bound((car.limit-v)/4)*cut
        return min(thrust,car.kg*8.7)*gas*traction
    }
}
