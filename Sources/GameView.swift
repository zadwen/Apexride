import SwiftUI
import SceneKit

@main
struct ApexApp: App {
    var body: some Scene { WindowGroup { GameView() } }
}

struct World: UIViewRepresentable, Equatable {
    static func == (lhs: World,rhs: World) -> Bool {
        lhs.session === rhs.session && lhs.reduced == rhs.reduced && lhs.phase == rhs.phase && lhs.tier == rhs.tier
    }
    let session: DriveSession
    var track: TrackScene { session.track }
    let reduced: Bool
    let tier: Int
    let phase: Phase
    var playing: Bool { phase == .countdown || phase == .racing }
    func makeUIView(context: Context) -> SCNView {
        let v = SCNView(frame: .zero,options: nil)
        v.scene = track.scene
        v.delegate = session
        v.isJitteringEnabled = false
        v.pointOfView = track.camera
        v.autoenablesDefaultLighting = false
        v.isUserInteractionEnabled = false
        return v
    }
    func updateUIView(_ v: SCNView,context: Context) {
        let highScale: [CGFloat] = [1.75,1.48,1.25]
        let scale = min(UIScreen.main.scale,reduced ? 1.15 : highScale[tier])
        if v.contentScaleFactor != scale { v.contentScaleFactor = scale }
        v.preferredFramesPerSecond = reduced ? 30 : 60
        v.antialiasingMode = reduced ? .none : .multisampling4X
        track.sun.light?.castsShadow = !reduced
        // HDR, ACES-like filmic response via SceneKit's tone curve, bloom on
        // emissive lamps and nitrous flames, a little motion blur at speed.
        let lens = track.camera.camera
        lens?.wantsHDR = !reduced
        lens?.wantsExposureAdaptation = false
        lens?.exposureOffset = 0
        lens?.bloomIntensity = reduced ? 0 : 0.3
        lens?.bloomThreshold = 1.2
        lens?.bloomBlurRadius = 9
        lens?.motionBlurIntensity = reduced ? 0 : 0.1
        lens?.vignettingIntensity = reduced ? 0 : 0.35
        lens?.vignettingPower = 0.6
        lens?.saturation = 1.05
        lens?.contrast = 0.06
        track.scene.isPaused = !playing
        v.isPlaying = playing
        if !playing { v.setNeedsDisplay() }
    }
}
let lime = Color(red: 0.79,green: 1,blue: 0.21)
struct GameView: View {
    @StateObject private var race = Race()
    @Environment(\.scenePhase) var activity
    var body: some View {
        ZStack {
            if let session = race.session {
                World(session:session,reduced:race.reduced,tier:race.reduced ? 0 : race.dash.budget.tier,phase:race.phase)
                    .equatable().id(ObjectIdentifier(session)).ignoresSafeArea()
            }
            switch race.phase {
            case .menu: CarSelectionView(race:race)
            case .racing,.countdown: HUDView(race:race)
            default: panel
            }
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear { race.attach(); UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { race.detach(); UIApplication.shared.isIdleTimerDisabled = false }
        .onChange(of: activity) { _, state in
            race.activity(state == .active)
            UIApplication.shared.isIdleTimerDisabled = state == .active
        }
    }
    private var panel: some View {
        ZStack(alignment: .leading) {
            LinearGradient(colors: [.black.opacity(0.97),.black.opacity(0.78),.clear],startPoint: .leading,endPoint: .trailing)
                .ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading,spacing: 10) {
                    Text("01   /   RIDGE CIRCUIT").tracking(3).font(.caption.bold()).foregroundStyle(lime)
                    Text(race.phase == .paused ? "PAUSED" : (race.dash.results.isEmpty || race.session?.core.race == false ? "FINISH" : ordinal(race.dash.position)))
                        .font(.system(size: 52,weight: .black,design: .rounded)).italic()
                    if race.phase == .finished {
                        Text(clockText(race.dash.timing.total)).font(.title.bold()).foregroundStyle(lime)
                        HStack(spacing: 14) {
                            ForEach(race.dash.timing.splits.indices,id: \.self) { i in
                                Text("L\(i+1)  " + clockText(race.dash.timing.splits[i])).font(.caption.bold())
                            }
                        }
                        if race.session?.core.race == true {
                            VStack(alignment: .leading,spacing: 3) {
                                ForEach(Array(race.dash.results.enumerated()),id: \.offset) { k,r in
                                    HStack {
                                        Text("\(k+1)").frame(width: 20,alignment: .leading)
                                        Text(r.name).frame(width: 96,alignment: .leading)
                                        Text(r.car).foregroundStyle(.secondary).frame(width: 84,alignment: .leading)
                                        Text((r.projected ? "~" : "")+clockText(r.time))
                                    }
                                    .font(.caption.bold())
                                    .foregroundStyle(r.isPlayer ? lime : .white)
                                }
                            }.padding(8).background(.white.opacity(0.06),in: RoundedRectangle(cornerRadius: 8))
                        }
                        if race.dash.driftTotal > 0 {
                            Text("DRIFT SCORE  \(race.dash.driftTotal)    BEST CHAIN  \(race.dash.driftBest)").font(.caption.bold()).foregroundStyle(.orange)
                        }
                    } else {
                        Text("\(race.session?.core.race == true ? "RACE" : "TIME TRIAL")    /    3 LAPS    /    \(race.trackLength) M")
                            .font(.caption.bold())
                    }
                    if race.best > 0 { Text("BEST    "+clockText(race.best)).font(.footnote) }
                    if race.phase != .finished {
                        HStack {
                            Button(race.reduced ? "ECO  30" : "HIGH  60") { race.reduced.toggle() }
                            Button(race.muted ? "SOUND OFF" : "SOUND ON") { race.muted.toggle(); race.configureAudio() }
                        }.buttonStyle(.bordered).font(.caption.bold())
                    }
                    if race.phase == .paused {
                        Button(race.showFPS ? "HIDE FPS" : "SHOW FPS") { race.showFPS.toggle() }
                            .font(.caption.bold()).foregroundStyle(lime)
                    }
                    Button(action: { if race.phase == .paused { race.resume() } else { race.start() } }) {
                        HStack {
                            Text(race.phase == .paused ? "RESUME" : "RACE AGAIN")
                            Spacer()
                            Image(systemName: "arrow.right")
                        }
                        .padding(.horizontal,18).frame(width: 240,height: 48)
                        .background(lime,in: RoundedRectangle(cornerRadius: 9))
                        .foregroundStyle(.black).font(.headline.bold())
                    }
                    HStack(spacing: 24) {
                        Button("MAIN MENU") { race.showMenu() }
                        if race.phase == .paused { Button("RESTART") { race.start() } }
                    }.font(.caption.bold()).padding(.vertical,6)
                }.padding(.vertical,16).padding(.leading,24)
            }.frame(width: 380)
        }.monospacedDigit()
    }
}

