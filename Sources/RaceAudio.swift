import AVFoundation

// Race audio, all synthesised at start-up (same model as web/js/audio.js).
// Each car has its own firing pattern. Exhaust pulses (damped pipe resonances
// plus a noise burst) are written into seamless loops at three reference rpms,
// on and off throttle. At runtime every loop is pitched by rpm/refRpm with a
// varispeed unit and the six layers are crossfaded with equal power.
struct EngineVoice {
    let fire: [Float], amp: [Float], pipe: Float, body: Float, grit: Float, whine: Float
    static func of(_ id: String) -> EngineVoice {
        switch id {
        case "strada": return EngineVoice(fire:(0..<6).map { Float($0)/6 },amp:[1,0.93,0.97,0.94,1,0.92],pipe:165,body:760,grit:0.4,whine:0.05)
        case "solara": return EngineVoice(fire:(0..<10).map { Float($0)/10+Float($0%2)*0.012 },amp:[1,0.86,0.95,0.83,1,0.88,0.94,0.85,0.97,0.84],pipe:205,body:980,grit:0.45,whine:0.08)
        case "vanta": return EngineVoice(fire:(0..<12).map { Float($0)/12 },amp:(0..<12).map { 0.9+0.1*cos(Float($0)) },pipe:240,body:1250,grit:0.35,whine:0.22)
        default: return EngineVoice(fire:[0,0.115,0.25,0.365,0.5,0.615,0.75,0.865],amp:[1,0.75,0.92,0.7,1,0.78,0.9,0.72],pipe:118,body:520,grit:0.55,whine:0)
        }
    }
}

final class RaceAudio {
    static let refs: [Float] = [1600,4200,7200]
    private let engine = AVAudioEngine()
    private let rate = 44100.0
    private lazy var format = AVAudioFormat(standardFormatWithSampleRate:rate,channels:1)!
    private struct Layer { let player: AVAudioPlayerNode; let pitch: AVAudioUnitVarispeed; let ref: Float; let on: Bool }
    private var layers = [Layer]()
    private var rival: Layer?
    private let squeal = AVAudioPlayerNode(), wind = AVAudioPlayerNode(), road = AVAudioPlayerNode()
    private let rain = AVAudioPlayerNode(), hiss = AVAudioPlayerNode(), whine = AVAudioPlayerNode()
    private let oneShot = AVAudioPlayerNode(), crack = AVAudioPlayerNode(), boom = AVAudioPlayerNode()
    private let whinePitch = AVAudioUnitVarispeed()
    private var buffers = [String: AVAudioPCMBuffer]()
    private var banks = [String: [AVAudioPCMBuffer]]()
    private var carId = ""
    private var voice = EngineVoice.of("velocita")
    private var load: Float = 0
    private var built = false

