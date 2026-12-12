# Apex Ridge

<img src="Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="Apex Ridge sports car icon" width="100" height="100">

A native 3D time-trial racer for iPhone and iPad. Drive a rear-wheel-drive coupe around a 1,007 m circuit, manage grip through the bends and beat your best three-lap time.

**iOS 17+** · **SwiftUI** · **SceneKit** · **GameController** · **AVFoundation**

The game generates its car, circuit and sounds locally. No external asset downloads or game accounts are required. Xcode 16.4 compiled the arm64 release build and the lap timing tests passed. On-device performance is unverified.

## Build an unsigned IPA

Changes to the game or build files on `main` trigger a build automatically. To start one manually, follow these steps.

1. Open [Apex unsigned IPA](https://github.com/zadwen/Apexride/actions/workflows/ios.yml) in the Actions tab. Enable workflows if prompted.
2. Choose **Run workflow**, select the default branch and start the run.
3. The macOS runner tests lap timing, builds an arm64 device app and checks its archive. On success, download **Apex-unsigned** from the run’s Artifacts section within seven days.
4. Extract the downloaded ZIP once. Keep **Apex.ipa** intact and sign it using the Windows instructions below.

The build needs no signing keys or Apple credentials in GitHub. To build locally on a Mac with Xcode installed, run `bash build.sh` from the project root.

## Drive

Tap Start Trial, hold Gas and steer with a second finger. Lift before tight turns. Tap Drift during turn-in to free the rear axle, then release and countersteer. Brake stops the car. There is no reverse gear. The circular arrow realigns the car and adds two seconds while racing. Rollovers and departures beyond the rails also trigger recovery. P1/1 is the solo position. The percentage tracks distance around the current lap. Finish three laps for the local record.

A paired extended gamepad uses the left stick, right trigger for throttle, left trigger for brakes, A for drift and Menu for start, pause and resume. Recovery and options use touch. Audio follows the device silent setting.

## Source map

- Sources/GameView.swift contains the entry point, SceneKit view, menus, HUD and touch input.
- Sources/Race.swift handles the main-thread display link, gamepad, recovery, camera, race phases and personal best.
- Sources/Timing.swift unwraps progress across the start line and records splits.
- Sources/TrackScene.swift builds the 1,007 m course, triangle mesh colliders, asphalt, lights, scenery and optional model loader.
- Sources/VehicleController.swift constructs the coupe, wheels, suspension, torque approximation, brakes, smoke and dust.
- Sources/RaceAudio.swift synthesizes the motor, tire squeal and rail impacts.
- Tests/main.swift exercises lap direction, a discontinuity, finish timing and formatting.
- Apex.xcodeproj/project.pbxproj and Info.plist define the app. The build script and .github/workflows/ios.yml create the unsigned package.

## Tune and test

The chassis weighs 1,320 kg. Initial thrust is 9,200 N divided across both rear wheels. Increase mass for slower acceleration at the same force. Increase spring stiffness to limit squat, then adjust rebound damping if the wheels bounce. Keep suspension travel high enough to maintain contact over the crests. Normal friction slip is 1.85, grass uses 0.82 and a rear handbrake slide uses 0.32. The six gear bands drive the tachometer calculation and sound. The force curve is continuous. This is an arcade approximation of a sports car, with a procedural low-poly body and synthesized sounds.

High requests 60 fps, 2x MSAA, at most 2x screen scale and a 1024 shadow map. Eco requests 30 fps at up to 1.25x scale without MSAA or shadows. Eco is preselected in Low Power Mode. Physics uses a 1/120 s step. Verify performance on hardware before treating these targets as measured results.

For a first device test, verify the countdown holds the starting car, both steering directions, simultaneous throttle, rail contact, off-road dust and grip, pause during countdown, background and resume, reset penalty, three splits and persistence after reopening. Test each graphics mode after several laps to check thermal performance. Verify sound with Silent Mode off.

## Optional Blender assets

The default car and track are built in Swift. On Windows or Linux, model your own coupe in Blender at metre scale. Apply rotation and scale. Export as a self-contained USDZ with Y up and the nose pointing down local positive Z in the exported coordinate system. Centre the car body at the origin, about 4.36 m long and 1.85 m wide. The origin rides roughly 0.6 m above the road. Omit wheels. Wheel centres sit at X ±0.88 m, Z +1.39 and −1.36 m. Use Principled BSDF base colour, roughness and metallic, with packed textures.

Create Assets beside Sources. Save the model as Assets/car.usdz. Use Assets/track.usdz for scenery aligned to TrackScene.path. The start is at (0,0,0) facing +Z. The scenery adds to the generated track. Changing the route requires editing the path formula so physics and timing match. Self-contained car.scn and track.scn files are also supported and take precedence. The build script copies them to the app root. For manual Xcode builds add them to Copy Bundle Resources. If imports fail the procedural model remains available. Rebuild after changes.

## Sign with a free Apple Account using AltStore Classic on Windows

1. Follow the official Windows guide linked below. Install iTunes from the Microsoft Store and AltServer from AltStore. Run AltServer as administrator and allow private network access.
2. Connect and unlock your iPhone or iPad by USB. Trust your PC. Sign in to iTunes, enable Wi-Fi sync and apply. Keep both devices on the same local network.
3. In the AltServer tray menu select Install AltStore and your device. Authenticate with your own Apple Account in AltServer. Never enter credentials in the GitHub workflow.
4. On iOS trust your developer profile under Settings → General → VPN & Device Management. Enable Settings → Privacy & Security → Developer Mode. Restart and confirm if prompted.
5. With AltServer running, open AltStore Classic → My Apps → + and select Apex.ipa from Files. Wait for signing and installation. Repeat for the other device.
6. Use Refresh All before seven days elapse with AltServer reachable. If a free account hits an app limit, deactivate an unused sideloaded app before retrying.

## References

- https://developer.apple.com/documentation/scenekit/scnphysicsvehicle
- https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow
- https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows
- https://faq.altstore.io/altstore-classic/your-altstore
