import Foundation

// Race rules without any rendering: grid, rivals, nitrous, slipstream, drift
// scoring, positions and results. Same rules as web/js/main.js. The app's
// SceneKit session and the headless race test both drive this class.
final class Entrant {
    let vehicle: Vehicle
    let driver: Driver?
    let name: String
    let isPlayer: Bool
    let slot: Int
    var timing = Timing()
    var finished = false
    var time = 0.0
    var lastLap = 0
    init(vehicle: Vehicle,driver: Driver?,name: String,isPlayer: Bool,slot: Int) {
        self.vehicle = vehicle; self.driver = driver; self.name = name; self.isPlayer = isPlayer; self.slot = slot
    }
}

struct DriftScore {
    var chain: Float = 0
    var mult = 1
    var grace: Float = 0
    var active = false
    var total = 0
    var best = 0
    var points: Int { Int(chain*Float(mult)) }
}

struct RaceResult {
    let name: String
    let car: String
    let isPlayer: Bool
    let time: Double
    let projected: Bool
}

final class RaceCore {
    static let laps = 3
    static let field = 8
    static let playerSlot = 5
    static let countdownLength: Float = 3.6

    let track: Track
    let race: Bool
    private(set) var cars = [Entrant]()
    private(set) var player: Entrant!
    var vehicles: [Vehicle] { cars.map { $0.vehicle } }
    private(set) var countdown = RaceCore.countdownLength
    private(set) var raceTime = 0.0
    private(set) var drift = DriftScore()
    private(set) var toast = ""
    private(set) var toastTime: Float = 0
    private(set) var offRoad = false
    private(set) var wrongWay = false
    private(set) var stuck: Float = 0
    private(set) var fraction: Float = 0
    private(set) var finished = false
    private(set) var results = [RaceResult]()
    private(set) var position = 1
    private var finishDelay: Float = 2.5
    private var lastHit: Float = -1
    private var clock: Float = 0
    var impact: Float = 0          // strongest hit since the HUD last read it
    var shake: Float = 0           // camera shake 0..1

    init(track: Track,line: RacingLine,spec: CarSpec,assist: Assist,race: Bool) {
        self.track = track
        self.race = race
        let names = Rivals.names.shuffled(), paints = Rivals.paints.shuffled()
        let garage = CarSpec.garage
        let selection = garage.firstIndex { $0.id == spec.id } ?? 0
        var r = 0
        for slot in 0..<(race ? Self.field : 1) {
            let isPlayer = !race || slot == Self.playerSlot
            let carSpec = isPlayer ? spec : garage[(selection+1+r)%garage.count].painted(paints[r%paints.count])
            let v = Vehicle(carSpec,track:track,assist:isPlayer ? assist : .full)
            var timing = Timing()
            if race {
                let g = track.gridSlot(slot)
                v.reset(g.index,lateral:g.lateral)
                timing.previous = g.index
                timing.progress = g.index-track.count
            } else {
                v.reset(0)
            }
            v.dyn.tank = isPlayer ? 0.5 : 0.4
            var driver: Driver?
            if !isPlayer {
                // Faster drivers start further up the grid.
                let pace: Float = 0.86+0.07*(1-Float(slot)/Float(Self.field))+Float.random(in:-0.01...0.01)
                driver = Driver(v,line:line,skill:pace,bias:Float(r%3-1)*0.5)
            }
            let e = Entrant(vehicle:v,driver:driver,name:isPlayer ? "YOU" : names[r%names.count],isPlayer:isPlayer,slot:slot)
            e.timing = timing
            cars.append(e)
            if isPlayer { player = e } else { r += 1 }
        }
    }

    var going: Bool { countdown <= 0 }

    // Unwrapped distance covered since the start (m), for positions and gaps.
    func covered(_ e: Entrant) -> Double {
        if e.finished { return 1e9-e.time }
        let t = e.timing
        let lapPart = Double(t.lap-1)*Double(track.length)
        if t.progress >= 0 { return lapPart+Double(track.distances[min(track.count,t.progress)]) }
        return lapPart+Double(t.progress)*Double(track.length)/Double(track.count)
    }
    func standings() -> [Entrant] { cars.sorted { covered($0) > covered($1) } }

    func say(_ text: String,_ time: Float = 1.6) { toast = text; toastTime = time }

    func recover(penalty: Bool = true) {
        player.vehicle.reset(player.timing.previous)
        offRoad = false; wrongWay = false; stuck = 0
        loseDrift()
        if penalty && going { player.timing.elapsed += 2; say("RECOVERED  +2 S") }
    }

