import SwiftUI
import SceneKit

@MainActor
private enum GaragePhotos {
    static let cache = NSCache<NSString, UIImage>()
    static func photo(_ spec: CarSpec) -> UIImage {
        if let cached = cache.object(forKey:spec.id as NSString) { return cached }
        // A single off-screen render per selection keeps the menu idle thereafter.
        let view = SCNView(frame:CGRect(x:0,y:0,width:760,height:408),options:nil)
        view.contentScaleFactor = 1
        view.backgroundColor = .clear
        view.isOpaque = false
        view.autoenablesDefaultLighting = false
        view.antialiasingMode = .multisampling4X
        let scene = SCNScene()
        scene.background.contents = UIColor.clear
        scene.lightingEnvironment.contents = Bundle.main.url(forResource:"Ridge",withExtension:"hdr")
        scene.lightingEnvironment.intensity = 0.9
        let root = scene.rootNode
        root.addChildNode(CarLoader.displayModel(spec))
        for position in [V(2,5,4),V(-4,2,-3)] {
            let lamp = SCNNode()
            lamp.light = SCNLight()
            lamp.light?.type = .directional
            lamp.light?.intensity = position.x > 0 ? 1400 : 850
            lamp.simdPosition = position
            lamp.look(at:SCNVector3Zero)
            root.addChildNode(lamp)
        }
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 26
        camera.simdPosition = V(-5.1,1.41,4.72)
        camera.look(at:SCNVector3(0,-0.04,0.3))
        root.addChildNode(camera)
        view.scene = scene
        view.pointOfView = camera
        SCNTransaction.flush()
        let image = view.snapshot()
        #if targetEnvironment(simulator)
        if CommandLine.arguments.contains("--check-garage") {
            let documents = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]
            if let body = root.childNode(withName:"Body_"+spec.id,recursively:true),
               root.childNode(withName:"Wheel",recursively:true) != nil {
                let ext = body.boundingBox
                let span = V(ext.max)-V(ext.min)
                if abs(span.z-spec.length)<0.28 && abs(span.x-spec.width)<0.33 {
                    try? image.pngData()?.write(to:documents.appendingPathComponent(spec.id+".png"))
                }
            }
        }
        #endif
        cache.countLimit = 4
        cache.setObject(image,forKey:spec.id as NSString)
        return image
    }
}

