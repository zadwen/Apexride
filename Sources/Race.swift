import SwiftUI
import SceneKit
import GameController
import simd

enum Phase { case menu, countdown, racing, paused, finished }
enum Key: Hashable { case left, right, gas, brake, drift }

final class Race: NSObject, ObservableObject {
    let track = TrackScene()
    private(set) var car: VehicleController!
    private let sound = RaceAudio()
    @Published var phase = Phase.menu
    @Published var reduced = ProcessInfo.processInfo.isLowPowerModeEnabled
    @Published var muted = false
    @Published var best = UserDefaults.standard.double(forKey: "ridge.best3")
    var keys = Set<Key>()
    var timing = Timing()
    var countdown = 3.0
    var fraction: Float = 0
    var wrongWay = false
    var offRoad = false
    private var link: CADisplayLink?
    private var last = 0.0, refresh = 0.0, impactTime = 0.0
    private var was = Phase.racing
    private var menuButton = false
    private var oldVelocity = V.zero
    private var eye = V.zero
    private var heading = V(0,0,1)
    override init() {
        super.init()
        car = VehicleController(track.scene)
        track.scene.isPaused = true
        showMenu()
    }
    func attach() {
        guard link == nil else { return }
        let display = CADisplayLink(target: self,selector: #selector(tick(_:)))
        display.preferredFramesPerSecond = 60
        display.add(to: .main,forMode: .common)
        link = display
    }
    func detach() { link?.invalidate(); link = nil; sound.stop() }
    func showMenu() {
        keys.removeAll()
        sound.stop()
        track.scene.isPaused = true
        phase = .menu
        car.reset(track.path[0],0)
        track.camera.simdPosition = V(-3.7,1.45,-5.3)
        track.camera.look(at: SCNVector3(0,0.65,0.3))
        light(.zero)
    }
    func start() {
        keys.removeAll()
        timing = Timing()
        fraction = 0
        wrongWay = false
        offRoad = false
        countdown = 3
        recover()
        phase = .countdown
        last = 0
        track.scene.isPaused = false
        if !muted { sound.start() }
    }
    func pause() {
        guard phase == .racing || phase == .countdown else { return }
        was = phase
        phase = .paused
        track.scene.isPaused = true
        keys.removeAll()
        sound.stop()
    }
    func resume() {
        phase = was
        last = 0
        track.scene.isPaused = false
        if !muted { sound.start() }
    }
    func recover() {
        let i = timing.previous
        if phase == .racing && countdown <= 0 { timing.elapsed += 2 }
        car.reset(track.path[i],track.yaw(i))
        heading = track.tangent(i)
        oldVelocity = .zero
        chase(track.path[i]+up*0.72,heading,1)
    }
    private func light(_ p: V) {
        track.sun.simdPosition = p+V(-23,42,18)
        track.sun.look(at: SCNVector3(p))
    }
    private func chase(_ p: V,_ f: V,_ dt: Float) {
        heading = simd_normalize(heading+(f-heading)*min(1,dt*6))
        let distance = 6.6+car.speed*0.026
        eye += (p-heading*distance+up*2.7-eye)*min(1,dt*14)
        track.camera.simdPosition = eye
        track.camera.look(at: SCNVector3(p+heading*4+up*0.56))
        light(p)
    }
    @objc private func tick(_ display: CADisplayLink) {
        let now = display.timestamp
        let pad = GCController.controllers().first?.extendedGamepad
        let pressed = pad?.buttonMenu.isPressed ?? false
        if pressed && !menuButton {
            switch phase {
            case .paused: resume()
            case .racing,.countdown: pause()
            default: start()
            }
        }
        menuButton = pressed
        guard phase == .racing || phase == .countdown else { return }
        let seconds = last == 0 ? 0 : max(0,now-last)
        last = now
        let dt = Float(min(0.05,seconds))
        let p = car.chassis.presentation.simdWorldPosition
        let f = car.chassis.presentation.simdOrientation.act(V(0,0,1))
        let velocity = V(car.body.velocity)
        var index = timing.previous
        var nearest = Float.infinity
        for i in track.path.indices {
            let d = simd_distance_squared(p,track.path[i])
            if d < nearest { nearest = d; index = i }
        }
        if nearest > 225 || car.chassis.presentation.simdWorldUp.y < 0.15 {
            recover()
            return
        }
        let offset = abs(simd_dot(p-track.path[index],track.sides[index]))
        offRoad = offset > 6
        wrongWay = simd_dot(velocity,track.tangent(index)) < -3
        var input = Controls()
        if phase == .countdown {
            countdown -= seconds
            input.brake = 1
            if countdown <= 0 { phase = .racing; timing.elapsed = -countdown }
        } else {
            timing.elapsed += seconds
            if timing.visit(index,count: track.count) {
                phase = .finished
                track.scene.isPaused = true
                sound.stop()
                keys.removeAll()
                if best == 0 || timing.total < best {
                    best = timing.total
                    UserDefaults.standard.set(best,forKey: "ridge.best3")
                }
                return
            }
            fraction = timing.progress < 0 ? 0 : track.distances[timing.progress]/track.length
            let axis = pad?.leftThumbstick.xAxis.value ?? 0
            input.steer = keys.contains(.left) ? 1 : (keys.contains(.right) ? -1 : (abs(axis) > 0.09 ? -axis : 0))
            input.gas = keys.contains(.gas) ? 1 : (pad?.rightTrigger.value ?? 0)
            input.brake = keys.contains(.brake) ? 1 : (pad?.leftTrigger.value ?? 0)
            input.drift = keys.contains(.drift) || (pad?.buttonA.isPressed ?? false)
            if input.brake > 0.1 { input.gas = 0 }
        }
        car.update(input,dt: dt,grass: offRoad)
        let impact = offset > 8 && simd_distance(oldVelocity,velocity) > 2 && now-impactTime > 0.35
        if impact { impactTime = now }
        oldVelocity = velocity
        sound.mix(car.rpm,car.slide,impact: impact)
        chase(p,f,dt)
        if now-refresh > 1.0/24 { objectWillChange.send(); refresh = now }
    }
}