    private func buffer(_ seconds: Double,_ fill: (Int,Double) -> Float) -> AVAudioPCMBuffer {
        let n = AVAudioFrameCount(seconds*rate)
        let b = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:n)!
        b.frameLength = n
        let d = b.floatChannelData![0]
        for i in 0..<Int(n) { d[i] = fill(i,Double(i)/rate) }
        return b
    }

    // One seamless loop of exhaust pulses at a reference rpm.
    private func engineLoop(_ e: EngineVoice,rpm: Float,load: Bool) -> AVAudioPCMBuffer {
        let r = Float(rate)
        let cycle = 120/rpm
        let cycles = max(6,Int((0.9/cycle).rounded()))
        let n = Int((Float(cycles)*cycle*r).rounded())
        var d = [Float](repeating:0,count:n)
        let hi = rpm/7200
        let len = Int(r*0.035)
        let f1 = e.pipe*(0.92+0.15*hi), f2 = e.body*(0.9+0.3*hi), f3 = 2900+900*hi
        let t1 = 0.006+0.004*(1-hi), t2: Float = 0.0028, t3: Float = 0.0011
        let level: Float = load ? 1 : 0.42
        var seed: UInt32 = 12345
        func rnd() -> Float { seed = seed &* 1103515245 &+ 12345; return Float(seed & 0x7fffffff)/Float(0x7fffffff) }
        let variants: [[Float]] = (0..<4).map { _ -> [Float] in
            let ph = rnd()*6.28
            return (0..<len).map { i -> Float in
                let t = Float(i)/r
                var s = exp(-t/t1)*sin(6.283*f1*t+ph)
                s += (load ? 0.55 : 0.25)*exp(-t/t2)*sin(6.283*f2*t)
                s += (load ? e.grit : e.grit*0.4)*exp(-t/t3)*(rnd()*2-1)
                s += 0.18*exp(-t/t3)*sin(6.283*f3*t)
                return s
            }
        }
        for c in 0..<cycles {
            for (k,f) in e.fire.enumerated() {
                let start = Int(((Float(c)+f)*cycle*r+(rnd()-0.5)*0.0006*r).rounded())
                let a = e.amp[k]*level*(0.86+0.28*rnd())
                let p = variants[Int(rnd()*4)%4]
                for i in 0..<len { d[((start+i)%n+n)%n] += a*p[i] }
            }
        }
        let peak = d.map { abs($0) }.max() ?? 1
        let g = 1/max(peak,1e-6)
        let b = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(n))!
        b.frameLength = AVAudioFrameCount(n)
        let out = b.floatChannelData![0]
        for i in 0..<n { out[i] = tanh(d[i]*g*(load ? 1.6 : 1.1))*0.8 }
        return b
    }

    private func bank(_ id: String) -> [AVAudioPCMBuffer] {
        if let b = banks[id] { return b }
        let e = EngineVoice.of(id)
        let b = Self.refs.map { engineLoop(e,rpm:$0,load:true) }+Self.refs.map { engineLoop(e,rpm:$0,load:false) }
        banks[id] = b
        return b
    }

    private func build() {
        guard !built else { return }
        built = true
        var brown: Float = 0, low: Float = 0
        buffers["white"] = buffer(2) { _,_ in Float.random(in:-1...1) }
        buffers["brown"] = buffer(2) { _,_ in
            brown = (brown+0.02*Float.random(in:-1...1))/1.02
            return brown*3.5
        }
        // Tyre squeal: a narrow noisy band that wobbles in pitch.
        buffers["squeal"] = buffer(1) { _,t in
            let wob = 900+120*sin(2*Double.pi*3*t)
            return Float(0.5*sin(2*Double.pi*wob*t+3*sin(2*Double.pi*7*t)))+0.15*Float.random(in:-1...1)
        }
        buffers["whine"] = buffer(1) { _,t in Float(sin(2*Double.pi*1200*t)*0.6+sin(2*Double.pi*2400*t)*0.2) }
        buffers["impact"] = buffer(0.6) { _,t in
            low += 0.13*(Float.random(in:-1...1)-low)
            return Float(exp(-9*t))*(low*1.4+0.6*Float(sin(2*Double.pi*70*t)))
        }
        buffers["crackle"] = buffer(0.25) { i,t in
            let burst = (i/400)%3 == 0 ? Float(1) : 0.25
            return Float(exp(-10*t))*burst*Float.random(in:-1...1)
        }
        // Thunder: a sharp crack that rolls into a long low rumble.
        var rumble: Float = 0
        buffers["thunder"] = buffer(4.5) { _,t in
            rumble = rumble*0.995+0.005*Float.random(in:-1...1)
            let crack = Float(exp(-14*t))*Float.random(in:-1...1)*0.5
            let roll = Float(min(1,t*6)*exp(-0.7*t)*(0.75+0.25*sin(2*Double.pi*1.3*t)))
            return crack+roll*rumble*28
        }
        let mixer = engine.mainMixerNode
        for k in 0..<6 {
            let p = AVAudioPlayerNode(), v = AVAudioUnitVarispeed()
            engine.attach(p); engine.attach(v)
            engine.connect(p,to:v,format:format)
            engine.connect(v,to:mixer,format:format)
            layers.append(Layer(player:p,pitch:v,ref:Self.refs[k%3],on:k < 3))
        }
        let rp = AVAudioPlayerNode(), rv = AVAudioUnitVarispeed()
        engine.attach(rp); engine.attach(rv)
        engine.connect(rp,to:rv,format:format)
        engine.connect(rv,to:mixer,format:format)
        rival = Layer(player:rp,pitch:rv,ref:4200,on:true)
        engine.attach(whinePitch)
        for n in [squeal,wind,road,rain,hiss,whine,oneShot,crack,boom] { engine.attach(n) }
        engine.connect(whine,to:whinePitch,format:format)
        engine.connect(whinePitch,to:mixer,format:format)
        for n in [squeal,wind,road,rain,hiss,oneShot,crack,boom] { engine.connect(n,to:mixer,format:format) }
    }

    func start(_ id: String) {
        build()
        if id != carId {
            carId = id
            voice = EngineVoice.of(id)
            if engine.isRunning { stop() }
        }
        guard !engine.isRunning else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.ambient)
            try engine.start()
        } catch { print(error); return }
        let b = bank(id)
        for (k,l) in layers.enumerated() {
            l.player.volume = 0
            l.player.scheduleBuffer(b[k],at:nil,options:.loops)
            l.player.play()
        }
        if let r = rival {
            r.player.volume = 0
            r.player.scheduleBuffer(bank("velocita")[1],at:nil,options:.loops)
            r.player.play()
        }
        let loops: [(AVAudioPlayerNode,String)] = [(squeal,"squeal"),(wind,"white"),(road,"brown"),(rain,"white"),(hiss,"white"),(whine,"whine")]
        for (node,name) in loops {
            node.volume = 0
            node.scheduleBuffer(buffers[name]!,at:nil,options:.loops)
            node.play()
        }
    }

    func mix(_ a: AudioFrame) {
        guard engine.isRunning else { return }
        load += (a.gas-load)*0.35
        // Equal-power crossfade across the three reference rpms, on/off load.
        let rpm = max(700,a.rpm)
        let r = Self.refs
        let x = min(2,max(0,rpm < r[1] ? log(rpm/r[0])/log(r[1]/r[0]) : 1+log(rpm/r[1])/log(r[2]/r[1])))
        for l in layers {
            let idx = Float(Self.refs.firstIndex(of:l.ref)!)
            let w = max(0,1-abs(x-idx))
            let side = l.on ? load : 1-load
            l.player.volume = 0.42*sqrt(w)*sqrt(max(0,side))*(a.boost ? 1.15 : 1)
            l.pitch.rate = min(4,max(0.25,rpm/l.ref))
        }
        whinePitch.rate = min(4,max(0.25,0.4+rpm/5000))
        whine.volume = (voice.whine+(a.boost ? 0.1 : 0))*load*0.5
        squeal.volume = a.grass ? 0 : min(0.35,a.slide*0.4)*(1-0.6*a.wet)
        wind.volume = min(0.22,a.speed*a.speed/24000)
        road.volume = min(0.3,a.speed/180)*(a.grass ? 1.8 : 1)+a.scrape*0.25
        rain.volume = a.rain*0.24+a.wet*min(1,a.speed/40)*0.12
        hiss.volume = a.boost ? 0.12 : 0
        if let r = rival, let near = a.rivals.first {
            let level = max(0,1-near.distance/60)
            r.player.volume = 0.32*level*level
            r.player.pan = max(-1,min(1,near.pan))
            r.pitch.rate = min(4,max(0.25,near.rpm/4200))
        } else { rival?.player.volume = 0 }
        if a.impact > 1.5 {
            oneShot.volume = min(1,a.impact/12)
            oneShot.scheduleBuffer(buffers["impact"]!,at:nil,options:.interrupts)
            oneShot.play()
        }
        if a.crackle {
            crack.volume = 0.35
            crack.scheduleBuffer(buffers["crackle"]!,at:nil,options:.interrupts)
            crack.play()
        }
        if a.thunder > 0 {
            boom.volume = 0.8
            boom.scheduleBuffer(buffers["thunder"]!,at:nil,options:.interrupts)
            boom.play()
        }
    }

    func stop() {
        for l in layers { l.player.stop() }
        rival?.player.stop()
        for n in [squeal,wind,road,rain,hiss,whine,oneShot,crack,boom] { n.stop() }
        engine.stop()
    }
}

