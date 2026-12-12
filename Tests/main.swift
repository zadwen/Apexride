import Foundation
import simd

// Built by build.sh with the pure-Swift game core (no SceneKit):
//   swiftc Sources/{Timing,Dynamics,Track,Vehicle,AI,RaceCore}.swift Tests/main.swift
var trial = Timing()
for index in [479,0,1,0,479,0] {
    precondition(!trial.visit(index,count: 480))
}
precondition(trial.progress == 0 && trial.splits.isEmpty)
for lap in 1...3 {
    trial.elapsed = Double(lap*60)
    for index in 1...480 {
        let finished = trial.visit(index%480,count: 480)
        precondition(finished == (lap == 3 && index == 480))
    }
}
precondition(trial.splits == [60,120,180] && trial.total == 360)
precondition(clockText(65.125) == "01:05.125")
var jump = Timing()
precondition(!jump.visit(300,count: 480) && jump.progress == 0)
print("Timing tests passed")

var budget = RenderBudget()
for _ in 0..<60 { budget.observe(1.0/60) }
precondition(budget.fps == 60 && budget.tier == 0)
for _ in 0..<30 { budget.observe(1.0/30) }
precondition(budget.fps == 30 && budget.tier == 0)
for _ in 0..<90 { budget.observe(1.0/30) }
precondition(budget.tier == 2)
budget.observe(12)
for _ in 0..<300 { budget.observe(1.0/60) }
precondition(budget.fps == 60 && budget.tier == 1)
for _ in 0..<300 { budget.observe(1.0/60) }
precondition(budget.tier == 0)
print("Adaptive resolution tests passed")

// Circuit: same shape as the web build (closed, sane curvature).
let track = Track()
precondition(track.length > 1500 && track.length < 4000, "track length \(track.length)")
precondition(simd_distance(track.path[0],track.path[track.count-1]) < 2)
let tightest = track.curvature.map { abs($0) }.max()!
precondition(1/tightest > 20, "tightest radius \(1/tightest)")
print(String(format:"Track: %.0f m, %d samples, tightest radius %.1f m",track.length,track.count,1/tightest))

let line = RacingLine(track)

// Every car laps twice under AI control: finite state, inside the barriers,
// believable lap times.
for spec in CarSpec.garage {
    let v = Vehicle(spec,track:track,assist:.full)
    let d = Driver(v,line:line,skill:0.97)
    var timing = Timing()
    var t: Float = 0, worst: Float = 0, top: Float = 0
    while t < 400 && timing.splits.count < 2 {
        v.step(d.control([v],dt:Vehicle.step))
        precondition([v.x,v.z,v.vx,v.vz,v.r].allSatisfy { $0.isFinite }, "\(spec.name) state not finite")
        timing.elapsed += Double(Vehicle.step)
        _ = timing.visit(v.index,count:track.count)
        worst = max(worst,abs(v.q.offset))
        top = max(top,v.speed)
        t += Vehicle.step
    }
    precondition(timing.splits.count == 2, "\(spec.name) did not complete two laps")
    precondition(worst < Track.rail, "\(spec.name) left the circuit")
    precondition(timing.splits.allSatisfy { $0 > 50 && $0 < 170 }, "\(spec.name) lap times \(timing.splits)")
    print(String(format:"%@  laps %.2f / %.2f  top %.0f km/h  max offset %.2f m",spec.name,timing.splits[0],timing.splits[1],top*3.6,worst))
}

// Full race: eight cars, the player seat driven by an AI as well.
for (n,weather) in [(Float(0),Float(1)),(Float(1),Float(0.7))].enumerated() {
    let core = RaceCore(track:track,line:line,spec:CarSpec.garage[n],assist:.sport,race:true)
    let pilot = Driver(core.player.vehicle,line:line,skill:0.95)
    var steps = 0
    while !core.done && steps < 120*600 {
        let input = core.going ? pilot.control(core.vehicles,dt:Vehicle.step) : Controls()
        core.step(input,wet:weather.0,grip:weather.1)
        steps += 1
        for v in core.vehicles { precondition([v.x,v.z,v.vx,v.vz].allSatisfy { $0.isFinite }, "race state not finite") }
    }
    precondition(core.done, "race did not finish")
    precondition(core.results.count == RaceCore.field)
    precondition(core.results.filter { !$0.projected }.count >= 2, "too few cars finished")
    print("Race (wet \(weather.0)): P\(core.position), winner \(core.results[0].name) \(clockText(core.results[0].time)), drift score \(core.drift.total)")
}
print("Game core tests passed")
