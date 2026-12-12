# Apex Ridge 2.0

<img src="Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="Apex Ridge" width="112" height="112">

A circuit racer for iPhone, iPad and the web. Choose a car and race seven rivals, or set a personal best, on a mountain circuit in changing weather.

**iOS 17+** · **SwiftUI** · **SceneKit** · **GameController** · **AVFoundation** · **Web: three.js + Web Audio**

[Play in the browser](https://zadwen.github.io/Apexride/) · [Releases](https://github.com/zadwen/Apexride/releases) · [Build an IPA](https://github.com/zadwen/Apexride/actions/workflows/ios.yml) · [Game core test](https://github.com/zadwen/Apexride/actions/workflows/suspension.yml) · [Web version](#web-version) · [Import cars](#import-a-car)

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

Pick **Race** (seven rivals, standing start, three laps) or **Trial** (solo), an assist level and the weather on the menu, then start. Hold Gas and steer with a second finger. Brake before tight corners. Hold **Drift** to lock the rear wheels and kick the car sideways, then countersteer. Hold **NOS** for a nitrous boost: the tank refills slowly, faster in a rival's slipstream and while drifting. The camera button cycles chase, far and bumper views. The circular arrow recovers a stuck or backward car and adds two seconds. There is no reverse gear.

- **Assists:** FULL (traction control, ABS, stability control, slower steering, drift guard), SPORT (looser), OFF (none).
- **Weather:** CHANGING starts dry, builds cloud, rains (sometimes a storm with lightning and thunder), then dries. The road soaks and dries over time; a wet road has up to 30% less grip, and rivals brake earlier too.
- **Drifting:** slides at speed score points; linking drifts within 1.6 s raises the multiplier up to ×5. Contact or the grass loses the chain.
- **HUD:** position and leaderboard with gaps, lap and time, speed, gear, rpm, nitrous tank, slipstream and drift score, start lights.

An extended gamepad uses the left stick, right and left triggers, A for drift, B or RB for nitrous, Y for camera, and Menu for start, pause and resume.

## Build an unsigned IPA

Changes to the game and assets on main trigger an automatic release build. From an iPhone open **Actions → Apex unsigned IPA → Run workflow**, choose main, then download the Apex-unsigned artifact after the run turns green. Extract it once in Files. The inner Apex.ipa still needs signing. The workflow needs no Apple credentials.

On macOS with Xcode installed, run `bash build.sh` at the repository root. The script compiles and runs the headless game-core test, builds for arm64, verifies both device families' primary icon entries and checks the car models, audio files, HDR map and ZIP archive. To install with Xcode, open Apex.xcodeproj and choose your development team and a unique bundle ID.

## How driving works (2.0)

Version 2.0 replaces SceneKit's `SCNPhysicsVehicle` with the same custom model as the web build, so both versions drive identically and nothing can shake the chassis:

- **[Vehicle.swift](Sources/Vehicle.swift):** four tyres with a Pacejka-style lateral curve and load sensitivity, longitudinal and lateral load transfer, aero downforce and drag, a friction ellipse (wheelspin, lock-ups and the handbrake eat lateral grip), traction control, ABS, stability control and a drift guard. It runs at a fixed 120 Hz with interpolated rendering. The car follows the analytic road surface instead of colliding with triangles, so there are no contact impulses to launch or vibrate it. Pitch, roll and heave are damped springs on the visible body only.
- **[Dynamics.swift](Sources/Dynamics.swift):** car specs, assists, engine torque curve, six gears with shift hysteresis, nitrous.
- **[Track.swift](Sources/Track.swift):** the 2.47 km Ridge Circuit (centripetal Catmull-Rom through 28 control points, resampled every 1.25 m), terrain height and grid slots.
- **[AI.swift](Sources/AI.swift):** minimum-curvature racing line, grip-limited speed profile, pure-pursuit drivers that overtake, slipstream, use nitrous and rejoin after an off, and car-to-car contact.
- **[RaceCore.swift](Sources/RaceCore.swift):** race rules, positions, drift scoring, results and the weather state.
- **[Race.swift](Sources/Race.swift)**, **[TrackScene.swift](Sources/TrackScene.swift)**, **[CarLoader.swift](Sources/CarLoader.swift)**, **[Effects.swift](Sources/Effects.swift)**, **[RaceAudio.swift](Sources/RaceAudio.swift):** SceneKit scene, car views, cameras, smoke, rain and synthesised audio.

The first five files have no SceneKit dependency. [Tests/main.swift](Tests/main.swift) compiles them on macOS, laps every car twice under AI control and runs two full 8-car races (dry and wet), checking finite state, barrier containment, lap times and that the races finish. The [Game core test](https://github.com/zadwen/Apexride/actions/workflows/suspension.yml) workflow runs it on every change.

Shadow shimmer fix (1.3, kept): the sun direction holds for 0.25 s steps and the shadow focus snaps to whole texels in light space (`updateSun`).

## Graphics

High targets 60 fps with 4× MSAA, a 1.75× screen scale cap, HDR with bloom on lamps and nitrous flames, subtle motion blur and vignette, and directional shadows. Eco targets 30 fps at up to 1.15× scale without those effects, and gives rivals simpler wheels. Low Power Mode selects Eco initially. The scene uses an HDR environment for image-based lighting, PBR materials, an ambient light and a moving sun. Weather dims the sun and sky, thickens the fog, darkens and glosses the wet asphalt, draws rain streaks around the camera, and flashes lightning. Cars throw tyre smoke in slides, dust off the grass and spray on a wet road.

The circuit has rolling terrain with mountains, red and white kerbs, gravel traps, armco on posts, tyre walls at hairpins, a grandstand with crowd, pit building, start gantry, trackside boards for fictional brands, braking boards and a forest of pines and broad-leaf trees.
## Web version

The [web/](web) folder runs the same game in the browser; iOS 2.0 is a native port of it. It needs WebGL 2 and runs in current Chrome, Edge, Firefox and Safari, including on phones.

- **Race** seven AI rivals over three laps of the 2.47 km Ridge Circuit, or run a solo **Time Trial**. Rivals follow a precomputed minimum-curvature racing line with a grip-limited speed profile, overtake, slipstream, use nitrous on straights and rejoin after an off. Mild catch-up keeps the pack close.
- **Weather:** Changing (dry start, clouds build, a shower or storm, then it clears), Clear, Rain or Storm. The road soaks and dries over time: it gets darker and glossier and loses up to 30 % grip. Rain streaks, tyre spray, fog, lightning and thunder come with it.
- **Nitrous and drifting:** hold Shift / N (or the NOS button) for +55 % torque while the tank lasts. Drifting scores points with a combo multiplier up to ×5 and refills the tank. So do slipstreaming and a slow trickle.
- **Assists:** Full, Sport (default) or Off: traction control, ABS, stability control and a drift guard.
- **Sound:** every engine is synthesised from its own firing order (V8, I6, V10, V12), with on/off-throttle layers, lift-off crackle, turbo whine, nitrous hiss, tyre squeal, wind, rain and positional rival engines.
- **Cameras:** chase, far chase and bumper (C or gamepad Y).

**Play:** <https://zadwen.github.io/Apexride/>. The [Web version workflow](.github/workflows/pages.yml) tests and deploys `web/` on every push to main. One-time setup: **Settings → Pages → Build and deployment → Source: GitHub Actions**.

**Controls:** ← → or A D steer, ↑ or W gas, ↓ or S brake, Space handbrake, Shift or N nitrous, C camera, R recover (+2 s), Esc pause, M mute, Q E switch car, Enter start. A standard gamepad uses the left stick, right and left triggers, A for handbrake, B or RB for nitrous, Y for camera and Start for pause. On touch screens, on-screen pedals plus DRIFT and NOS buttons appear.

**Run locally:** any static server works, e.g. `cd web` then `npm run serve` and open <http://localhost:8173>. Opening `index.html` straight from disk does not work, because browsers block ES modules on `file://`.

How the web build avoids shaking and glitches:

- **Fixed 120 Hz step with interpolation.** Physics always advances in 1/120 s steps from an accumulator. The renderer draws a pose interpolated between the last two steps, so motion is smooth at 60, 90, 120 or 144 Hz and never jumps when a frame takes one more or one fewer step.
- **No contact jitter.** The car follows the analytic road surface instead of ray-casting triangles, so there are no contact impulses to launch or vibrate the chassis. Barriers use a swept-box guard (same code on iOS).
- **Tire model.** Each wheel has a slip-angle curve (peak near 8–10°, gentle breakaway), longitudinal and lateral load transfer and a friction circle, so wheelspin or locked brakes cost cornering grip. A 7 % rear grip bias makes the car understeer gently at the limit. Light traction and stability control keep full throttle catchable, and both mostly switch off while Drift is held. The steering limit opens with body slip so you can countersteer.
- **Weight transfer you can see.** Body pitch, roll and heave are damped springs (ζ ≈ 0.6) on the cosmetic shell, driven by filtered accelerations. Wheels and camera never inherit them.
- **Smoothed chase camera** (a port of `ChaseCamera`) with per-axis lerp, shortest-arc yaw and a slightly wider lens at speed.
- **Rendering:** 4× MSAA HDR render target, ACES tone mapping, bloom, speed blur, PCF soft shadows with the same texel snapping as iOS, polygon offset on road decals against z-fighting, a 0.4 m near plane, and adaptive resolution steps of 1.75×, 1.48× and 1.25×. **Eco 30** turns post-processing and shadows off and draws at 30 fps. Physics stays at 120 Hz.

[web/tests/drive.test.mjs](web/tests/drive.test.mjs) is the web counterpart of the Swift game-core test. An autopilot drives every car for three laps, then runs a drift tap and a full-lock barrier hit, checking for finite state, rail containment, lap times and body-attitude jitter. [web/tests/race.test.mjs](web/tests/race.test.mjs) races eight AI cars for two laps with car-to-car contact and checks that every car finishes inside the barriers. Run both with `cd web && npm ci && npm test`.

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
For the web version, export the same model as binary glTF (**File → Export → glTF 2.0**, format .glb, +Y up) and save it as `web/assets/cars/Body_<id>.glb`. Name the paint material `paint` so each profile can recolour it, and name the brake light material `stop` so it lights up.

6. Rebuild and check the preview, then test it under braking. [CarLoader.swift](Sources/CarLoader.swift) centres and uniformly scales the model to fit the selected profile, keeping the chassis independent. If the arches do not align, edit the model or wheelbase. Unreadable files fall back to the built-in body.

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
