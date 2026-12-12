import SwiftUI
import SceneKit
import GameController
import simd

enum Phase { case menu, countdown, racing, paused, finished }
enum Key: Hashable { case left, right, gas, brake, drift }
struct Dashboard {
    var timing = Timing()
    var countdown = 3.0
    var fraction: Float = 0
    var wrongWay = false
    var offRoad = false
    var speed: Float = 0
    var gear = 1
    var rpm: Float = 0
    var slip: Float = 0
    var impact = false
    var finished = false
    var budget = RenderBudget()
}

// The renderer owns all live car state. Only value snapshots cross to SwiftUI.
final class DriveSession: NSObject, SCNSceneRendererDelegate, SCNPhysicsContactDelegate {
    let track: TrackScene
    let car: VehicleController
    private let mutex = NSLock()
    private var keys = Set<Key>()
    private var recovery = false, resetClock = true, running = true
    private var previous: TimeInterval?
    private var dashboard = Dashboard()
    private var chase = ChaseCamera()
    private var step: Float = 0
    private var refresh = -1.0, lastHit = -1.0, daylight = 0.0
    private var railContact = false
    private var activeFrame = false
    var onFrame: ((Dashboard)->Void)?

    init(track: TrackScene,spec: CarSpec,detailed: Bool) {
        self.track = track
        car = VehicleController(track.scene,spec:spec,detailed:detailed)
        super.init()
        track.scene.physicsWorld.contactDelegate = self
        recover()
    }
    func hold(_ key: Key,_ value: Bool) {
        mutex.lock(); defer { mutex.unlock() }
        if value && running { keys.insert(key) } else { keys.remove(key) }
    }
    func setRunning(_ enabled: Bool) {
        mutex.lock()
        running = enabled
        resetClock = true
        keys.removeAll()
        mutex.unlock()
    }
    func requestRecovery() { mutex.lock(); recovery = true; mutex.unlock() }
    private func recover() {
        let i = dashboard.timing.previous
        let p = track.path[i], direction = track.tangent(i)
        car.reset(p,direction)
        chase = ChaseCamera()
        chase.follow(track.camera,position:p+up*VehicleRig.rideHeight,forward:direction,speed:0,dt:0)
        daylight += 0.001
        track.updateSun(p,time:daylight)
        dashboard.offRoad = false
        dashboard.wrongWay = false
        if dashboard.countdown <= 0 { dashboard.timing.elapsed += 2 }
    }
    func physicsWorld(_ world: SCNPhysicsWorld,didBegin contact: SCNPhysicsContact) {
        if contact.nodeA.name == "rail" || contact.nodeB.name == "rail" { railContact = true }
    }
    func renderer(_ renderer: SCNSceneRenderer,updateAtTime now: TimeInterval) {
        activeFrame = false
        mutex.lock()
        let held = keys, shouldReset = recovery, run = running
        if resetClock { previous = nil }
        resetClock = false
        recovery = false
        mutex.unlock()
        guard run && !dashboard.finished else { return }
        if let prior = previous, now <= prior { return }
        let elapsed = max(0,now-(previous ?? now))
        previous = now
        dashboard.budget.observe(elapsed)
        activeFrame = true
        step = Float(min(elapsed,0.05))
        daylight += Double(step)
        if shouldReset { recover() }
        var input = Controls()
        if dashboard.countdown > 0 {
            dashboard.countdown -= elapsed
            input.brake = 1
            if dashboard.countdown <= 0 { dashboard.timing.elapsed = -dashboard.countdown }
        } else {
            dashboard.timing.elapsed += elapsed
            let pad = GCController.controllers().first?.extendedGamepad
            let axis = pad?.leftThumbstick.xAxis.value ?? 0
            input.steer = held.contains(.left) ? 1 : (held.contains(.right) ? -1 : (abs(axis) > 0.09 ? -axis : 0))
            input.gas = held.contains(.gas) ? 1 : (pad?.rightTrigger.value ?? 0)
            input.brake = held.contains(.brake) ? 1 : (pad?.leftTrigger.value ?? 0)
            input.drift = held.contains(.drift) || (pad?.buttonA.isPressed ?? false)
            if input.brake > 0.1 { input.gas = 0 }
        }
        if !shouldReset {
            let i = dashboard.timing.previous
            let offset = simd_dot(car.rig.chassis.presentation.simdWorldPosition-track.path[i],track.sides[i])
            if car.guardRail(offset,side:track.sides[i],dt:step) { railContact = true }
        }
        car.rig.drive(input,dt:step,grass:dashboard.offRoad)
    }