func ordinal(_ n: Int) -> String {
    let suffix = (11...13).contains(n%100) ? "TH" : (n%10 == 1 ? "ST" : (n%10 == 2 ? "ND" : (n%10 == 3 ? "RD" : "TH")))
    return "\(n)\(suffix)"
}

struct Hold: View {
    let race: Race
    let key: Key
    let symbol: String
    let label: String
    var tint: Color = .black.opacity(0.65)
    @GestureState private var down = false
    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: symbol).font(.title2.bold())
            Text(label).font(.system(size: 10,weight: .heavy))
        }
        .frame(width: UIScreen.main.bounds.width < 725 ? 52 : 65,height: key == .gas ? 94 : 70)
        .foregroundStyle(down || key == .gas ? Color.black : Color.white)
        .background(down ? Color.white : (key == .gas ? lime : tint),in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.4)))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).updating($down) { _,state,_ in state = true })
        .onChange(of: down) { _,value in
            race.session?.hold(key,value)
        }.onDisappear { race.session?.hold(key,false) }
    }
}

struct HUDView: View {
    @ObservedObject var race: Race
    private var d: Dashboard { race.dash }
    var body: some View {
        ZStack {
            VStack(spacing: 6) {
                HStack(spacing: 13) {
                    if race.session?.core.race == true {
                        Text("P\(d.position)/\(d.field)").font(.title3.weight(.black)).italic().foregroundStyle(lime)
                    }
                    Text("LAP \(min(RaceCore.laps,d.timing.lap))/\(RaceCore.laps)").foregroundStyle(lime)
                    Text(clockText(max(0,d.timing.elapsed)))
                    Spacer()
                    Text(d.weather).font(.caption2.bold()).foregroundStyle(.secondary)
                    Button { race.session?.cycleCamera() } label: {
                        Image(systemName: "video.fill").frame(width: 40,height: 40)
                    }.accessibilityLabel("Change camera")
                    Button { race.session?.requestRecovery() } label: {
                        Image(systemName: "arrow.counterclockwise").frame(width: 40,height: 40)
                    }.disabled(race.phase == .countdown).accessibilityLabel("Recover, two second penalty")
                    Button { race.pause() } label: {
                        Image(systemName: "pause.fill").frame(width: 40,height: 40)
                    }
                }.padding(.horizontal,12).background(.black.opacity(0.68),in: Capsule())
                ProgressView(value: Double(d.fraction)).tint(lime)
                HStack(alignment: .top) {
                    if !d.board.isEmpty {
                        VStack(alignment: .leading,spacing: 1) {
                            ForEach(d.board,id: \.self) { row in
                                HStack(spacing: 6) {
                                    Text("\(row.position)").frame(width: 12,alignment: .trailing)
                                    Text(row.name).frame(width: 78,alignment: .leading).lineLimit(1)
                                    Text(row.gap).foregroundStyle(.secondary)
                                }
                                .font(.system(size: 10,weight: .bold)).monospacedDigit()
                                .foregroundStyle(row.isPlayer ? lime : .white)
                            }
                        }.padding(6).background(.black.opacity(0.55),in: RoundedRectangle(cornerRadius: 8))
                    }
                    Spacer()
                    VStack(alignment: .trailing,spacing: 4) {
                        if d.driftActive && d.driftPoints > 0 {
                            Text("DRIFT  \(d.driftPoints)  x\(d.driftMult)")
                                .font(.headline.weight(.black)).italic().foregroundStyle(.orange)
                                .padding(.horizontal,10).padding(.vertical,3).background(.black.opacity(0.6),in: Capsule())
                        }
                        if d.draft > 0.2 {
                            Text("SLIPSTREAM").font(.caption2.weight(.black)).foregroundStyle(.cyan)
                        }
                        if race.showFPS {
                            Text("\(d.budget.fps) FPS").font(.caption.bold()).padding(5).background(.black.opacity(0.62),in: Capsule())
                        }
                    }
                }
                if d.wrongWay || d.offRoad {
                    Text(d.wrongWay ? "WRONG WAY" : "LOW GRIP").font(.caption.bold()).padding(6).background(.black.opacity(0.75))
                }
                Spacer()
                HStack(alignment: .bottom) {
                    Button { race.nextSong() } label: {
                        Label(race.songName,systemImage: "waveform").font(.caption.bold()).padding(8)
                            .background(.black.opacity(0.62),in: Capsule())
                    }.disabled(race.muted)
                    Spacer()
                    HStack(spacing: 7) {
                        VStack(spacing: 2) {
                            Text("NOS").font(.system(size: 9,weight: .heavy)).foregroundStyle(d.boosting ? .cyan : .secondary)
                            ProgressView(value: Double(d.tank)).tint(.cyan).frame(width: 50)
                        }
                        Text("\(Int(d.speed*3.6))")
                            .font(.system(size: 31,weight: .black)).italic().frame(minWidth: 59,alignment: .trailing)
                        VStack(spacing: 2) {
                            Text("KM/H   G\(d.gear)").font(.caption.bold()).foregroundStyle(lime)
                            ProgressView(value: min(1,Double(d.rpm)/7900))
                                .tint(d.rpm > 6900 ? .red : lime).frame(width: 65)
                        }
                    }.padding(.horizontal,13).padding(.vertical,4).background(.black.opacity(0.72),in: Capsule())
                }
                HStack(alignment: .bottom,spacing: 9) {
                    Hold(race: race,key: .left,symbol: "chevron.left",label: "LEFT")
                    Hold(race: race,key: .right,symbol: "chevron.right",label: "RIGHT")
                    Spacer()
                    Hold(race: race,key: .boost,symbol: "flame.fill",label: "NOS",tint: Color.cyan.opacity(0.35))
                    Hold(race: race,key: .drift,symbol: "parkingsign.circle",label: "DRIFT")
                    Hold(race: race,key: .brake,symbol: "minus",label: "BRAKE")
                    Hold(race: race,key: .gas,symbol: "chevron.up",label: "GAS")
                }
            }.padding(10)
            if !d.toast.isEmpty {
                Text(d.toast).font(.title3.weight(.black)).italic().foregroundStyle(.white)
                    .padding(.horizontal,16).padding(.vertical,6).background(.black.opacity(0.6),in: Capsule())
                    .offset(y: -70).allowsHitTesting(false)
            }
            if race.phase == .countdown || (d.timing.lap == 1 && d.timing.elapsed < 0.8 && d.timing.splits.isEmpty) {
                StartLights(countdown: d.countdown).allowsHitTesting(false)
            }
        }.font(.headline).monospacedDigit()
    }
}

// Five red lights come on one by one, then all go out for GO.
struct StartLights: View {
    let countdown: Float
    var body: some View {
        let lit = countdown > 0 ? min(5,Int((RaceCore.countdownLength-countdown)/0.6)+1) : 0
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                ForEach(0..<5,id: \.self) { k in
                    Circle().fill(k < lit ? Color.red : Color.white.opacity(0.12))
                        .frame(width: 28,height: 28)
                        .shadow(color: k < lit ? .red : .clear,radius: 8)
                }
            }.padding(10).background(.black.opacity(0.75),in: RoundedRectangle(cornerRadius: 12))
            if countdown <= 0 {
                Text("GO").font(.system(size: 70,weight: .black)).italic().foregroundStyle(lime).shadow(radius: 8)
            }
        }.offset(y: -40)
    }
}
