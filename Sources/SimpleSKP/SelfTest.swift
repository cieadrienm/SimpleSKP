import AppKit
import SceneKit
import SimpleSKPCore
import SimpleSKPViewport

/// `SimpleSKP --self-test [file.skp]`: PASS/FAIL lines, exit 1 on any FAIL. A missing framework is INFO here (the
/// unbundled `.build` binary may have none); reading the given file then fails.
@MainActor
enum SelfTest {
    static func runAndExit(file: String?) -> Never {
        var failures = 0
        func check(_ condition: Bool, _ message: String) {
            if condition {
                print("PASS: \(message)")
            } else {
                failures += 1
                fputs("FAIL: \(message)\n", stderr)
            }
        }

        // 1. Header of a synthetic file, as SketchUp writes it (UTF-16LE with length-prefixed strings).
        var header = Data([0xFF, 0xFE, 0xFF, 0x0E])
        header.append("SketchUp Model".data(using: .utf16LittleEndian)!)
        header.append(contentsOf: [0xFF, 0xFE, 0xFF, 0x0A])
        header.append("{17.3.116}".data(using: .utf16LittleEndian)!)
        let info = SKPFileInfo.parse(header: header, url: URL(fileURLWithPath: "/tmp/self-test.skp"), fileSize: header.count)
        check(info.version == "17.3.116" && info.versionLabel == "SketchUp 2017", "Header parse → 17.3.116, SketchUp 2017")

        // 2. SketchUp's framework.
        if let location = SketchUpAPI.locate() {
            print("PASS: SketchUp framework found at \(location.frameworkURL.path) (\(location.origin ?? "SIMPLESKP_SKETCHUP_SDK"))")
        } else {
            print("INFO: SketchUp framework not found — files show their thumbnail only")
        }

        // 3. Scene of the synthetic cube.
        let scene = ViewportScene(model: SyntheticModel.cube())
        let nodes = scene.scene.rootNode.childNodes { _, _ in true }.count
        check(nodes > 0, "Cube scene has \(nodes) nodes")

        // 4. Rendered view.
        let view = ViewportView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        view.present(scene)
        check(Snapshot.isNonUniform(view.snapshot()), "Viewport snapshot of the cube is non-uniform")

        // 4b. Native SpaceNavigator HID decoding & C² camera physics.
        var decoder = SpaceMouseReportDecoder()
        _ = decoder.decode(reportID: 1, bytes: [0x01, 0x00, 0x00, 0xA2, 0xFE, 0x00, 0x00]) // ty = -350 -> forward == 1.0
        let decodedAxes = decoder.normalizedAxes
        let initialDistance = view.rig.pose.distance
        let initialTarget = view.rig.pose.target
        view.rig.spaceMouseMode = .orbit
        view.applySpaceMouseInput(axes: decodedAxes, shift: false, option: false)
        for _ in 0..<30 { view.rig.step(dt: 1.0 / 60.0) }
        let zoomedDistance = view.rig.pose.distance
        view.resetSpaceMouseInput()
        check(
            decoder.hasRawDeflection && decodedAxes.forward > 0.9 && zoomedDistance < initialDistance && simd_distance(view.rig.pose.target, initialTarget) < 1e-4,
            "SpaceNavigator HID decode + C² target-orbit zoom (\(String(format: "%.3f", initialDistance)) → \(String(format: "%.3f", zoomedDistance)) m)"
        )

        // 4c. Native PS4 DualShock 4 / PS5 DualSense shaping, hybrid Share switcher, touchpad & C² camera physics.
        var switcher = DualShockModeSwitcher(defaultCameraLayer: .cameraOrbit)
        _ = switcher.handleSharePressed(at: 1.00)
        let tapLayer = switcher.handleShareReleased(at: 1.10) // < 260 ms -> locked .scenicSculpt
        _ = switcher.handleSharePressed(at: 2.00)
        let untapLayer = switcher.handleShareReleased(at: 2.08) // < 260 ms -> back to .cameraOrbit
        _ = switcher.handleSharePressed(at: 3.00)
        let clutchReleaseLayer = switcher.handleShareReleased(at: 3.45) // >= 260 ms -> momentary clutch back to .cameraOrbit
        var tracker = DualShockTouchpadTracker()
        let firstTouch = tracker.update(primaryX: 0.4, primaryY: -0.3, secondaryX: 0, secondaryY: 0, timestamp: 1.0)
        let slideTouch = tracker.update(primaryX: 0.48, primaryY: -0.25, secondaryX: 0, secondaryY: 0, timestamp: 1.02)
        let liftTouch = tracker.update(primaryX: 0, primaryY: 0, secondaryX: 0, secondaryY: 0, timestamp: 1.04)
        let preFOV = view.fieldOfView
        let preDist = view.rig.pose.distance
        let shapedRight = DualShockSignalShaper.shapeStick(x: 0.0, y: 1.0)
        view.applyDualShockInput(
            analog: DualShockAnalogState(rightStick: shapedRight, dpad: SIMD2<Float>(0, 1)),
            layer: .cameraOrbit,
            speedGear: .normal
        )
        for _ in 0..<25 { view.rig.step(dt: 1.0 / 60.0) }
        let postDist = view.rig.pose.distance
        let postFOV = view.fieldOfView
        view.resetDualShockInput()
        check(
            tapLayer == .scenicSculpt && untapLayer == .cameraOrbit && clutchReleaseLayer == .cameraOrbit
                && firstTouch == .none && liftTouch == .none
                && ({ if case .oneFingerDelta = slideTouch { return true }; return false })()
                && postDist < preDist && postFOV < preFOV,
            "DualShock 4 / DualSense C² orbit zoom + D-Pad optical focal (\(String(format: "%.1f", preFOV))° → \(String(format: "%.1f", postFOV))°)"
        )

        // 5. A real file.
        if let file {
            do {
                let model = try SKPReader.load(URL(fileURLWithPath: (file as NSString).expandingTildeInPath))
                let s = model.stats
                check(s.faces > 0 || s.splats > 0, "\(file): \(s.faces) faces, \(s.splats) splats, \(s.edges) edges, \(s.instances) instances, \(s.definitions) definitions, \(model.layers.count) layers, \(model.scenes.count) scenes in \(String(format: "%.2f", s.loadSeconds)) s")
            } catch {
                check(false, "\(file): \(error.localizedDescription)")
            }
        }

        if failures == 0 {
            print("SimpleSKP self-test: ALL PASSED")
            exit(0)
        }
        fputs("SimpleSKP self-test: \(failures) FAILURE(S)\n", stderr)
        exit(1)
    }
}
