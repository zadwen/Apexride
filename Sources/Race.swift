import SwiftUI
import SceneKit
import GameController
import simd

enum Phase { case menu, countdown, racing, paused, finished }
enum Key: Hashable { case left, right, gas, brake, drift, boost }

struct BoardRow: Hashable {
    let position: Int
    let name: String
    let gap: String
    let isPlayer: Bool
}

// Value snapshot handed from the render thread to SwiftUI (24 Hz).
struct Dashboard {
    var timing = Timing()
    var countdown: Float = RaceCore.countdownLength
    var fraction: Float = 0
    var wrongWay = false
    var offRoad = false
    var speed: Float = 0
    var gear = 1
    var rpm: Float = 0
    var finished = false
    var position = 1
    var field = 1
    var board = [BoardRow]()
    var tank: Float = 0.5
    var boosting = false
    var draft: Float = 0
    var driftPoints = 0
    var driftMult = 1
    var driftActive = false
    var driftTotal = 0
    var driftBest = 0
    var toast = ""
    var weather = "CLEAR"
    var results = [RaceResult]()
    var camera = CameraMode.chase
    var budget = RenderBudget()
}

// Per-frame audio parameters (also 24 Hz, on the main thread).
struct AudioFrame {
    var rpm: Float = 900, gas: Float = 0, speed: Float = 0, slide: Float = 0
    var grass = false, boost = false, wet: Float = 0, rain: Float = 0
    var impact: Float = 0, scrape: Float = 0, thunder = 0, crackle = false
    var rivals = [(distance: Float,pan: Float,rpm: Float)]()
}

struct RaceSettings {
    var race = true
    var assist = Assist.sport
    var weather = WeatherState.Mode.dynamic
}

// The renderer owns all live state. Only value snapshots cross to SwiftUI.
final class DriveSession: NSObject, SCNSceneRendererDelegate {
    let track: TrackScene
    let core: RaceCore
    let settings: RaceSettings
    private var views = [CarView]()
    private var plumes = [Plumes]()
    private let weatherView: WeatherView
    private var weather = WeatherState()
    private let mutex = NSLock()
    private var keys = Set<Key>()
    private var recovery = false, resetClock = true, running = true
    private var cameraMode = CameraMode.chase
    private var previous: TimeInterval?
    private var accumulator: Float = 0
    private var dashboard = Dashboard()
    private var chase = ChaseCamera()
    private var refresh = -1.0, daylight = 0.0
    private var thunder = 0
    private var popTimer: Float = 0
    private var lastGas: Float = 0
    private let quality: Float
    var onFrame: ((Dashboard,AudioFrame)->Void)?

