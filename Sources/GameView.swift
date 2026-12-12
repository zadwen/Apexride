import SwiftUI
import SceneKit

@main
struct ApexApp: App {
    var body: some Scene { WindowGroup { GameView() } }
}

struct World: UIViewRepresentable, Equatable {
    static func == (lhs: World,rhs: World) -> Bool {
        lhs.track === rhs.track && lhs.reduced == rhs.reduced && lhs.phase == rhs.phase
    }
    let track: TrackScene
    let reduced: Bool
    let phase: Phase
    var playing: Bool { phase == .countdown || phase == .racing }
    func makeUIView(context: Context) -> SCNView {
        let v = SCNView(frame: .zero,options: nil)
        v.scene = track.scene
        v.pointOfView = track.camera
        v.autoenablesDefaultLighting = false
        v.isUserInteractionEnabled = false
        return v
    }
    func updateUIView(_ v: SCNView,context: Context) {
        let scale = min(UIScreen.main.scale,reduced ? 1.25 : 2)
        if v.contentScaleFactor != scale { v.contentScaleFactor = scale }
        v.preferredFramesPerSecond = reduced ? 30 : 60
        v.antialiasingMode = reduced ? .none : .multisampling2X
        track.sun.light?.castsShadow = !reduced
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
            World(track: race.track,reduced: race.reduced,phase: race.phase)
                .equatable().ignoresSafeArea()
            switch race.phase {
            case .racing,.countdown: HUDView(race: race)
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
            if state != .active { race.pause() }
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
                    Text(race.phase == .menu ? "APEX" : (race.phase == .paused ? "PAUSED" : "FINISH"))
                        .font(.system(size: 52,weight: .black,design: .rounded)).italic()
                    if race.phase == .finished {
                        Text(clockText(race.timing.total)).font(.title.bold()).foregroundStyle(lime)
                        ForEach(race.timing.splits.indices,id: \.self) { i in
                            Text("LAP  0\(i+1)      " + clockText(race.timing.splits[i]))
                        }
                    } else {
                        Text("TIME TRIAL    /    3 LAPS    /    \(Int(race.track.length)) M")
                            .font(.caption.bold())
                    }
                    if race.best > 0 { Text("BEST    "+clockText(race.best)).font(.footnote) }
                    if race.phase != .finished {
                        HStack {
                            Button(race.reduced ? "ECO  30" : "HIGH  60") { race.reduced.toggle() }
                            Button(race.muted ? "SOUND OFF" : "SOUND ON") { race.muted.toggle() }
                        }.buttonStyle(.bordered).font(.caption.bold())
                    }
                    Button(action: { if race.phase == .paused { race.resume() } else { race.start() } }) {
                        HStack {
                            Text(race.phase == .paused ? "RESUME" : (race.phase == .menu ? "START TRIAL" : "RACE AGAIN"))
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
        .frame(width: 65,height: key == .gas ? 94 : 70)
        .foregroundStyle(down || key == .gas ? Color.black : Color.white)
        .background(down ? Color.white : (key == .gas ? lime : Color.black.opacity(0.65)),
                    in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.4)))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).updating($down) { _,state,_ in state = true })
        .onChange(of: down) { _,value in
            if value { race.keys.insert(key) } else { race.keys.remove(key) }
        }.onDisappear { race.keys.remove(key) }
    }
}
struct HUDView: View {
    @ObservedObject var race: Race
    var body: some View {
        ZStack {
            VStack {
                HStack(spacing: 13) {
                    Text("LAP \(race.timing.lap)/3").foregroundStyle(lime)
                    Text(clockText(race.timing.elapsed))
                    Spacer()
                    Text("P1/1   •   \(Int(race.fraction*100))%").font(.caption.bold())
                    Button { race.recover() } label: {
                        Image(systemName: "arrow.counterclockwise").frame(width: 44,height: 44)
                    }.disabled(race.phase == .countdown).accessibilityLabel("Recover, two second penalty")
                    Button { race.pause() } label: {
                        Image(systemName: "pause.fill").frame(width: 44,height: 44)
                    }
                }.padding(.horizontal,12).background(.black.opacity(0.68),in: Capsule())
                ProgressView(value: Double(race.fraction)).tint(lime)
                if race.wrongWay || race.offRoad {
                    Text(race.wrongWay ? "WRONG WAY" : "LOW GRIP").padding(6).background(.black.opacity(0.75))
                }
                Spacer()
                HStack(alignment: .bottom,spacing: 9) {
                    Hold(race: race,key: .left,symbol: "chevron.left",label: "LEFT")
                    Hold(race: race,key: .right,symbol: "chevron.right",label: "RIGHT")
                    Spacer()
                    VStack(spacing: 0) {
                        Text("\(Int(race.car.speed*3.6))").font(.system(size: 38,weight: .black)).italic()
                        Text("KM/H   G\(race.car.gear)").font(.caption.bold()).foregroundStyle(lime)
                    }.shadow(radius: 3).padding(8).background(.black.opacity(0.58),in: RoundedRectangle(cornerRadius: 14))
                    Spacer()
                    Hold(race: race,key: .drift,symbol: "parkingsign.circle",label: "DRIFT")
                    Hold(race: race,key: .brake,symbol: "minus",label: "BRAKE")
                    Hold(race: race,key: .gas,symbol: "chevron.up",label: "GAS")
                }
            }.padding(10)
            if race.phase == .countdown || (race.timing.lap == 1 && race.timing.elapsed < 0.8) {
                Text(race.phase == .countdown ? String(max(1,Int(ceil(race.countdown)))) : "GO")
                    .font(.system(size: 88,weight: .black)).italic().foregroundStyle(lime).shadow(radius: 8)
                    .allowsHitTesting(false)
            }
        }.font(.headline).monospacedDigit()
    }
}
