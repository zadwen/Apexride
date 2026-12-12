import Foundation

// Same tuning as web/js/dynamics.js. mu: road-tyre peak friction. cda / cla:
// drag and downforce areas (m², x ½ρv²). aeroFront: share of downforce on the
// front axle. rearWeight: static share of mass on the rear axle.
struct CarSpec: Identifiable {
    let id: String
    let name: String
    let kind: String
    var paint: Int
    let kg, torque, lock, grip, limit: Float
    let length, width, wheelbase: Float
    let wing: Bool
    let mu, cda, cla, aeroFront, rearWeight: Float
    var fancy: Bool { kind != "GT" }
    func painted(_ hex: Int) -> CarSpec { var copy = self; copy.paint = hex; return copy }
    static let garage: [CarSpec] = [
        .init(id:"velocita",name:"Velocita GT",kind:"GT",paint:0xff4817,kg:1390,torque:435,lock:0.47,grip:1.39,limit:66,length:4.45,width:1.91,wheelbase:2.68,wing:false,mu:1.12,cda:0.66,cla:0.35,aeroFront:0.45,rearWeight:0.50),
        .init(id:"strada",name:"Strada RS",kind:"GT",paint:0x1ac9e0,kg:1180,torque:395,lock:0.52,grip:1.54,limit:63,length:4.18,width:1.86,wheelbase:2.49,wing:true,mu:1.16,cda:0.70,cla:0.62,aeroFront:0.40,rearWeight:0.52),
        .init(id:"solara",name:"Solara S",kind:"Supercar",paint:0xf6bf28,kg:1310,torque:560,lock:0.46,grip:1.48,limit:77,length:4.57,width:2.0,wheelbase:2.74,wing:false,mu:1.18,cda:0.62,cla:0.70,aeroFront:0.42,rearWeight:0.58),
        .init(id:"vanta",name:"Vanta XR",kind:"Hypercar",paint:0xb197ff,kg:1450,torque:690,lock:0.43,grip:1.56,limit:86,length:4.75,width:2.04,wheelbase:2.82,wing:true,mu:1.22,cda:0.66,cla:1.15,aeroFront:0.40,rearWeight:0.59),
    ]
}

// Driver aids: traction control cap (x grip), ABS, stability control,
// steering speed reduction, and the drift guard that turns spins into slides.
struct Assist: Equatable {
    let id: String
    let label: String
    let tc: Float
    let abs: Bool
    let esc: Float
    let steer: Float
    let guardRate: Float
    static let full = Assist(id:"full",label:"FULL",tc:0.95,abs:true,esc:1.0,steer:1.0,guardRate:1.0)
    static let sport = Assist(id:"sport",label:"SPORT",tc:1.25,abs:true,esc:0.35,steer:0.8,guardRate:0.6)
    static let off = Assist(id:"off",label:"OFF",tc:9,abs:false,esc:0,steer:0.6,guardRate:0)
    static let all = [full,sport,off]
}

struct Controls {
    var steer: Float = 0
    var gas: Float = 0
    var brake: Float = 0
    var drift = false
    var boost = false
}

func bound(_ value: Float,_ lower: Float = 0,_ upper: Float = 1) -> Float {
    min(upper,max(lower,value))
}
// Exact exponential response to a held target. Same time constant at any rate.
func blend(_ rate: Float,_ dt: Float) -> Float { 1-exp(-rate*dt) }

struct Dynamics {
    static let ratios: [Float] = [3.24,2.19,1.6,1.26,1.02,0.83]
    static let radius: Float = 0.345
    static let finalDrive: Float = 3.52
    static let rideHeight: Float = 0.586
    var gear = 1
    var rpm: Float = 980
    var steering: Float = 0
    var gas: Float = 0
    var brake: Float = 0
    var drift: Float = 0
    var dirt: Float = 0
    var slip: Float = 0
    var shiftDelay: Float = 0
    var boost: Float = 0
    var tank: Float = 1
    var ratio: Float { Self.ratios[gear-1]*Self.finalDrive }

    // Crank torque peaks at 4650 rpm. Transmission efficiency, gear reduction
    // and tyre radius convert it to total tractive force at the rear axle (N).
    static func engineForce(rpm: Float,torque: Float,ratio: Float) -> Float {
        let x = (rpm-4650)/4100
        let curve = max(0.38,1-0.43*x*x)
        let limiter = bound((7900-rpm)/500)
        return torque*curve*ratio*0.87*limiter/radius
    }

    // Returns the requested rear-axle drive force in newtons (negative is
    // engine braking). `spin` is extra rear-wheel speed from wheelspin (m/s).
    mutating func update(_ input: Controls,car: CarSpec,speed: Float,lateral: Float,grass: Bool,
                         dt: Float,assist: Assist,spin: Float) -> Float {
        let v = abs(speed)
        brake += (bound(input.brake)-brake)*blend(17,dt)
        gas += (bound(input.gas)*(1-brake)-gas)*blend(10,dt)
        drift += ((input.drift ? 1 : 0)-drift)*blend(14,dt)
        dirt += ((grass ? 1 : 0)-dirt)*blend(6,dt)
        boost += ((input.boost ? 1 : 0)-boost)*blend(8,dt)
        // A real rack angle, reduced with speed only as much as a driver would.
        // Opposite lock up to the body slip angle is always allowed.
        let alpha = atan2(lateral,max(5,v))
        slip += (alpha-slip)*blend(12,dt)
        let reduce: Float = 1/(1+v*v/(1100*assist.steer+500))
        let maxAngle: Float = min(car.lock,car.lock*reduce+0.035+abs(slip)*0.85)
        let want = bound(input.steer,-1,1)*maxAngle
        let rate: Float = 2.6+4*reduce
        steering += bound(want-steering,-rate*dt,rate*dt)
        let shaft: Float = (v+max(0,spin))*60/(2*Float.pi*Self.radius)
        shiftDelay = max(0,shiftDelay-dt)
        if shiftDelay == 0 {
            if shaft*ratio > 7350 && gear < 6 { gear += 1; shiftDelay = 0.16 }
            else if shaft*ratio < (brake > 0.2 ? 4300 : 3300) && gear > 1 { gear -= 1; shiftDelay = 0.18 }
        }
        let idle: Float = 950+gas*1500*bound(1-v/3)
        let target = max(idle,shaft*ratio)
        rpm += (min(8050,target)-rpm)*blend(16,dt)
        let thrust = Self.engineForce(rpm:rpm,torque:car.torque,ratio:ratio)
        let cut: Float = shiftDelay > 0.08 ? 0.15 : 1
        // Nitrous: +55 % torque while held and the tank has charge.
        let nitro: Float = 1+0.55*boost*(tank > 0 ? 1 : 0)
        let drive: Float = min(thrust*nitro,car.kg*11)*gas*(1-0.5*dirt)*cut
        let revs: Float = rpm/8000
        let engineBrake: Float = (1-gas)*ratio*0.9*revs*38/Self.radius*(v > 1 ? 1 : 0)
        return drive-engineBrake
    }
}