struct CarSelectionView: View {
    @ObservedObject var race: Race
    @State private var photo: UIImage?
    var body: some View {
        GeometryReader { frame in
            let compact = frame.size.height < 365
            let car = race.spec
            let accent = Color(uiColor:color(car.paint))
            ZStack {
                LinearGradient(colors:[Color(red:0.032,green:0.055,blue:0.117),Color(red:0.074,green:0.125,blue:0.21),.black],startPoint:.topLeading,endPoint:.bottomTrailing).ignoresSafeArea()
                RadialGradient(colors:[accent.opacity(0.39),.clear],center:UnitPoint(x:0.69,y:0.52),startRadius:1,endRadius:frame.size.width*0.44).ignoresSafeArea()
                VStack(spacing:compact ? 5 : 12) {
                    HStack(spacing:9) {
                        Image(systemName:"flag.checkered.2.crossed").foregroundStyle(lime)
                        Text("APEX RIDGE").font(.system(size:compact ? 19 : 24,weight:.black)).italic()
                        Spacer()
                        Button { race.nextSong() } label: {
                            Label(race.songName,systemImage:"waveform").lineLimit(1)
                        }.disabled(race.muted)
                        Button { race.muted.toggle(); race.configureAudio() } label: {
                            Image(systemName:race.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        }.accessibilityLabel("Toggle sound")
                        Button(race.reduced ? "ECO 30" : "HIGH 60") { race.reduced.toggle() }
                    }.font(.caption.bold()).buttonStyle(.bordered)
                    HStack(spacing:12) {
                        VStack(alignment:.leading,spacing:compact ? 7 : 13) {
                            HStack {
                                tab("GT",false)
                                tab("FANCY",true)
                            }
                            Text(car.name).font(.system(size:compact ? 27 : 35,weight:.black,design:.rounded)).italic().lineLimit(1).minimumScaleFactor(0.65)
                            Text("\(car.kind.uppercased())   /   \(Int(car.kg)) KG   /   \(Int(car.torque)) NM")
                                .font(.caption2.bold()).foregroundStyle(accent)
                            metric("SPEED",car.limit/90)
                            metric("ACCELERATION",car.torque/car.kg*2)
                            metric("HANDLING",car.grip*car.lock/0.81)
                        }.frame(width:frame.size.width*0.32,alignment:.leading)
                        ZStack {
                            Text("0\(race.selection+1)").font(.system(size:min(280,frame.size.height*0.6),weight:.black)).italic().foregroundStyle(.white.opacity(0.07))
                            Ellipse().fill(.black.opacity(0.73)).frame(width:frame.size.width*0.41,height:frame.size.height*0.094).blur(radius:10).offset(y:frame.size.height*0.135)
                            if let photo = photo { Image(uiImage:photo).resizable().scaledToFit() }
                            HStack {
                                arrow(-1)
                                Spacer()
                                arrow(1)
                            }
                        }.frame(maxWidth:.infinity,maxHeight:.infinity)
                    }
                    HStack(spacing:6) {
                        chip("RACE",race.raceMode) { race.raceMode = true }
                        chip("TRIAL",!race.raceMode) { race.raceMode = false }
                        Divider().frame(height:18)
                        ForEach(Assist.all,id:\.id) { a in chip(a.label,race.assist == a) { race.assist = a } }
                        Divider().frame(height:18)
                        ForEach(WeatherState.Mode.allCases,id:\.self) { w in chip(w.label,race.weather == w) { race.weather = w } }
                        Spacer()
                    }
                    HStack(spacing:10) {
                        VStack(alignment:.leading,spacing:3) {
                            Text("RIDGE CIRCUIT    /    3 LAPS    /    \(String(format:"%.2f",Double(race.trackLength)/1000)) KM").font(.caption.bold())
                            Text(race.best > 0 ? "BEST    "+clockText(race.best) : (race.raceMode ? "\(RaceCore.field) CARS    •    STANDING START" : "TIME TRIAL    •    SOLO")).font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        ForEach(CarSpec.garage.indices,id:\.self) { i in
                            Button { race.selection = i } label: {
                                RoundedRectangle(cornerRadius:5).fill(Color(uiColor:color(CarSpec.garage[i].paint)))
                                    .frame(width:24,height:19).padding(3)
                                    .overlay(RoundedRectangle(cornerRadius:7).stroke(i == race.selection ? .white : .clear,lineWidth:2))
                            }.accessibilityLabel(CarSpec.garage[i].name)
                        }
                        Spacer()
                        Button { race.start() } label: {
                            Label(race.raceMode ? "START RACE" : "START TRIAL",systemImage:"flag.checkered").font(.headline.bold()).italic().foregroundStyle(.black)
                                .padding(.horizontal,19).frame(height:46).background(lime,in:RoundedRectangle(cornerRadius:10))
                        }
                    }
                }.padding(.horizontal,14).padding(.vertical,compact ? 5 : 16)
            }
        }
        #if targetEnvironment(simulator)
        .task {
            if CommandLine.arguments.contains("--check-garage") {
                for car in CarSpec.garage { _ = GaragePhotos.photo(car) }
            }
        }
        #endif
        .task(id:race.selection) {
            await Task.yield()
            if !Task.isCancelled { photo = GaragePhotos.photo(race.spec) }
        }
    }
    private func arrow(_ d: Int) -> some View {
        Button { race.selection = (race.selection+d+CarSpec.garage.count)%CarSpec.garage.count } label: {
            Image(systemName:d>0 ? "chevron.right" : "chevron.left").font(.headline)
                .frame(width:42,height:44).background(.black.opacity(0.42),in:Circle())
        }.accessibilityLabel(d>0 ? "Next car" : "Previous car")
    }
    private func chip(_ name: String,_ on: Bool,_ action: @escaping () -> Void) -> some View {
        Button(name,action:action)
            .font(.system(size:10,weight:.heavy)).padding(.vertical,5).padding(.horizontal,9)
            .foregroundStyle(on ? Color.black : Color.white)
            .background(on ? lime : .white.opacity(0.1),in:Capsule())
    }
    private func tab(_ name: String,_ fancy: Bool) -> some View {
        Button(name) { if race.spec.fancy != fancy { race.selection = fancy ? 2 : 0 } }
            .font(.caption.bold()).padding(.vertical,7).padding(.horizontal,13)
            .foregroundStyle(race.spec.fancy == fancy ? Color.black : Color.white)
            .background(race.spec.fancy == fancy ? lime : .white.opacity(0.11),in:Capsule())
    }
    private func metric(_ name: String,_ fraction: Float) -> some View {
        VStack(spacing:3) {
            HStack { Text(name); Spacer(); Text("\(Int(bound(fraction)*100))") }.font(.caption2.bold()).monospacedDigit()
            ProgressView(value:Double(bound(fraction))).tint(lime)
        }
    }
}