// The radio uses local stereo AAC files. No networking or audio decoding in
// the renderer callbacks. AVAudioPlayer handles the soundtrack independently.
final class Radio: NSObject, AVAudioPlayerDelegate {
    static let tracks = [("Overcrest","Overcrest"),("SaltLight","Salt Light"),("NightSector","Night Sector")]
    private var player: AVAudioPlayer?
    private(set) var index = 0
    private var enabled = true
    private var active = false
    var onTrack: ((Int)->Void)?
    func configure(_ id: Int,enabled: Bool,active: Bool) {
        self.enabled = enabled
        self.active = active
        if id != index { player?.stop(); player = nil; index = id }
        guard index >= 0, enabled, active else { player?.pause(); return }
        if player == nil, let url = Bundle.main.url(forResource:Self.tracks[index].0,withExtension:"m4a") {
            try? AVAudioSession.sharedInstance().setCategory(.ambient)
            player = try? AVAudioPlayer(contentsOf:url)
            player?.delegate = self
            player?.volume = 0.3
            player?.prepareToPlay()
        }
        if player?.isPlaying == false { player?.play() }
    }
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer,successfully flag: Bool) {
        guard player === self.player && active && enabled else { return }
        let next = (index+1)%Self.tracks.count
        configure(next,enabled:true,active:true)
        onTrack?(next)
    }
}
