# Apex Ridge 1.1

<img src="Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="Apex Ridge" width="112" height="112">

A native three-lap time trial for iPhone and iPad. Choose a car, queue a track on the radio and set a personal best on a 1,007 m mountain circuit.

**iOS 17+** · **SwiftUI** · **SceneKit** · **GameController** · **AVFoundation**

[Releases](https://github.com/zadwen/Apexride/releases) · [Build an IPA](https://github.com/zadwen/Apexride/actions/workflows/ios.yml) · [Suspension tests](https://github.com/zadwen/Apexride/actions/workflows/suspension.yml) · [Import cars](#import-a-car)

## Garage

The four included cars use original procedural bodywork and wheels. Select **GT** or **Fancy**, then use the arrows or paint swatches. The garage shows a cached SceneKit snapshot. Speed, acceleration and handling bars compare tuning values, not measured performance. The record is shared across cars.

| Car | Class | Mass | Peak torque | Max steering | Wheelbase | Body L × W |
|---|---|---:|---:|---:|---:|---:|
| Velocita GT | GT | 1,390 kg | 435 Nm | 0.47 rad | 2.68 m | 4.45 × 1.91 m |
| Strada RS | GT | 1,180 kg | 395 Nm | 0.52 rad | 2.49 m | 4.18 × 1.86 m |
| Solara S | Supercar | 1,310 kg | 560 Nm | 0.46 rad | 2.74 m | 4.57 × 2.00 m |
| Vanta XR | Hypercar | 1,450 kg | 690 Nm | 0.43 rad | 2.82 m | 4.75 × 2.04 m |

Tap the waveform to cycle through three original offline instrumentals and **Radio off**. Overcrest runs at 128 BPM, Salt Light at 106 BPM and Night Sector at 144 BPM. The speaker toggles all sound. Audio respects Silent Mode.

## Drive

Hold Gas and steer with a second finger. Lift before tight corners. Briefly hold Drift during turn-in to loosen rear grip, then countersteer. Brake stops the car. The circular arrow recovers a stuck or backward car and adds two seconds to the lap. There is no reverse gear. P1/1 indicates a solo trial. The bar shows distance around the current lap.

An extended gamepad uses the left stick, right and left triggers, A for drift, and Menu for start, pause and resume. Use touch to select cars, recover or adjust options.

## Build an unsigned IPA

Changes to the game and assets on main trigger an automatic release build. From an iPhone open **Actions → Apex unsigned IPA → Run workflow**, choose main, then download the Apex-unsigned artifact after the run turns green. Extract it once in Files. The inner Apex.ipa still needs signing. The workflow needs no Apple credentials.

On macOS with Xcode installed, run `bash build.sh` at the repository root. The script checks lap timing, compiles for arm64, verifies both device families' primary icon entries and checks the audio files, HDR map and ZIP archive. To install with Xcode, open Apex.xcodeproj and choose your development team and a unique bundle ID.

## Why the chassis shook

1. **Road contact.** With chassis CCD and road-triangle collisions enabled together, the test rig could launch vertically near the configured CCD threshold. The old release used 0.35 m per step. At the 0.18 m test threshold and 120 Hz, the onset was near 21.6 m/s. Wheels now support the car on one welded road collider. The body collides with the rails. The code also sweeps box extents along the track normal because Apple only documents native CCD for spheres. Recovery handles rollovers and departures.
2. **Two clocks.** Reading a physics body's velocity outside SceneKit's renderer loop can return stale values. The old display link ran separately from the simulator. A single delegate now consumes input once before physics and reads the simulated pose afterward. The world steps at 120 Hz. Only immutable dashboard snapshots go to SwiftUI.
3. **Abrupt load changes.** Grip, steering, handbrake and the cosmetic shell now respond smoothly over time. Suspension stiffness is 31, compression 4.5, rebound damping 5.6, rest length 0.32 m, maximum travel 14 cm, maximum force 7.25 × vehicle mass in N per wheel. Baseline friction slip varies from 1.39 to 1.56. SceneKit has no public wheel rollInfluence setter. The visual roll gain of 0.58 acts on the body mesh only.

[VehicleRig.swift](Sources/VehicleRig.swift) sets up physics. [Dynamics.swift](Sources/Dynamics.swift) maps RPM to rear axle force with six ratios, shift hysteresis and a torque peak at 4,650 rpm. A slip-angle curve estimates tire loading to modulate grip without applying a duplicate lateral impulse. [VehicleController.swift](Sources/VehicleController.swift) handles visual weight transfer, rail prediction and the independent camera. [Race.swift](Sources/Race.swift) owns the renderer callbacks.

The regression test in [Tests/Rig](Tests/Rig/main.swift) runs a macOS SceneKit simulation with four cars at 30 and 60 Hz on two road profiles. It checks forward speed, lateral movement, ground-relative height, frame-to-frame heave and roll. The same test then drives all four profiles around the actual circuit at both rates and checks all 720 segments. These scripted runs do not measure iPhone frame rates or guarantee stability in every collision.

## Graphics

High targets 60 fps with 4× MSAA, a 1.75× screen scale cap, native camera HDR, bloom, subtle motion blur and directional shadows. Eco targets 30 fps at up to 1.15× scale without those effects. Low Power Mode selects Eco initially. The scene uses a procedural HDR environment for image-based lighting, PBR materials with roughness and metalness textures, an ambient light and a moving sun. The daylight cycle changes light colour, shadow direction and sky intensity. It uses environment reflections. Screen-space reflections are not implemented.

## Import a car

These optional, stylized examples are from [Kenney's Car Kit](https://kenney.nl/assets/car-kit). None are required or preinstalled. The CC0 dedication permits commercial reuse under copyright. Check each downloaded archive, keep its license and avoid adding third-party branding or designs you have no rights to use.

| Optional model | License | Suggested replacement |
|---|---|---|
| [Sedan Sports](https://gamedev.trebeljahr.com/kenney/car-kit/sedan-sports) | [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/) | velocita.usdz |
| [Race](https://gamedev.trebeljahr.com/kenney/car-kit/race) | CC0 1.0 | strada.usdz |
| [Race Future](https://gamedev.trebeljahr.com/kenney/car-kit/race-future) | CC0 1.0 | vanta.usdz |

1. In Blender import a GLB using **File → Import → glTF 2.0**. Start with metre units. Remove cameras, lights, wheels, collision meshes, armatures and unrelated scenery. The car loader supplies four moving wheels.
2. Use the garage table for body size and wheelbase. Centre the wheelbase around the origin. The exported model uses Y up, positive Z forward and X across. Wheel centres are at X ±(width/2 − 0.135 m), Z ±wheelbase/2. The tire radius is 0.345 m. Apply rotation and scale. Check axes after export.
3. Use Principled BSDF. Start with paint roughness 0.22 and metallic 0.57, dark glass roughness 0.11 and metallic 0.08, rubber roughness 0.82 and metallic 0. Use sRGB for base colour and Non-Color for roughness, normal and metallic maps. Bake procedural materials into textures and pack them. Prefer one or two 1K atlases.
4. Use **File → Export → Universal Scene Description** and choose a .usdz filename. If needed, use Apple's Reality Converter to turn an exported OBJ with textures into USDZ on macOS. For an SCN alternative, open a supported model in Xcode's SceneKit editor, convert it to a SceneKit scene and check the .scn is self-contained. Renaming a GLB does not convert it.
5. Place a single file in Assets named velocita, strada, solara or vanta with extension .usdz or .scn. The build script copies it into the app root. For direct Xcode builds add the file to the Apex target's Copy Bundle Resources. The named .scn takes precedence. The older car.usdz or car.scn name also works for Velocita. A track file adds scenery only.
6. Rebuild and check the preview, then test the suspension under braking. [CarLoader.swift](Sources/CarLoader.swift) centres and uniformly scales the model to fit the selected profile, keeping the chassis independent. If the arches do not align, edit the model or wheelbase. Unreadable files fall back to the built-in body.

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
