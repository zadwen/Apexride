import AVFoundation

final class RaceAudio {
    private let engine = AVAudioEngine()
    private let motor = AVAudioPlayerNode(), tires = AVAudioPlayerNode(), hit = AVAudioPlayerNode()
    private let pitch = AVAudioUnitVarispeed()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44100,channels: 1)!
    private var samples = [AVAudioPCMBuffer]()
    init() {
        for node in [motor,tires,hit] { engine.attach(node) }
        engine.attach(pitch)
        engine.connect(motor,to: pitch,format: format)
        for source: AVAudioNode in [pitch,tires,hit] {
            engine.connect(source,to: engine.mainMixerNode,format: format)
        }
        // Integer-frequency harmonics loop cleanly over one second.
        for kind in 0...2 {
            let b = AVAudioPCMBuffer(pcmFormat: format,frameCapacity: 44100)!
            b.frameLength = 44100
            let data = b.floatChannelData![0]
            var low: Float = 0
            for i in 0..<44100 {
                let t = Float(i)/44100
                let a = 2*Float.pi*t
                let noise = Float.random(in: -1...1)
                low += 0.13*(noise-low)
                switch kind {
                case 0:
                    let pulse = sin(54*a)+0.45*sin(108*a)+0.29*sin(162*a)
                    data[i] = 0.42*pulse+0.08*sin(270*a+sin(27*a))
                case 1: data[i] = 0.38*noise+0.28*sin(1120*a+13*sin(8*a))
                default: data[i] = exp(-15*t)*(low+0.6*sin(81*a))
                }
            }
            samples.append(b)
        }
    }
    func start() {
        guard !engine.isRunning else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.ambient)
            try engine.start()
            motor.volume = 0.22
            tires.volume = 0
            motor.scheduleBuffer(samples[0],at: nil,options: .loops)
            tires.scheduleBuffer(samples[1],at: nil,options: .loops)
            motor.play()
            tires.play()
        } catch { print(error) }
    }
    func mix(_ rpm: Float,_ slip: Float,impact: Bool) {
        guard engine.isRunning else { return }
        pitch.rate = 0.78+rpm*2.7
        tires.volume = slip*0.28
        if impact {
            hit.scheduleBuffer(samples[2],at: nil,options: .interrupts)
            hit.play()
        }
    }
    func stop() {
        for node in [motor,tires,hit] { node.stop() }
        engine.stop()
    }
}