    // Slipstream: within 4-30 m behind another car and roughly in line.
    private func slipstream(_ e: Entrant) -> Float {
        let v = e.vehicle, fx = sin(v.yaw), fz = cos(v.yaw)
        guard v.speed >= 18 else { return 0 }
        var best: Float = 0
        for o in cars where o !== e {
            let dx = o.vehicle.x-v.x, dz = o.vehicle.z-v.z
            let along = dx*fx+dz*fz, side = abs(dx*fz-dz*fx)
            if along > 4 && along < 30 && side < 1.8 { best = max(best,1-(along-4)/26) }
        }
        return best
    }

    // One fixed physics step for every car. `grip` is the weather's grip
    // multiplier (for the AI speed profile) and `wet` the road wetness.
    func step(_ controls: Controls,wet: Float,grip: Float) {
        let dt = Vehicle.step
        toastTime -= dt
        if !going {
            countdown -= dt
            if countdown <= 0 { for e in cars { e.timing.elapsed = Double(-countdown) } }
        } else { raceTime += Double(dt) }
        let all = vehicles
        for e in cars {
            let v = e.vehicle
            v.wet = wet
            e.driver?.setGrip(grip)
            let input: Controls
            if !going { input = Controls(steer:0,gas:0,brake:1) }
            else if e.isPlayer { input = finished ? Controls(steer:0,gas:0,brake:0.4) : controls }
            else if e.finished { input = Controls(steer:e.driver!.control(all,dt:dt).steer,gas:0,brake:0.3) }
            else { input = e.driver!.control(all,dt:dt) }
            v.draft = going ? slipstream(e) : 0
            // Nitrous trickles back; slipstreaming fills it faster.
            if going { v.dyn.tank = min(1,v.dyn.tank+dt*(0.01+0.05*v.draft)*(e.isPlayer ? 1 : 1.4)) }
            v.step(input,dt:dt)
            if going && !e.finished {
                e.timing.elapsed += Double(dt)
                if e.timing.visit(v.index,count:track.count) {
                    e.finished = true
                    e.time = e.timing.total
                    if e.isPlayer { finished = true }
                } else if e.isPlayer && !e.timing.splits.isEmpty && e.lastLap != e.timing.splits.count {
                    e.lastLap = e.timing.splits.count
                    say("LAP \(e.lastLap)  "+clockText(e.timing.splits.last!),2.2)
                }
            }
        }
        let v = player.vehicle
        if cars.count > 1 {
            let hit = resolveContacts(all,focus:v)
            if hit > 1.5 { impact = max(impact,hit); loseDrift() }
        }
        if v.q.distance2 > 225 { recover(); return }
        offRoad = v.grass
        stuck = going && v.speed < 1 && controls.gas > 0.5 ? stuck+dt : 0
        let t = track.tangents[v.q.index]
        wrongWay = v.vx*t.x+v.vz*t.z < -3
        if going { fraction = player.finished ? 1 : track.distances[min(track.count,max(0,player.timing.progress))]/track.length }
        if v.impact > 0 {
            if clock-lastHit > 0.35 { impact = max(impact,v.impact); lastHit = clock; shake = min(1,v.impact/10); loseDrift() }
            v.impact = 0
        }
        shake = max(0,shake-dt*3)
        if going && !finished { scoreDrift(dt) }
        // Mild catch-up: rivals far ahead ease off, rivals far behind push.
        if race && going {
            let mine = covered(player)
            for e in cars { e.driver?.rubber = 1-bound(Float((covered(e)-mine)/2500),-0.05,0.05) }
        }
        clock += dt
        if finished && results.isEmpty {
            finishDelay -= dt
            if finishDelay <= 0 { finish() }
        }
    }

    // Points flow while the car is sideways at speed; drifts linked within
    // 1.6 s raise the multiplier (up to x5). Drifting refills nitrous.
    private func scoreDrift(_ dt: Float) {
        let v = player.vehicle
        let beta = abs(v.beta), sp = v.forwardSpeed
        let sideways = beta > 0.17 && beta < 1.4 && sp > 9 && !v.grass
        if sideways {
            if !drift.active && drift.grace > 0 { drift.mult = min(5,drift.mult+1) }
            drift.active = true
            drift.grace = 1.6
            drift.chain += dt*sp*beta*57.3*0.55
            v.dyn.tank = min(1,v.dyn.tank+dt*0.05*bound(beta/0.5))
        } else if drift.active || drift.chain > 0 {
            drift.active = false
            drift.grace -= dt
            if v.grass || v.speed < 4 { loseDrift() }
            else if drift.grace <= 0 { bankDrift() }
        }
    }
    private func bankDrift() {
        let pts = drift.points
        if pts >= 150 {
            drift.total += pts
            drift.best = max(drift.best,pts)
            player.vehicle.dyn.tank = min(1,player.vehicle.dyn.tank+min(0.25,Float(pts)/12000))
            let word = pts > 6000 ? "INSANE DRIFT" : (pts > 2500 ? "GREAT DRIFT" : "DRIFT")
            say("\(word)  +\(pts)")
        }
        drift.chain = 0; drift.mult = 1; drift.grace = 0; drift.active = false
    }
    private func loseDrift() {
        if drift.points > 400 { say("DRIFT LOST") }
        drift.chain = 0; drift.mult = 1; drift.grace = 0; drift.active = false
    }