    init(model: Track,line: RacingLine,spec: CarSpec,settings: RaceSettings,detailed: Bool) {
        let q: Float = detailed ? 1 : 0.55
        quality = q
        let scene = TrackScene(model:model,quality:q)
        track = scene
        self.settings = settings
        core = RaceCore(track:model,line:line,spec:spec,assist:settings.assist,race:settings.race)
        weatherView = WeatherView(scene)
        super.init()
        weather.reset(settings.weather)
        for e in core.cars {
            // Rivals use the simpler fallback wheels on Eco to save draw calls.
            let view = CarView(e.vehicle.spec,in:track.scene,detailed:detailed || e.isPlayer,shadows:detailed)
            views.append(view)
            plumes.append(Plumes(view,spec:e.vehicle.spec))
            view.apply(e.vehicle.pose(1))
        }
        dashboard.field = core.cars.count
        frameCamera(dt:0)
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
    func cycleCamera() {
        mutex.lock()
        cameraMode = CameraMode(rawValue:(cameraMode.rawValue+1)%CameraMode.allCases.count)!
        mutex.unlock()
    }

    private func readInput(_ held: Set<Key>) -> Controls {
        var input = Controls()
        let pad = GCController.controllers().first?.extendedGamepad
        let axis = pad?.leftThumbstick.xAxis.value ?? 0
        input.steer = held.contains(.left) ? 1 : (held.contains(.right) ? -1 : (abs(axis) > 0.09 ? -axis : 0))
        input.gas = held.contains(.gas) ? 1 : (pad?.rightTrigger.value ?? 0)
        input.brake = held.contains(.brake) ? 1 : (pad?.leftTrigger.value ?? 0)
        input.drift = held.contains(.drift) || (pad?.buttonA.isPressed ?? false)
        input.boost = held.contains(.boost) || (pad?.buttonB.isPressed ?? false) || (pad?.rightShoulder.isPressed ?? false)
        if input.brake > 0.1 && input.gas < 0.95 { input.gas = 0 }
        return input
    }

    func renderer(_ renderer: SCNSceneRenderer,updateAtTime now: TimeInterval) {
        mutex.lock()
        let held = keys, shouldReset = recovery, run = running, mode = cameraMode
        if resetClock { previous = nil }
        resetClock = false
        recovery = false
        mutex.unlock()
        guard run else { return }
        if let prior = previous, now <= prior { return }
        let elapsed = max(0,now-(previous ?? now))
        previous = now
        dashboard.budget.observe(elapsed)
        let dt = Float(min(elapsed,0.1))
        daylight += Double(dt)
        if shouldReset && core.going { core.recover(); chase.reset() }

        let input = readInput(held)
        thunder += weather.update(dt,live:true)
        let player = core.player.vehicle
        // Fixed 120 Hz physics with interpolated rendering.
        accumulator += dt
        var steps = 0
        while accumulator >= Vehicle.step && steps < 12 {
            core.step(input,wet:weather.wet,grip:weather.grip)
            accumulator -= Vehicle.step
            steps += 1
        }
        if steps == 12 { accumulator = 0 }
        let alpha = accumulator/Vehicle.step
        for (k,e) in core.cars.enumerated() {
            let v = e.vehicle
            views[k].apply(v.pose(alpha))
            views[k].setBrake(max(v.dyn.brake,v.dyn.drift))
            views[k].setLights(weather.dim)
            let boosting = v.dyn.boost > 0.5 && v.dyn.tank > 0 && v.dyn.gas > 0.2
            views[k].setFlames(boosting,pop:false)
            // Smoke in slides, dust off the grass, spray on a wet road.
            let slide = v.slide, sp = v.speed
            if v.grass && sp > 3 { plumes[k].emit(.dust,rate:30) }
            else if slide > 0.15 { plumes[k].emit(.smoke,rate:12+48*slide) }
            else if weather.wet > 0.3 && sp > 12 { plumes[k].emit(.spray,rate:weather.wet*min(1,sp/40)*36) }
            else { plumes[k].emit(.smoke,rate:0) }
        }
        // Lift-off pops on the player's car.
        if input.gas < 0.2 && lastGas > 0.8 && player.dyn.rpm > 5200 { popTimer = 0.25 }
        lastGas = input.gas
        popTimer = max(0,popTimer-dt)
        let pop = popTimer > 0 && Float.random(in:0...1) < 0.12
        if popTimer > 0 { views[core.cars.firstIndex { $0.isPlayer }!].setFlames(player.dyn.boost > 0.5,pop:pop) }

        frameCamera(dt:dt,mode:mode)
        let eye = track.camera.simdPosition
        weatherView.apply(weather,eye:eye,carVelocity:V(player.vx,0,player.vz),quality:quality)
        track.updateSun(V(player.x,player.y,player.z),time:daylight)

        if now-refresh >= 1.0/24 || core.done {
            refresh = now
            publish(input:input,pop:pop,mode:mode,eye:eye)
        }
    }

    private func frameCamera(dt: Float,mode: CameraMode = .chase) {
        let v = core.player.vehicle
        let boost: Float = v.dyn.boost > 0.5 && v.dyn.tank > 0 ? 1 : 0
        chase.follow(track.camera,pose:v.pose(accumulator/Vehicle.step),speed:v.speed,mode:mode,shake:core.shake,boost:boost,dt:dt)
    }

    private func publish(input: Controls,pop: Bool,mode: CameraMode,eye: V) {
        let v = core.player.vehicle
        var d = dashboard
        d.timing = core.player.timing
        d.countdown = core.countdown
        d.fraction = core.fraction
        d.wrongWay = core.wrongWay
        d.offRoad = core.offRoad
        d.speed = v.speed
        d.gear = v.dyn.gear
        d.rpm = v.dyn.rpm
        d.finished = core.finished
        d.tank = v.dyn.tank
        d.boosting = v.dyn.boost > 0.5 && v.dyn.tank > 0
        d.draft = v.draft
        d.driftPoints = core.drift.points
        d.driftMult = core.drift.mult
        d.driftActive = core.drift.active || core.drift.chain > 0
        d.driftTotal = core.drift.total
        d.driftBest = core.drift.best
        d.toast = core.toastTime > 0 ? core.toast : ""
        d.weather = weather.label
        d.camera = mode
        d.results = core.results
        if core.race {
            let order = core.standings()
            d.position = (order.firstIndex { $0.isPlayer } ?? 0)+1
            let leader = order[0]
            d.board = order.prefix(8).enumerated().map { (k: Int,e: Entrant) -> BoardRow in
                let gap: String
                if k == 0 { gap = "LAP \(min(RaceCore.laps,e.timing.lap))" }
                else if leader.finished && e.finished { gap = String(format:"+%.1f",e.time-leader.time) }
                else {
                    let behind = core.covered(leader)-core.covered(e)
                    gap = leader.finished ? "LAP \(min(RaceCore.laps,e.timing.lap))" : String(format:"+%.1f",behind/Double(max(12,leader.vehicle.speed)))
                }
                return BoardRow(position:k+1,name:e.name,gap:gap,isPlayer:e.isPlayer)
            }
        }
        dashboard = d
        var a = AudioFrame()
        a.rpm = v.dyn.rpm; a.gas = v.dyn.gas; a.speed = v.speed; a.slide = v.slide
        a.grass = v.grass; a.boost = d.boosting; a.wet = weather.wet; a.rain = weather.rain
        a.impact = core.impact; core.impact = 0
        a.scrape = v.scrape
        a.thunder = thunder; thunder = 0
        a.crackle = pop
        let yaw = track.camera.simdOrientation
        let right = yaw.act(V(1,0,0))
        let near = core.cars.filter { !$0.isPlayer }.map { e -> (distance: Float,pan: Float,rpm: Float) in
            let rel = V(e.vehicle.x,e.vehicle.y,e.vehicle.z)-eye
            let dist = simd_length(rel)
            return (distance:dist,pan:dist > 0.1 ? simd_dot(rel/dist,right) : 0,rpm:e.vehicle.dyn.rpm)
        }.sorted { $0.distance < $1.distance }
        a.rivals = Array(near.prefix(3))
        DispatchQueue.main.async { [weak self] in self?.onFrame?(d,a) }
    }
}

final class Race: NSObject, ObservableObject {
    @Published var phase = Phase.menu
    @Published var reduced = ProcessInfo.processInfo.isLowPowerModeEnabled
    @Published var muted = false
    @Published var showFPS = UserDefaults.standard.bool(forKey:"ridge.fps") {
        didSet { UserDefaults.standard.set(showFPS,forKey:"ridge.fps") }
    }
    @Published var best = UserDefaults.standard.double(forKey:"ridge2.best")
    @Published private(set) var dash = Dashboard()
    @Published var selection = UserDefaults.standard.integer(forKey:"ridge.car")
    @Published var song = UserDefaults.standard.integer(forKey:"ridge.radio")
    @Published var raceMode = (UserDefaults.standard.object(forKey:"ridge2.race") as? Bool ?? true) {
        didSet { UserDefaults.standard.set(raceMode,forKey:"ridge2.race") }
    }
    @Published var assist = (Assist.all.first(where:{ $0.id == UserDefaults.standard.string(forKey:"ridge2.assist") }) ?? .sport) {
        didSet { UserDefaults.standard.set(assist.id,forKey:"ridge2.assist") }
    }
    @Published var weather = (WeatherState.Mode(rawValue:UserDefaults.standard.string(forKey:"ridge2.weather") ?? "") ?? .dynamic) {
        didSet { UserDefaults.standard.set(weather.rawValue,forKey:"ridge2.weather") }
    }
    private(set) var session: DriveSession?
    private let sound = RaceAudio()
    private let radio = Radio()
    private var active = true
    private var observer: NSObjectProtocol?
    // The circuit and racing line are built once and shared by every session.
    private lazy var model = Track()
    private lazy var line = RacingLine(model)
    var spec: CarSpec { CarSpec.garage[min(selection,CarSpec.garage.count-1)] }
    var songName: String { song < 0 ? "Radio off" : Radio.tracks[song].1 }
    var trackLength: Int { Int(model.length) }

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
        controller.extendedGamepad?.buttonY.pressedChangedHandler = { [weak self] _,_,pressed in
            guard pressed else { return }
            DispatchQueue.main.async { self?.session?.cycleCamera() }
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
        if !muted && active && (phase == .racing || phase == .countdown) { sound.start(spec.id) }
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
        let settings = RaceSettings(race:raceMode,assist:assist,weather:weather)
        let next = DriveSession(model:model,line:line,spec:spec,settings:settings,detailed:!reduced)
        next.onFrame = { [weak self,weak next] frame,audio in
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
            self.sound.mix(audio)
            if !frame.results.isEmpty {
                self.phase = .finished
                next?.setRunning(false)
                if self.best == 0 || frame.timing.total < self.best {
                    self.best = frame.timing.total
                    UserDefaults.standard.set(self.best,forKey:"ridge2.best")
                }
                self.configureAudio()
            } else if self.phase == .countdown && frame.countdown <= 0 { self.phase = .racing }
        }
        session = next
        dash = Dashboard()
        dash.field = next.core.cars.count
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