    func renderer(_ renderer: SCNSceneRenderer,didSimulatePhysicsAtTime now: TimeInterval) {
        guard activeFrame else { return }
        activeFrame = false
        let presentation = car.rig.chassis.presentation
        let p = presentation.simdWorldPosition
        let f = presentation.simdOrientation.act(V(0,0,1))
        let count = track.count
        var nearest = Float.infinity, index = dashboard.timing.previous
        // Coast-to-coast recovery is explicit, so normal tracking only needs
        // nearby segments. Keep the previous index fixed throughout the scan.
        let start = index
        for delta in -15...15 {
            let i = (start+delta+count)%count
            let d = simd_distance_squared(p,track.path[i])
            if d < nearest { nearest = d; index = i }
        }
        guard nearest < 225 && presentation.simdWorldUp.y > 0.15 else { recover(); return }
        let offset = abs(simd_dot(p-track.path[index],track.sides[index]))
        dashboard.offRoad = offset > (dashboard.offRoad ? 5.85 : 6.1)
        dashboard.wrongWay = simd_dot(V(car.rig.body.velocity),track.tangent(index)) < -3
        if dashboard.countdown <= 0 {
            dashboard.finished = dashboard.timing.visit(index,count:count)
            dashboard.fraction = dashboard.finished ? 1 : track.distances[max(0,dashboard.timing.progress)]/track.length
        }
        car.afterPhysics(dt:step,grass:dashboard.offRoad,road:track.path[index],tangent:track.tangent(index),side:track.sides[index])
        chase.follow(track.camera,position:p,forward:f,speed:car.speed,dt:step)
        track.updateSun(p,time:daylight)
        if railContact && now-lastHit > 0.35 && car.speed > 2 {
            dashboard.impact = true
            lastHit = now
        }
        railContact = false
        if now-refresh >= 1.0/24 || dashboard.finished {
            refresh = now
            dashboard.speed = car.speed
            dashboard.gear = car.rig.dynamics.gear
            dashboard.rpm = car.rig.dynamics.rpm
            dashboard.slip = car.slide
            let value = dashboard
            dashboard.impact = false
            DispatchQueue.main.async { [weak self] in self?.onFrame?(value) }
        }
    }
}

final class Race: NSObject, ObservableObject {
    @Published var phase = Phase.menu
    @Published var reduced = ProcessInfo.processInfo.isLowPowerModeEnabled
    @Published var muted = false
    @Published var showFPS = UserDefaults.standard.bool(forKey:"ridge.fps") {
        didSet { UserDefaults.standard.set(showFPS,forKey:"ridge.fps") }
    }
    @Published var best = UserDefaults.standard.double(forKey:"ridge.best3")
    @Published private(set) var dash = Dashboard()
    @Published var selection = UserDefaults.standard.integer(forKey:"ridge.car")
    @Published var song = UserDefaults.standard.integer(forKey:"ridge.radio")
    private(set) var session: DriveSession?
    private let sound = RaceAudio()
    private let radio = Radio()
    private var active = true
    private var observer: NSObjectProtocol?
    var spec: CarSpec { CarSpec.garage[selection] }
    var songName: String { song < 0 ? "Radio off" : Radio.tracks[song].1 }

    #if targetEnvironment(simulator)
    private var automated = false
    #endif
    func attach() {
        active = true
        #if targetEnvironment(simulator)
        if CommandLine.arguments.contains("--drive-test") && !automated {
            automated = true
            DispatchQueue.main.asyncAfter(deadline:.now()+1) { [weak self] in
                self?.start()
                self?.session?.hold(.gas,true)
            }
        }
        #endif
        radio.onTrack = { [weak self] id in self?.song = id }
        configureAudio()
        for pad in GCController.controllers() { bind(pad) }
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName:.GCControllerDidConnect,object:nil,queue:.main) { [weak self] note in
                if let pad = note.object as? GCController { self?.bind(pad) }
            }
        }
    }
    private func bind(_ controller: GCController) {
        controller.extendedGamepad?.buttonMenu.pressedChangedHandler = { [weak self] _,_,pressed in
            guard pressed else { return }
            DispatchQueue.main.async {
                guard let self = self, self.active else { return }
                switch self.phase {
                case .paused: self.resume()
                case .racing,.countdown: self.pause()
                default: self.start()
                }
            }
        }
    }
    func detach() {
        if let observer = observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        activity(false)
    }
    func activity(_ live: Bool) {
        active = live
        if !live { pause() }
        configureAudio()
    }
    func nextSong() {
        song = song == Radio.tracks.count-1 ? -1 : song+1
        UserDefaults.standard.set(song,forKey:"ridge.radio")
        configureAudio()
    }
    func configureAudio() {
        radio.configure(song,enabled:!muted,active:active && phase != .paused)
        if !muted && active && (phase == .racing || phase == .countdown) { sound.start() }
        else { sound.stop() }
    }
    func showMenu() {
        session?.setRunning(false)
        session = nil
        phase = .menu
        configureAudio()
    }
    func start() {
        UserDefaults.standard.set(selection,forKey:"ridge.car")
        let next = DriveSession(track:TrackScene(),spec:spec,detailed:!reduced)
        next.onFrame = { [weak self,weak next] frame in
            guard let self = self,self.session === next,self.phase == .countdown || self.phase == .racing else { return }
            self.dash = frame
            #if targetEnvironment(simulator)
            if self.automated && frame.speed > 12 && frame.timing.progress > 2 {
                self.automated = false
                let url = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("drive-ok")
                try? "Driving at \(frame.speed) m/s, progress \(frame.timing.progress)".write(to:url,atomically:true,encoding:.utf8)
                self.session?.hold(.gas,false)
                self.session?.hold(.brake,true)
            }
            #endif
            self.sound.mix(frame.rpm,frame.slip,impact:frame.impact)
            if frame.finished {
                self.phase = .finished
                next?.setRunning(false)
                if self.best == 0 || frame.timing.total < self.best {
                    self.best = frame.timing.total
                    UserDefaults.standard.set(self.best,forKey:"ridge.best3")
                }
                self.configureAudio()
            } else if self.phase == .countdown && frame.countdown <= 0 { self.phase = .racing }
        }
        session = next
        dash = Dashboard()
        phase = .countdown
        configureAudio()
    }
    func pause() {
        guard phase == .racing || phase == .countdown else { return }
        session?.setRunning(false)
        phase = .paused
        configureAudio()
    }
    func resume() {
        session?.setRunning(true)
        phase = dash.countdown > 0 ? .countdown : .racing
        configureAudio()
    }
}