    private func finish() {
        if drift.chain > 0 { bankDrift() }
        // Rivals still running get a projected time from their pace so far.
        let total = Double(Self.laps)*Double(track.length)
        let elapsed = raceTime
        results = standings().map { e -> RaceResult in
            if e.finished { return RaceResult(name:e.name,car:e.vehicle.spec.name,isPlayer:e.isPlayer,time:e.time,projected:false) }
            let dist = max(1,covered(e))
            return RaceResult(name:e.name,car:e.vehicle.spec.name,isPlayer:e.isPlayer,time:elapsed*total/dist,projected:true)
        }.sorted { $0.time < $1.time }
        position = (results.firstIndex { $0.isPlayer } ?? 0)+1
    }
    var done: Bool { !results.isEmpty }
}

// Weather state (no rendering): clouds, rain, wet road, lightning schedule.
struct WeatherState {
    enum Mode: String, CaseIterable {
        case dynamic, clear, rain, storm
        var label: String {
            switch self {
            case .dynamic: return "CHANGING"
            case .clear: return "CLEAR"
            case .rain: return "RAIN"
            case .storm: return "STORM"
            }
        }
    }
    struct Shift { let at: Float; let cloud: Float; let rain: Float }
    var cloud: Float = 0.2, rain: Float = 0, wet: Float = 0, flash: Float = 0
    private var time: Float = 0
    private var target = Shift(at:0,cloud:0.2,rain:0)
    private var events = [Shift]()
    private(set) var thunder = [Float]()

    mutating func reset(_ mode: Mode) {
        time = 0; events = []; thunder = []
        switch mode {
        case .clear: cloud = 0.18; rain = 0; wet = 0; target = Shift(at:0,cloud:0.25,rain:0)
        case .rain: cloud = 0.85; rain = 0.55; wet = 0.8; target = Shift(at:0,cloud:0.88,rain:0.6)
        case .storm: cloud = 1; rain = 0.95; wet = 1; target = Shift(at:0,cloud:1,rain:1)
        case .dynamic:
            // Dry start, clouds build, a shower (sometimes a storm), then it clears.
            cloud = Float.random(in:0.25...0.45); rain = 0; wet = 0
            target = Shift(at:0,cloud:cloud,rain:0)
            let t0 = Float.random(in:25...50)
            let heavy = Float.random(in:0...1) < 0.4
            let peakCloud: Float = heavy ? 1 : 0.9, peakRain: Float = heavy ? 1 : 0.65, firstRain: Float = heavy ? 0.6 : 0.4
            events = [Shift(at:t0,cloud:0.7,rain:0),
                      Shift(at:t0+25,cloud:0.9,rain:firstRain),
                      Shift(at:t0+60,cloud:peakCloud,rain:peakRain),
                      Shift(at:t0+150+Float.random(in:0...40),cloud:0.6,rain:0.1),
                      Shift(at:t0+190+Float.random(in:0...40),cloud:0.35,rain:0)]
        }
    }

    var label: String {
        if rain > 0.8 { return "STORM" }
        if rain > 0.35 { return "HEAVY RAIN" }
        if rain > 0.05 { return "LIGHT RAIN" }
        if wet > 0.25 { return "DRYING" }
        if cloud > 0.6 { return "OVERCAST" }
        if cloud > 0.35 { return "CLOUDY" }
        return "CLEAR"
    }
    var dim: Float { bound((cloud-0.35)/0.65) }
    var grip: Float { 1-0.3*wet }

    // Advance; returns how many thunderclaps are due now.
    mutating func update(_ dt: Float,live: Bool) -> Int {
        time += dt
        while let first = events.first, first.at <= time { target = first; events.removeFirst() }
        cloud += bound(target.cloud-cloud,-dt/20,dt/20)
        rain += bound(target.rain-rain,-dt/14,dt/14)
        // The track soaks quickly in rain and dries slowly afterwards.
        let soak: Float = rain > 0.03 ? dt*(0.02+rain*0.05) : -dt*(0.009+(1-cloud)*0.01)
        wet = bound(wet+soak)
        flash = max(0,flash-dt*5)
        if live && rain > 0.8 && Float.random(in:0...1) < dt*0.06 {
            flash = 1
            thunder.append(Float.random(in:0.6...3.1))
        }
        thunder = thunder.map { $0-dt }
        let due = thunder.filter { $0 <= 0 }.count
        thunder.removeAll { $0 <= 0 }
        return due
    }
}
