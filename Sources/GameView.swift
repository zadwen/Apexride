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
        // Built-in SceneKit post-processing uses the same render pass graph.
        let lens = track.camera.camera
        lens?.wantsHDR = !reduced
        lens?.wantsExposureAdaptation = false
        lens?.bloomIntensity = reduced ? 0 : 0.26
        lens?.bloomThreshold = 1.25
        lens?.motionBlurIntensity = reduced ? 0 : 0.12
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
            LinearGradient(colors: [.black.opacity(0.97),.black.opacity(0.73),.clear],startPoint: .leading,endPoint: .trailing)
                .ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading,spacing: 11) {
                    Text("01   /   RIDGE CIRCUIT").tracking(3).font(.caption.bold()).foregroundStyle(lime)
                    Text(race.phase == .paused ? "PAUSED" : "FINISH")
                        .font(.system(size: 52,weight: .black,design: .rounded)).italic()
                    if race.phase == .finished {
                        Text(clockText(race.dash.timing.total)).font(.title.bold()).foregroundStyle(lime)
                        ForEach(race.dash.timing.splits.indices,id: \.self) { i in
                            Text("LAP  0\(i+1)      " + clockText(race.dash.timing.splits[i]))
                        }
                    } else {
                        Text("TIME TRIAL    /    3 LAPS    /    \(Int(race.session?.track.length ?? 1007)) M")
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
                            Text(race.phase == .paused ? "RESUME" : ("RACE AGAIN"))
                            Spacer()
                            Image(systemName: "arrow.right")
                        }
                        .padding(.horizontal,18).frame(width: 240,height: 48)
                        .background(lime,in: RoundedRectangle(cornerRadius: 9))
                        .foregroundStyle(.black).font(.headline.bold())
                    }
                    if race.phase != .menu {
                        HStack(spacing: 24) {
                            Button("MAIN MENU") { race.showMenu() }
                            if race.phase == .paused { Button("RESTART") { race.start() } }
                        }.font(.caption.bold()).padding(.vertical,6)
                    }
                }.padding(.vertical,16).padding(.leading,24)
            }.frame(width: 310)
        }.monospacedDigit()
    }
}

struct Hold: View {
    let race: Race
    let key: Key
    let symbol: String
    let label: String
    @GestureState private var down = false
    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: symbol).font(.title2.bold())
            Text(label).font(.system(size: 10,weight: .heavy))
        }
        .frame(width: UIScreen.main.bounds.width < 725 ? 52 : 65,height: key == .gas ? 94 : 70)
        .foregroundStyle(down || key == .gas ? Color.black : Color.white)
        .background(down ? Color.white : (key == .gas ? lime : Color.black.opacity(0.65)),
                    in: RoundedRectangle(cornerRadius: 18))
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
    var body: some View {
        ZStack {
            VStack {
                HStack(spacing: 13) {
                    Text("LAP \(race.dash.timing.lap)/3").foregroundStyle(lime)
                    Text(clockText(race.dash.timing.elapsed))
                    Spacer()
                    Text("P1/1   •   \(Int(race.dash.fraction*100))%").font(.caption.bold())
                    Button { race.session?.requestRecovery() } label: {
                        Image(systemName: "arrow.counterclockwise").frame(width: 44,height: 44)
                    }.disabled(race.phase == .countdown).accessibilityLabel("Recover, two second penalty")
                    Button { race.pause() } label: {
                        Image(systemName: "pause.fill").frame(width: 44,height: 44)
                    }
                }.padding(.horizontal,12).background(.black.opacity(0.68),in: Capsule())
                ProgressView(value: Double(race.dash.fraction)).tint(lime)
                HStack {
                    Button { race.nextSong() } label: {
                        Label(race.songName,systemImage:"waveform").font(.caption.bold()).padding(8)
                            .background(.black.opacity(0.62),in:Capsule())
                    }.disabled(race.muted)
                    if race.showFPS {
                        Text("\(race.dash.budget.fps) FPS")
                            .font(.caption.bold()).monospacedDigit().padding(7)
                            .background(.black.opacity(0.62),in:Capsule())
                    }
                    Spacer()
                    HStack(spacing:7) {
                        Text("\(Int(race.dash.speed*3.6))")
                            .font(.system(size:31,weight:.black)).italic().frame(minWidth:59,alignment:.trailing)
                        VStack(spacing:2) {
                            Text("KM/H   G\(race.dash.gear)").font(.caption.bold()).foregroundStyle(lime)
                            ProgressView(value:min(1,Double(race.dash.rpm)/7900))
                                .tint(race.dash.rpm>6900 ? .red : lime).frame(width:65)
                        }
                    }.padding(.horizontal,13).padding(.vertical,4).background(.black.opacity(0.72),in:Capsule())
                }
                if race.dash.wrongWay || race.dash.offRoad {
                    Text(race.dash.wrongWay ? "WRONG WAY" : "LOW GRIP").padding(6).background(.black.opacity(0.75))
                }
                Spacer()
                HStack(alignment: .bottom,spacing: 9) {
                    Hold(race: race,key: .left,symbol: "chevron.left",label: "LEFT")
                    Hold(race: race,key: .right,symbol: "chevron.right",label: "RIGHT")
                    Spacer()
                    Hold(race: race,key: .drift,symbol: "parkingsign.circle",label: "DRIFT")
                    Hold(race: race,key: .brake,symbol: "minus",label: "BRAKE")
                    Hold(race: race,key: .gas,symbol: "chevron.up",label: "GAS")
                }
            }.padding(10)
            if race.phase == .countdown || (race.dash.timing.lap == 1 && race.dash.timing.elapsed < 0.8) {
                Text(race.phase == .countdown ? String(max(1,Int(ceil(race.dash.countdown)))) : "GO")
                    .font(.system(size: 88,weight: .black)).italic().foregroundStyle(lime).shadow(radius: 8)
                    .allowsHitTesting(false)
            }
        }.font(.headline).monospacedDigit()
    }
}
