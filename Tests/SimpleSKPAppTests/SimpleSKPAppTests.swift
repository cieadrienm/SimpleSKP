import AppKit
import Metal
import simd
import SimpleSKPCore
import SimpleSKPMCPCore
import SimpleSKPVideoBridge
@testable import SimpleSKPViewport
import XCTest
@testable import SimpleSKP

@MainActor
final class SimpleSKPAppTests: XCTestCase {
    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        // Made before anything touches `NSDocumentController.shared`, so it becomes the shared one.
        _ = DocumentController()
        UserDefaults.standard.removeObject(forKey: Preferences.Key.showSidebar)
    }

    /// The sibling targets start as `fatalError("todo: …")` stubs; a crash cannot be caught, so skip instead.
    private func skipIfStub(_ file: String) throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources").appendingPathComponent(file)
        let source = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try XCTSkipIf(source.contains("fatalError(\"todo: "), "\(file) is still a stub")
    }

    func testMainMenuTitlesAndCameraKeys() {
        let menu = MainMenu.build(delegate: AppDelegate())
        let titles = menu.items.map(\.title)
        for title in [L("Fichier", "File"), L("Édition", "Edit"), L("Présentation", "View"), L("Caméra", "Camera"), L("Débogage", "Debug"), L("Fenêtre", "Window"), L("Aide", "Help")] {
            XCTAssertTrue(titles.contains(title), "missing menu \(title) in \(titles)")
        }
        let debug = try! XCTUnwrap(menu.items.first { $0.title == L("Débogage", "Debug") }?.submenu)
        let profilerItem = try! XCTUnwrap(debug.items.first { $0.action == #selector(AppDelegate.toggleFrameProfiler(_:)) })
        XCTAssertEqual(Snapshot.keyLabel(profilerItem), "⌥⌘M")
        let camera = menu.items.first { $0.title == L("Caméra", "Camera") }?.submenu
        XCTAssertEqual(camera?.items.count, 7)
        XCTAssertEqual(camera?.items.map(\.keyEquivalent), ["1", "2", "3", "4", "5", "6", "7"])
        XCTAssertEqual(camera?.items.map(\.tag), Array(0..<7))
        let file = menu.items.first { $0.title == L("Fichier", "File") }?.submenu
        XCTAssertFalse(file?.items.contains { $0.action == #selector(NSDocument.save(_:)) } ?? true, "a viewer has no Save")
        let view = try! XCTUnwrap(menu.items.first { $0.title == L("Présentation", "View") }?.submenu)
        func item(_ action: Selector) -> NSMenuItem? { view.items.first { $0.action == action } }
        XCTAssertEqual(item(#selector(SKPDocument.resetView(_:)))?.keyEquivalent.lowercased(), "z")
        XCTAssertEqual(item(#selector(SKPDocument.resetView(_:)))?.keyEquivalentModifierMask, [], "Z without modifiers resets view")
        XCTAssertEqual(item(#selector(SKPDocument.zoomExtents(_:)))?.keyEquivalent.lowercased(), "z")
        XCTAssertEqual(item(#selector(SKPDocument.zoomExtents(_:)))?.keyEquivalentModifierMask, [.shift], "⇧Z, no ⌘")
        XCTAssertEqual(item(#selector(SKPDocument.toggleGrid(_:)))?.keyEquivalent, "g")
        XCTAssertEqual(item(#selector(SKPDocument.toggleGrid(_:)))?.keyEquivalentModifierMask, [.command, .option])
        XCTAssertEqual(item(#selector(SKPDocument.toggleSidebarPanel(_:)))?.keyEquivalent, "s")
        XCTAssertEqual(item(#selector(SKPDocument.toggleSidebarPanel(_:)))?.keyEquivalentModifierMask, [.command, .option])
        XCTAssertEqual(item(#selector(SKPDocument.togglePerspective(_:)))?.keyEquivalent, "p")
        XCTAssertEqual(item(#selector(SKPDocument.togglePerspective(_:)))?.keyEquivalentModifierMask, [.command, .option])
        XCTAssertEqual(Snapshot.keyLabel(item(#selector(SKPDocument.toggleSidebarPanel(_:)))!), "⌥⌘S")
        XCTAssertEqual(Snapshot.keyLabel(item(#selector(SKPDocument.toggleFreeFlight(_:)))!), "⌥⌘F")
        XCTAssertEqual(Snapshot.keyLabel(item(#selector(SKPDocument.toggleShadows(_:)))!), "⌥⌘O")
        XCTAssertEqual(Snapshot.keyLabel(item(#selector(SKPDocument.toggleAmbientOcclusion(_:)))!), "⌥⌘A")
        XCTAssertEqual(Snapshot.keyLabel(item(#selector(SKPDocument.toggleSyphonOutput(_:)))!), "⌥⌘Y")
    }

    func testFreeFlyShowsHowToExit() {
        let model = DocumentModel()
        model.setModel(SyntheticModel.cube())
        model.viewport.isFreeFlying = true
        XCTAssertEqual(model.statusText, L("Vol libre — Échap pour sortir", "Free fly — Esc to exit"))
        model.viewport.isFreeFlying = false
        XCTAssertFalse(model.isFreeFlying)
    }

    func testDocumentControllerTypes() throws {
        let controller = try XCTUnwrap(NSDocumentController.shared as? DocumentController)
        XCTAssertEqual(try controller.typeForContents(of: URL(fileURLWithPath: "/tmp/Salle.SKP")), "com.sketchup.skp")
        XCTAssertEqual(try controller.typeForContents(of: URL(fileURLWithPath: "/tmp/Plan.DWG")), "com.autodesk.dwg")
        XCTAssertEqual(try controller.typeForContents(of: URL(fileURLWithPath: "/tmp/Coupe.dxf")), "com.autodesk.dxf")
        XCTAssertTrue(controller.documentClass(forType: "com.sketchup.skp") == SKPDocument.self)
        XCTAssertTrue(controller.documentClass(forType: "com.autodesk.dwg") == SKPDocument.self)
        XCTAssertTrue(controller.documentClass(forType: "com.autodesk.dxf") == SKPDocument.self)
        let panel = NSOpenPanel()
        controller.configurePanel(panel)
        let allowed = panel.allowedContentTypes
        XCTAssertTrue(allowed.contains { $0.identifier == "com.sketchup.skp" || $0.preferredFilenameExtension == "skp" })
        XCTAssertTrue(allowed.contains { $0.identifier == "com.autodesk.dwg" || $0.preferredFilenameExtension == "dwg" })
        XCTAssertTrue(allowed.contains { $0.identifier == "com.autodesk.dxf" || $0.preferredFilenameExtension == "dxf" })
    }

    func testDocumentModelWithCube() {
        let model = DocumentModel()
        model.setModel(SyntheticModel.cube())
        XCTAssertTrue(model.showSidebar, "two layers and a scene show the sidebar")
        model.selectScene(0)
        XCTAssertEqual(model.selectedScene, 0)
        XCTAssertEqual(model.layerVisible, [true, true])
        model.toggleLayer(1)
        XCTAssertEqual(model.layerVisible, [true, false])
        model.nextScene()   // wraps around the single scene and shows its layers again
        XCTAssertEqual(model.selectedScene, 0)
        XCTAssertEqual(model.layerVisible, [true, true])
        XCTAssertTrue(model.statusText.contains(L("faces", "faces")), model.statusText)
        XCTAssertTrue(model.statusText.contains("SketchUp 2023"), model.statusText)

        model.soloLayer(1)
        XCTAssertEqual(model.layerVisible, [false, true], "solo isolates layer 1")
        model.soloLayer(1)
        XCTAssertEqual(model.layerVisible, [true, true], "solo again restores all layers")
        model.setAllLayers(visible: false)
        XCTAssertEqual(model.layerVisible, [false, false])
        model.setAllLayers(visible: true)
        XCTAssertEqual(model.layerVisible, [true, true])
    }

    /// A scene that does not save layer visibility (nil) leaves the layers as they are, like SketchUp.
    func testSceneWithoutSavedLayersKeepsVisibility() {
        var cube = SyntheticModel.cube()
        cube.scenes = [SKPModel.Scene(name: "Caméra seule", camera: cube.camera, hiddenLayers: nil)]
        let model = DocumentModel()
        model.setModel(cube)
        model.toggleLayer(1)
        model.selectScene(0)
        XCTAssertEqual(model.selectedScene, 0)
        XCTAssertEqual(model.layerVisible, [true, false])
    }

    /// The status bar gives the size of what is shown: hiding « Décor » (the cube at x = 1.5 m) narrows it.
    func testStatusBarShowsVisibleSize() {
        let model = DocumentModel()
        model.present(ViewportScene(model: SyntheticModel.cube()), seconds: 0.1)
        let one = Format.decimal(1 as Float)
        XCTAssertTrue(model.statusText.contains("\(Format.decimal(2.5 as Float)) × \(one) × \(one) m"), model.statusText)
        model.toggleLayer(1)
        XCTAssertTrue(model.statusText.contains("\(one) × \(one) × \(one) m"), model.statusText)
        model.selectScene(0) // saves « all shown »
        XCTAssertTrue(model.statusText.contains("\(Format.decimal(2.5 as Float)) × \(one) × \(one) m"), model.statusText)
    }

    /// D7: Ombres and Occlusion ambiante are remembered: written on toggle, read by the next document.
    func testShadowsAndOcclusionAreRemembered() {
        let keys = [Preferences.Key.shadowsEnabled, Preferences.Key.ambientOcclusionEnabled]
        keys.forEach(UserDefaults.standard.removeObject(forKey:))
        defer { keys.forEach(UserDefaults.standard.removeObject(forKey:)) }
        let first = DocumentModel()
        first.present(ViewportScene(model: SyntheticModel.cube()), seconds: 0)
        let (shadows, occlusion) = (first.shadowsEnabled, first.ambientOcclusionEnabled)
        XCTAssertEqual(first.scene?.shadowsEnabled, shadows)
        XCTAssertEqual(first.viewport.ambientOcclusionEnabled, occlusion)
        first.toggleShadows()
        first.toggleAmbientOcclusion()
        XCTAssertEqual(Preferences.shadowsEnabled, !shadows)
        XCTAssertEqual(Preferences.ambientOcclusionEnabled, !occlusion)
        let next = DocumentModel()
        next.present(ViewportScene(model: SyntheticModel.cube()), seconds: 0)
        XCTAssertEqual(next.scene?.shadowsEnabled, !shadows)
        XCTAssertEqual(next.viewport.ambientOcclusionEnabled, !occlusion)
    }

    func testNumbersInBothLanguages() {
        let saved = Localization.current
        defer { Localization.current = saved }
        Localization.current = .fr
        XCTAssertEqual(Format.count(184_320, "face"), "184\u{202F}320 faces")
        XCTAssertEqual(Format.count(0, "face"), "0 face")
        XCTAssertEqual(Format.decimal(48.04 as Float), "48,0")
        XCTAssertEqual(Format.seconds(1.94), "1,9 s")
        Localization.current = .en
        XCTAssertEqual(Format.count(184_320, "face"), "184,320 faces")
        XCTAssertEqual(Format.count(0, "face"), "0 faces")
        XCTAssertEqual(Format.count(1, "face"), "1 face")
        XCTAssertEqual(Format.seconds(1.94), "1.9 s")
    }

    func testSidebarHiddenWithoutScenesAndSingleLayer() {
        var cube = SyntheticModel.cube()
        cube.scenes = []
        cube.layers = [cube.layers[0]]
        let model = DocumentModel()
        model.setModel(cube)
        XCTAssertFalse(model.showSidebar)
    }

    func testSnapshotOfCube() throws {
        try skipIfStub("SimpleSKPViewport/ViewportScene.swift")
        try skipIfStub("SimpleSKPViewport/ViewportView.swift")
        let model = DocumentModel()
        let cube = SyntheticModel.cube()
        model.info = cube.fileInfo
        let (rep, viewportRect) = try XCTUnwrap(Snapshot.render(model: model, presenting: ViewportScene(model: cube), seconds: 0.1))
        XCTAssertTrue(model.isReady)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("simpleskp-test-\(UUID().uuidString).png")
        try png.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let size = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
        XCTAssertGreaterThan(size, 20_000)
        XCTAssertGreaterThan(viewportRect.minX, 0, "the sidebar is left of the viewport")
        XCTAssertTrue(Snapshot.isNonUniform(rep, in: viewportRect), "the 3D is visible in the viewport region")
    }
}

@MainActor
final class SnapshotCheckTests: XCTestCase {
    private func rep(drawing: (CGRect) -> Void) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 100, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        Theme.background.setFill()
        CGRect(x: 0, y: 0, width: 200, height: 100).fill()
        drawing(CGRect(x: 0, y: 0, width: 200, height: 100))
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    func testUniformAndFlatShapes() {
        XCTAssertFalse(Snapshot.isNonUniform(rep { _ in }))
        // One flat grey plane, as a flat-shaded model draws: few colours, but clearly not empty.
        XCTAssertTrue(Snapshot.isNonUniform(rep { _ in NSColor.gray.setFill(); CGRect(x: 20, y: 20, width: 60, height: 40).fill() }))
        // The left half is empty, the right half drawn: the region decides.
        let half = rep { _ in NSColor.white.setFill(); CGRect(x: 100, y: 0, width: 100, height: 100).fill() }
        XCTAssertFalse(Snapshot.isNonUniform(half, in: CGRect(x: 0, y: 0, width: 100, height: 100)))
        XCTAssertTrue(Snapshot.isNonUniform(half))
    }
}

@MainActor
final class DocumentOpenTests: XCTestCase {
    /// The real AppKit path: controller → type → SKPDocument.read (header) → background load → ready scene.
    func testOpenFixtureThroughDocumentController() throws {
        _ = NSApplication.shared
        _ = DocumentController()
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/VerreMirroir.skp")
        let opened = expectation(description: "opened")
        var document: NSDocument?
        NSDocumentController.shared.openDocument(withContentsOf: fixture, display: false) { doc, _, error in
            XCTAssertNil(error)
            document = doc
            opened.fulfill()
        }
        wait(for: [opened], timeout: 10)
        let skp = try XCTUnwrap(document as? SKPDocument)
        defer { skp.close() }
        XCTAssertEqual(skp.fileType, "com.sketchup.skp")
        XCTAssertEqual(skp.fileURL?.standardizedFileURL, fixture.standardizedFileURL)
        XCTAssertEqual(skp.model.info?.versionLabel, "SketchUp 8")

        try XCTSkipUnless(SketchUpAPI.isAvailable, "SketchUp not installed: the model cannot load")
        skp.startLoading()
        let ready = expectation(for: NSPredicate { _, _ in MainActor.assumeIsolated { skp.model.isReady || skp.model.error != nil } }, evaluatedWith: nil)
        wait(for: [ready], timeout: 30)
        XCTAssertNil(skp.model.error)
        XCTAssertEqual(skp.model.skp?.stats.faces, 18)
        XCTAssertNotNil(skp.model.loadSeconds)
    }

    /// Closing before `.ready` cancels: the scene is never presented and nothing crashes or leaks.
    func testCloseDuringLoad() throws {
        try XCTSkipUnless(SketchUpAPI.isAvailable, "SketchUp SDK not found: nothing loads, nothing to cancel")
        _ = NSApplication.shared
        _ = DocumentController()
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/VerreMirroir.skp")
        let opened = expectation(description: "opened")
        var document: NSDocument?
        NSDocumentController.shared.openDocument(withContentsOf: fixture, display: false) { doc, _, _ in
            document = doc
            opened.fulfill()
        }
        wait(for: [opened], timeout: 10)
        let skp = try XCTUnwrap(document as? SKPDocument)
        skp.makeWindowControllers()
        skp.startLoading()
        skp.close()
        // Long enough for the background load of 18 faces and its main-queue hop (an expectation drains the queue).
        let settled = expectation(description: "settled")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { settled.fulfill() }
        wait(for: [settled], timeout: 5)
        XCTAssertTrue(skp.cancelled.withLock { $0 }, "close() raised the flag the reader and the main-queue hop check")
        XCTAssertFalse(skp.model.isReady, "a closed document never presents its scene")
        XCTAssertNil(skp.model.skp, "the loaded model was dropped, not presented")
        XCTAssertFalse(NSDocumentController.shared.documents.contains(skp))
    }
}

@MainActor
final class OSCAndCameraRemoteTests: XCTestCase {
    func testOSCCodecRoundTripAndBundle() {
        let msg1 = OSCCodec.Message(
            address: "/simpleskp/camera/position",
            arguments: [.float(1.5), .float(-4.25), .float(1.70)]
        )
        let encoded1 = OSCCodec.encode(msg1)
        let decoded1 = OSCCodec.decode(encoded1)
        XCTAssertEqual(decoded1, [msg1])

        let msg2 = OSCCodec.Message(
            address: "/simpleskp/style",
            arguments: [.string("clay"), .int(1), .bool(true), .impulse]
        )
        let encoded2 = OSCCodec.encode(msg2)
        var bundle = Data("#bundle\0".utf8)
        bundle.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 1]) // timetag
        var len1 = UInt32(encoded1.count).bigEndian
        withUnsafeBytes(of: &len1) { bundle.append(contentsOf: $0) }
        bundle.append(encoded1)
        var len2 = UInt32(encoded2.count).bigEndian
        withUnsafeBytes(of: &len2) { bundle.append(contentsOf: $0) }
        bundle.append(encoded2)

        let decodedBundle = OSCCodec.decode(bundle)
        XCTAssertEqual(decodedBundle, [msg1, msg2])
    }

    func testOSCQueryTreeHostInfoAndRoot() throws {
        let hostObj = OSCQueryTree.hostInfoJSON(name: "SimpleSKP", oscPort: 9150)
        XCTAssertEqual(hostObj["NAME"] as? String, "SimpleSKP")
        XCTAssertEqual(hostObj["OSC_PORT"] as? Int, 9150)
        XCTAssertEqual(hostObj["OSC_TRANSPORT"] as? String, "UDP")

        let specs: [OSCQueryParameterSpec] = [
            OSCQueryParameterSpec(path: "/simpleskp/camera/fov", typeTag: "f", description: "FOV", min: 10, max: 120, values: [35.0]),
            OSCQueryParameterSpec(path: "/simpleskp/camera/position", typeTag: "fff", description: "Position", min: -50, max: 50, values: [1.0, 2.0, 1.7]),
        ]
        let rootObj = OSCQueryTree.rootJSON(parameters: specs, description: "SimpleSKP")
        let contents = try XCTUnwrap(rootObj["CONTENTS"] as? [String: Any])
        let simpleskp = try XCTUnwrap(contents["simpleskp"] as? [String: Any])
        let cam = try XCTUnwrap((simpleskp["CONTENTS"] as? [String: Any])?["camera"] as? [String: Any])
        let fovNode = try XCTUnwrap((cam["CONTENTS"] as? [String: Any])?["fov"] as? [String: Any])
        XCTAssertEqual(fovNode["FULL_PATH"] as? String, "/simpleskp/camera/fov")
        XCTAssertEqual(fovNode["TYPE"] as? String, "f")

        let subNode = try XCTUnwrap(OSCQueryTree.nodeJSON(at: "/simpleskp/camera/position", in: rootObj))
        XCTAssertEqual(subNode["FULL_PATH"] as? String, "/simpleskp/camera/position")
        XCTAssertEqual(subNode["TYPE"] as? String, "fff")
    }

    func testFineCameraControlsOnDocumentModel() {
        let model = DocumentModel()
        model.present(ViewportScene(model: SyntheticModel.cube()), seconds: 0.1)

        model.setCameraFOV(52)
        XCTAssertEqual(model.cameraFOV, 52, accuracy: 0.05)

        model.setCameraFocalLength(50)
        XCTAssertEqual(model.cameraFocalLengthMM, 50, accuracy: 0.5)

        model.setCameraExposure(1.25)
        XCTAssertEqual(model.cameraExposure, 1.25, accuracy: 0.01)

        model.setCameraPosition(SIMD3<Float>(3, -6, 2.4))
        XCTAssertEqual(model.cameraPosition.x, 3, accuracy: 0.01)
        XCTAssertEqual(model.cameraPosition.y, -6, accuracy: 0.01)
        XCTAssertEqual(model.cameraPosition.z, 2.4, accuracy: 0.01)

        model.setCameraOrientation(yawDegrees: 45, pitchDegrees: -15)
        XCTAssertEqual(model.cameraYawDegrees, 45, accuracy: 0.1)
        XCTAssertEqual(model.cameraPitchDegrees, -15, accuracy: 0.1)

        model.levelCameraHorizon(animated: false)
        XCTAssertEqual(model.cameraPitchDegrees, 0, accuracy: 0.05)

        model.setCameraEyeHeight(1.70)
        XCTAssertEqual(model.cameraPosition.z, 1.70, accuracy: 0.01)

        model.setCameraLookAt(position: SIMD3<Float>(0, -5, 1.7), target: SIMD3<Float>(0, 0, 1.7), animated: false)
        XCTAssertEqual(model.cameraPosition.y, -5, accuracy: 0.01)
        XCTAssertEqual(model.cameraTarget.y, 0, accuracy: 0.05)
    }

    func testRemoteControlServerOSCHandlingAndNamespace() {
        let model = DocumentModel()
        model.present(ViewportScene(model: SyntheticModel.cube()), seconds: 0.1)
        let server = RemoteControlServer.shared
        server.overrideModel = model
        defer { server.overrideModel = nil }

        server.handleOSCMessage(OSCCodec.Message(address: "/simpleskp/camera/fov", arguments: [.float(64)]))
        XCTAssertEqual(model.cameraFOV, 64, accuracy: 0.05)

        server.handleOSCMessage(OSCCodec.Message(address: "/simpleskp/camera/position", arguments: [.float(2), .float(-8), .float(1.7)]))
        XCTAssertEqual(model.cameraPosition.x, 2, accuracy: 0.01)
        XCTAssertEqual(model.cameraPosition.y, -8, accuracy: 0.01)
        XCTAssertEqual(model.cameraPosition.z, 1.7, accuracy: 0.01)

        server.handleOSCMessage(OSCCodec.Message(address: "/simpleskp/camera/orientation", arguments: [.float(30), .float(-10)]))
        XCTAssertEqual(model.cameraYawDegrees, 30, accuracy: 0.1)
        XCTAssertEqual(model.cameraPitchDegrees, -10, accuracy: 0.1)

        server.handleOSCMessage(OSCCodec.Message(address: "/simpleskp/style", arguments: [.string("clay")]))
        XCTAssertEqual(model.shadingStyle, .clay)

        server.handleOSCMessage(OSCCodec.Message(address: "/simpleskp/light/intensity", arguments: [.float(2.4)]))
        XCTAssertEqual(model.selectedPointLight?.intensity ?? 0, 2.4, accuracy: 0.01)
        XCTAssertEqual(model.lightingMode, .point)

        let specs = server.oscQueryParameters()
        XCTAssertTrue(specs.contains(where: { $0.path == "/simpleskp/camera/position" && $0.typeTag == "fff" }))
        XCTAssertTrue(specs.contains(where: { $0.path == "/simpleskp/camera/orientation" && $0.typeTag == "ff" }))
        XCTAssertTrue(specs.contains(where: { $0.path == "/simpleskp/camera/fov" && $0.typeTag == "f" }))
    }

    func testOSCCoalescerAndBatchedCurveStreamZeroLag() {
        let model = DocumentModel()
        model.present(ViewportScene(model: SyntheticModel.cube()), seconds: 0.1)
        let server = RemoteControlServer.shared
        server.overrideModel = model
        defer { server.overrideModel = nil }

        let coalescer = OSCIncomingCoalescer()

        // Simulate 200 multi-track curve frames (1,200 OSC messages) arriving on the background UDP thread before a frame drain
        for step in 1...200 {
            let f = Float(step)
            let burst: [OSCCodec.Message] = [
                OSCCodec.Message(address: "/simpleskp/camera/x", arguments: [.float(f * 0.1)]),
                OSCCodec.Message(address: "/simpleskp/camera/y", arguments: [.float(-f * 0.2)]),
                OSCCodec.Message(address: "/simpleskp/camera/z", arguments: [.float(1.0 + f * 0.01)]),
                OSCCodec.Message(address: "/simpleskp/camera/yaw", arguments: [.float(f * 0.25)]),
                OSCCodec.Message(address: "/simpleskp/camera/pitch", arguments: [.float(-15.0)]),
                OSCCodec.Message(address: "/simpleskp/camera/fov", arguments: [.float(40.0 + f * 0.1)]),
            ]
            let scheduleDelay = coalescer.enqueue(burst, now: 100.0)
            if step == 1 {
                XCTAssertNotNil(scheduleDelay, "first burst schedules a single main-thread drain")
            } else {
                XCTAssertNil(scheduleDelay, "subsequent bursts before drain are absorbed without queuing extra main-thread tasks")
            }
        }

        // Draining returns only the 6 latest parameter messages instead of 1,200 backlogged tasks
        let drained = coalescer.drain(now: 100.01)
        XCTAssertEqual(drained.count, 6, "1,200 continuous curve messages coalesce down to the 6 latest parameter values")

        server.handleOSCBatch(drained)
        XCTAssertEqual(model.cameraPosition.x, 20.0, accuracy: 0.01)
        XCTAssertEqual(model.cameraPosition.y, -40.0, accuracy: 0.01)
        XCTAssertEqual(model.cameraPosition.z, 3.0, accuracy: 0.01)
        XCTAssertEqual(model.cameraYawDegrees, 50.0, accuracy: 0.1)
        XCTAssertEqual(model.cameraPitchDegrees, -15.0, accuracy: 0.1)
        XCTAssertEqual(model.cameraFOV, 60.0, accuracy: 0.05)
        XCTAssertTrue(model.undoStack.isEmpty, "continuous remote OSC curve streams never pollute the user's Undo stack")

        // Verify vector superseding (`/camera/position` supersedes earlier `/camera/x` & `/camera/y`, then a later `/camera/z` overrides Z)
        _ = coalescer.enqueue([
            OSCCodec.Message(address: "/simpleskp/camera/x", arguments: [.float(99.0)]),
            OSCCodec.Message(address: "/simpleskp/camera/y", arguments: [.float(99.0)]),
            OSCCodec.Message(address: "/simpleskp/camera/position", arguments: [.float(4.0), .float(-6.0), .float(1.5)]),
            OSCCodec.Message(address: "/simpleskp/camera/z", arguments: [.float(2.25)]),
            OSCCodec.Message(address: "/simpleskp/camera/orbit", arguments: [.float(5.0), .float(2.0)]),
            OSCCodec.Message(address: "/simpleskp/camera/orbit", arguments: [.float(7.0), .float(-3.0)]),
        ], now: 101.0)
        let mixedBatch = coalescer.drain(now: 101.01)
        XCTAssertEqual(mixedBatch.count, 3, "position + subsequent z + summed orbit")
        server.handleOSCBatch(mixedBatch)
        XCTAssertEqual(model.cameraPosition.z, 2.25, accuracy: 0.25)
    }

    func testMCPServerToolsListAndRouting() throws {
        var capturedMethod = ""
        var capturedPath = ""
        let mcp = SimpleSKPMCPServer(transport: { method, path, _ in
            capturedMethod = method
            capturedPath = path
            let payload = #"{"ok":true,"camera":{"fovDegrees":45.0}}"#
            return APIResponse(status: 200, data: Data(payload.utf8), contentType: "application/json")
        })

        let initResp: String = try XCTUnwrap(mcp.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#))
        XCTAssertTrue(initResp.contains(#""name":"simpleskp""#), initResp)

        let listResp: String = try XCTUnwrap(mcp.handle(line: #"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}"#))
        for tool in ["simpleskp_state", "simpleskp_help", "simpleskp_open", "simpleskp_camera", "simpleskp_scene", "simpleskp_layers", "simpleskp_rendering", "simpleskp_snapshot"] {
            XCTAssertTrue(listResp.contains(tool), "missing tool \(tool)")
        }

        let camResp: String = try XCTUnwrap(mcp.handle(line: #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"simpleskp_camera","arguments":{"fov":45,"eyeHeight":1.7}}}"#))
        XCTAssertEqual(capturedMethod, "POST")
        XCTAssertEqual(capturedPath, "/v1/camera")
        XCTAssertTrue(camResp.contains("fovDegrees"), camResp)
    }

    func testSlowSceneTransitionAmbientLightAndVectorPDFOnDocumentModel() {
        let model = DocumentModel()
        model.present(ViewportScene(model: SyntheticModel.cube()), seconds: 0.1)

        // Normal scene transition (0.35 s) finishes within 0.5 s
        model.selectScene(1, slow: false)
        model.viewport.rig.step(dt: 0.5)
        XCTAssertFalse(model.viewport.rig.isMoving, "normal scene glide finished in 0.35 s")

        // Shift / slow scene transition (3.5 s = 10x slower) is still moving at 1.5 s and finishes at 3.6 s
        model.selectScene(0, slow: true)
        model.viewport.rig.step(dt: 1.5)
        XCTAssertTrue(model.viewport.rig.isMoving, "slow scene glide takes 3.5 s (10x slower)")
        model.viewport.rig.step(dt: 2.1)
        XCTAssertFalse(model.viewport.rig.isMoving, "slow scene glide completed after 3.5 s")

        // Ambient & sun intensity controls
        model.setAmbientIntensity(0.0)
        XCTAssertEqual(model.ambientIntensity, 0.0, accuracy: 1e-5)
        model.setSunIntensity(1.8)
        XCTAssertEqual(model.sunIntensity, 1.8, accuracy: 1e-5)

        // Vector PDF rendering from DocumentModel
        let pdfData = model.renderVectorPDF()
        XCTAssertNotNil(pdfData)
        XCTAssertEqual(String(decoding: (pdfData ?? Data()).prefix(5), as: UTF8.self), "%PDF-")
    }

    func testLayerGroupToggleAndSoloOnDocumentModel() throws {
        var skp = SyntheticModel.cube()
        skp.layers = [
            .init(name: "Layer0", isVisible: true),
            .init(name: "Mur-Jardin", isVisible: true),
            .init(name: "Mur-Cour", isVisible: true),
            .init(name: "Mur-Lointain", isVisible: false),
            .init(name: "Son-Face", isVisible: true),
            .init(name: "Son-Retours", isVisible: true),
        ]
        skp.layerGroups = SKPModel.buildLayerGroups(for: skp.layers)

        let model = DocumentModel()
        model.setModel(skp)

        let murGroup = try XCTUnwrap(skp.layerGroups.first { $0.name == "Mur" })
        XCTAssertEqual(murGroup.layerIndices, [1, 2, 3])
        XCTAssertEqual(model.visibleCount(in: murGroup), 2)
        XCTAssertTrue(model.isLayerGroupVisible(murGroup))
        XCTAssertTrue(model.isLayerGroupPartiallyVisible(murGroup))

        // Toggling a partially visible group turns all its layers off
        model.toggleLayerGroup(murGroup)
        XCTAssertEqual(model.visibleCount(in: murGroup), 0)
        XCTAssertFalse(model.isLayerGroupVisible(murGroup))

        // Toggling again turns all its layers on
        model.toggleLayerGroup(murGroup)
        XCTAssertEqual(model.visibleCount(in: murGroup), 3)
        XCTAssertFalse(model.isLayerGroupPartiallyVisible(murGroup))

        // Soloing the group hides all other layers
        model.soloLayerGroup(murGroup)
        XCTAssertEqual(model.layerVisible, [false, true, true, true, false, false])

        // Soloing again restores all layers
        model.soloLayerGroup(murGroup)
        XCTAssertEqual(model.layerVisible, [true, true, true, true, true, true])

        // Verify RemoteControlServer state dictionary serializes cleanly to JSON even when selectedScene & selectedPointLight are nil
        let stateDict = RemoteControlServer.shared.buildStateDictionary(for: model)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(stateDict))
        let jsonData = try JSONSerialization.data(withJSONObject: stateDict)
        XCTAssertGreaterThan(jsonData.count, 100)
    }

    func testSelectAndZoomToLayerAndAutoCADMode() {
        var skp = SyntheticModel.cube()
        skp.fileInfo = SKPFileInfo(
            url: URL(fileURLWithPath: "/tmp/theatre_plan.dwg"),
            fileSize: 1024,
            version: "AC1032",
            versionLabel: "AutoCAD 2018",
            thumbnailPNG: nil
        )
        let model = DocumentModel()
        model.showsEdges = false // simulate edges disabled before loading CAD
        let scene = ViewportScene(model: skp)
        model.present(scene, seconds: 0.1)

        // AutoCAD mode automatically enables edges and sets isCAD = true
        XCTAssertTrue(model.isCAD)
        XCTAssertTrue(model.showsEdges)
        XCTAssertTrue(scene.showsEdges)

        // Selecting a visible layer triggers the brightness pulse
        model.selectLayer(0)
        XCTAssertEqual(model.selectedLayerIndex, 0)
        XCTAssertEqual(scene.activePulseLayers, [0])

        // Hide layer 1 ("Décor" at X = 1.5..2.5), then double-click / zoomToLayer(1): it reveals it, pulses it, and glides to frame it
        model.toggleLayer(1)
        XCTAssertFalse(model.layerVisible[1])
        model.zoomToLayer(1, animated: true)
        XCTAssertTrue(model.layerVisible[1], "zoomToLayer reveals a hidden layer")
        XCTAssertEqual(model.selectedLayerIndex, 1)
        XCTAssertTrue(model.viewport.rig.isMoving, "camera glides to frame the layer")
        model.viewport.rig.step(dt: 1.0)
        XCTAssertFalse(model.viewport.rig.isMoving)
        let targetAfterZoom = model.viewport.cameraPose.target
        XCTAssertEqual(targetAfterZoom.x, 2.0, accuracy: 0.05)
        XCTAssertEqual(targetAfterZoom.y, 0.5, accuracy: 0.05)
        XCTAssertEqual(targetAfterZoom.z, 0.5, accuracy: 0.05)
        scene.cancelLayerPulse()

        // Hovering and clicking an object from the viewport updates hoveredLayerIndex, selects it in the hierarchy, and triggers scroll
        model.setHoveredLayer(1)
        XCTAssertEqual(model.hoveredLayerIndex, 1)
        XCTAssertEqual(model.hoveredLayerName, skp.layers[1].name)
        XCTAssertEqual(scene.hoveredLayers, [1])

        let prevScrollTrigger = model.scrollToLayerTrigger
        model.showSidebar = false
        model.selectLayerFromViewport(1)
        XCTAssertTrue(model.showSidebar, "clicking an object in the viewport opens the sidebar hierarchy")
        XCTAssertEqual(model.selectedLayerIndex, 1)
        XCTAssertEqual(model.scrollToLayerTrigger, prevScrollTrigger + 1)
        scene.cancelLayerPulse()
        model.setHoveredLayer(nil)
        XCTAssertNil(model.hoveredLayerIndex)
        XCTAssertTrue(scene.hoveredLayers.isEmpty)

        // Measurement tool (⌘D) workflow: toggle, snap start, shift-locked hover, click end, escape
        model.toggleMeasureTool()
        XCTAssertTrue(model.isMeasuring)
        XCTAssertTrue(model.viewport.isMeasuring)

        let snapA = MeasureSnap(position: SIMD3(0, 0, 0), kind: .vertex)
        model.handleMeasureClick(snapA, shiftLocked: false)
        XCTAssertEqual(model.measureStart, snapA)
        XCTAssertNil(model.measureEnd)

        // Hovering an edge with Shift held locks along the dominant axis (X = 5.0, Y = 0, Z = 0)
        let rawHover = MeasureSnap(position: SIMD3(5.0, 1.2, 0.3), kind: .edge)
        model.handleMeasureHover(rawHover, shiftLocked: true)
        XCTAssertEqual(model.activeMeasureEnd?.position, SIMD3(5.0, 0, 0))

        // Clicking a vertex finalizes the measurement (vertices ignore Shift axis lock so exact vertex-to-vertex works)
        let snapB = MeasureSnap(position: SIMD3(3.0, 4.0, 0.0), kind: .vertex)
        model.handleMeasureClick(snapB, shiftLocked: true)
        XCTAssertEqual(model.measureEnd, snapB)
        XCTAssertEqual(DocumentModel.formatDistance(simd_distance(snapA.position, snapB.position)), "5.000 m")
        XCTAssertTrue(scene.measureRoot.parent === scene.modelRoot, "measurement nodes live inside modelRoot for zero-lag camera sync")
        XCTAssertFalse(scene.measureRoot.isHidden)
        XCTAssertFalse(scene.measureRoot.childNodes.isEmpty)

        // First Escape clears the active points while keeping the tool active; second Escape exits the tool
        model.handleMeasureEscape()
        XCTAssertTrue(model.isMeasuring)
        XCTAssertNil(model.measureStart)
        XCTAssertNil(model.measureEnd)
        model.handleMeasureEscape()
        XCTAssertFalse(model.isMeasuring)
        XCTAssertTrue(scene.measureRoot.isHidden)

        // Pressing H in CAD mode hides the selected layer
        model.selectLayer(1)
        scene.cancelLayerPulse()
        XCTAssertTrue(model.layerVisible[1])
        model.hideSelectedLayer()
        XCTAssertFalse(model.layerVisible[1], "H hides the selected layer in CAD mode")
        model.toggleLayer(1)
        XCTAssertTrue(model.layerVisible[1])

        // Progressive didactic view construction on multi-layer CAD scene
        let deferredScene = ViewportScene(model: skp, deferInitialLayerBuild: true)
        model.present(deferredScene, seconds: 0.1, progressiveConstruction: true)
        XCTAssertNotNil(model.constructionProgress, "progressive construction starts with first batch")
        model.finishProgressiveConstruction()
        XCTAssertNil(model.constructionProgress)

        // SketchUp (.skp) models disable viewport hover highlight and click-to-select for clean visual readability
        let skpCube = SyntheticModel.cube()
        let skpModel = DocumentModel()
        let skpScene = ViewportScene(model: skpCube)
        skpModel.present(skpScene, seconds: 0.1)
        XCTAssertFalse(skpModel.isCAD)
        skpModel.setHoveredLayer(1)
        XCTAssertNil(skpModel.hoveredLayerIndex, "hover highlight is disabled on .skp models")
        XCTAssertTrue(skpScene.hoveredLayers.isEmpty)
        skpModel.selectLayerFromViewport(1)
        XCTAssertNil(skpModel.selectedLayerIndex, "viewport click-to-select is disabled on .skp models")

        // Hidden features (⌘⌥-clic on Adrien Mondot in About): toggles NSUserDefaults "hiddenFeatures",
        // unlocks VideoProjector tool (Optoma ZU920ST) and .sskp project serialization
        let previousHidden = Preferences.hiddenFeatures
        defer { Preferences.hiddenFeatures = previousHidden }
        Preferences.hiddenFeatures = true
        XCTAssertTrue(UserDefaults.standard.bool(forKey: "hiddenFeatures"))
        XCTAssertTrue(skpModel.hiddenFeaturesEnabled)

        skpModel.addVideoProjector(spec: .optomaZU920ST)
        XCTAssertEqual(skpModel.videoProjectors.count, 1)
        XCTAssertEqual(skpModel.videoProjectors.first?.specID, ProjectorSpec.optomaZU920ST.id)
        XCTAssertEqual(skpScene.videoProjectors.count, 1)

        if let sskp = skpModel.buildSSKPProject(relativeTo: URL(fileURLWithPath: "/tmp/test_scene.sskp")) {
            XCTAssertEqual(sskp.projectors.count, 1)
            XCTAssertEqual(sskp.projectors.first?.specID, ProjectorSpec.optomaZU920ST.id)
        } else {
            XCTFail("buildSSKPProject must succeed when a model is loaded")
        }
    }

    func testUndoRedoHundredLevels() {
        let model = DocumentModel()
        let scene = ViewportScene(model: SyntheticModel.cube())
        model.present(scene, seconds: 0.05)
        XCTAssertFalse(model.canUndo)
        XCTAssertFalse(model.canRedo)
        XCTAssertEqual(DocumentModel.maxUndoLevels, 100)

        // 1. Add a projector, adjust it, toggle a layer, then undo and redo each step
        model.addVideoProjector(spec: .optomaZU920ST)
        XCTAssertEqual(model.videoProjectors.count, 1)
        XCTAssertTrue(model.canUndo)

        model.updateSelectedVideoProjector { $0.lensShiftV = 0.40 }
        XCTAssertEqual(model.videoProjectors[0].lensShiftV, 0.40, accuracy: 1e-5)

        model.toggleLayer(0)
        XCTAssertFalse(model.layerVisible[0])

        model.undo() // undo toggleLayer(0)
        XCTAssertTrue(model.layerVisible[0])
        XCTAssertTrue(model.canRedo)

        model.undo() // undo lensShiftV = 0.40
        XCTAssertEqual(model.videoProjectors[0].lensShiftV, 0.0, accuracy: 1e-5)

        model.undo() // undo addVideoProjector
        XCTAssertEqual(model.videoProjectors.count, 0)
        XCTAssertFalse(model.canUndo)

        model.redo() // redo addVideoProjector
        XCTAssertEqual(model.videoProjectors.count, 1)
        model.redo() // redo lensShiftV = 0.40
        XCTAssertEqual(model.videoProjectors[0].lensShiftV, 0.40, accuracy: 1e-5)
        model.redo() // redo toggleLayer(0)
        XCTAssertFalse(model.layerVisible[0])
        XCTAssertFalse(model.canRedo)

        // 2. Push 115 distinct actions and verify the stack is capped at 100 levels
        model.clearUndoHistory()
        for step in 1...115 {
            model.recordUndoable("Step \(step)") {
                model.videoProjectors[0].rollDegrees = Float(step)
            }
        }
        XCTAssertEqual(model.undoStack.count, 100, "Undo stack must be capped at 100 levels")
        XCTAssertEqual(model.videoProjectors[0].rollDegrees, 115.0, accuracy: 1e-4)

        // Undo all 100 levels (from 115 down to 15)
        for _ in 0..<100 {
            model.undo()
        }
        XCTAssertFalse(model.canUndo)
        XCTAssertEqual(model.redoStack.count, 100)
        XCTAssertEqual(model.videoProjectors[0].rollDegrees, 15.0, accuracy: 1e-4)

        // Redo all 100 levels (from 15 back to 115)
        for _ in 0..<100 {
            model.redo()
        }
        XCTAssertFalse(model.canRedo)
        XCTAssertEqual(model.undoStack.count, 100)
        XCTAssertEqual(model.videoProjectors[0].rollDegrees, 115.0, accuracy: 1e-4)

        // 3. Consecutive discrete VP edits (step buttons / numeric entry) must NOT coalesce
        model.clearUndoHistory()
        model.updateSelectedVideoProjector(actionName: "Position X VP") { $0.position.x = 1.0 }
        model.updateSelectedVideoProjector(actionName: "Position X VP") { $0.position.x = 1.01 }
        model.updateSelectedVideoProjector(actionName: "Position X VP") { $0.position.x = 1.02 }
        XCTAssertEqual(model.undoStack.count, 3, "Each discrete VP step/edit must create its own undo entry")
        model.undo()
        XCTAssertEqual(model.videoProjectors[0].position.x, 1.01, accuracy: 1e-5)
        model.undo()
        XCTAssertEqual(model.videoProjectors[0].position.x, 1.00, accuracy: 1e-5)
        model.redo()
        XCTAssertEqual(model.videoProjectors[0].position.x, 1.01, accuracy: 1e-5)
    }

    func testVideoProjectorPositionCachingAndFrustumOnlyMode() {
        let model = DocumentModel()
        let scene = ViewportScene(model: SyntheticModel.cube())
        model.present(scene, seconds: 0.05)

        // Add two video projectors
        model.addVideoProjector(spec: .optomaZU920ST)
        model.addVideoProjector(spec: .optomaZU920ST)
        XCTAssertEqual(model.videoProjectors.count, 2)

        let initialRaycasts = scene.projectorRaycastCount
        let initialDepthPasses = scene.projectorDepthRenderPassCount
        let initialSlotRenders = scene.projectorDepthSlotRenderCount
        XCTAssertGreaterThan(initialRaycasts, 0, "Initial placement computes frustum and bounce raycasts")
        if initialDepthPasses > 0 {
            XCTAssertGreaterThanOrEqual(initialSlotRenders, 2)
        }

        // 1. Stationary edits (intensity, reverbIntensity, pattern, name, selection) must perform ZERO raycasts and ZERO depth passes
        model.updateSelectedVideoProjector(actionName: "Intensité VP") { $0.intensity = 1.75 }
        model.updateSelectedVideoProjector(actionName: "Réverb VP") { $0.reverbIntensity = 1.25 }
        model.updateSelectedVideoProjector(actionName: "Mire VP") { $0.pattern = .colorBars }
        model.updateSelectedVideoProjector(actionName: "Nom VP") { $0.name = "VP Face Jardin" }
        model.selectVideoProjector(0)
        model.selectVideoProjector(1)
        model.updateSelectedVideoProjector(actionName: "Frustum VP") { $0.showsFrustum = false }
        model.updateSelectedVideoProjector(actionName: "Frustum VP") { $0.showsFrustum = true }

        XCTAssertEqual(
            scene.projectorRaycastCount,
            initialRaycasts,
            "Stationary projector edits (intensity, reverb, pattern, name, selection, showsFrustum) must reuse cached raycasts (0 CPU raycasts)"
        )
        XCTAssertEqual(
            scene.projectorDepthRenderPassCount,
            initialDepthPasses,
            "Stationary projector edits must reuse cached shadow depth tiles (0 GPU depth passes)"
        )

        // 2. Moving ONLY projector #1 updates ONLY projector #1 (1 slot render, 1 projector's raycasts) while projector #0 stays cached
        let raycastsBeforeSingleMove = scene.projectorRaycastCount
        let slotsBeforeSingleMove = scene.projectorDepthSlotRenderCount
        model.updateSelectedVideoProjector(actionName: "Position X VP") { $0.position.x += 0.5 }
        let singleMoveRaycastDelta = scene.projectorRaycastCount - raycastsBeforeSingleMove
        XCTAssertEqual(
            singleMoveRaycastDelta,
            29, // 25 frustum raycasts (4 corners + 1 center + 20 perimeter) + 4 bounce quadrant raycasts for 1 projector only
            "Moving 1 projector out of 2 must only raycast the moved projector (29 rays instead of 74)"
        )
        if initialDepthPasses > 0 {
            XCTAssertEqual(
                scene.projectorDepthSlotRenderCount - slotsBeforeSingleMove,
                1,
                "Moving 1 projector out of 2 must only re-render 1 depth atlas slot instead of all slots"
            )
        }

        // 3. Enabling 'Frustum seul (réglage rapide)' bypasses shadow depth passes and bounce raycasts during placement
        let passesBeforeFrustumOnly = scene.projectorDepthRenderPassCount
        model.setProjectorsFrustumOnly(true)
        XCTAssertTrue(model.projectorsFrustumOnly)
        XCTAssertTrue(scene.projectorsFrustumOnly)
        XCTAssertEqual(
            scene.projectorDepthRenderPassCount,
            passesBeforeFrustumOnly,
            "Enabling frustum-only mode does not run any GPU depth pass"
        )

        let raycastsBeforeFastDrag = scene.projectorRaycastCount
        model.updateSelectedVideoProjector(actionName: "Position Y VP") { $0.position.y -= 0.4 }
        let fastDragRaycastDelta = scene.projectorRaycastCount - raycastsBeforeFastDrag
        XCTAssertEqual(
            fastDragRaycastDelta,
            25, // Only 25 wireframe frustum rays; 0 bounce raycasts and 0 GPU depth passes
            "In frustum-only mode, moving a projector skips bounce raycasts and GPU depth passes"
        )
        XCTAssertEqual(scene.projectorDepthRenderPassCount, passesBeforeFrustumOnly)

        // Turning off frustum-only mode restores full surface projection and updates only the moved slot
        model.setProjectorsFrustumOnly(false)
        XCTAssertFalse(model.projectorsFrustumOnly)
        if initialDepthPasses > 0 {
            XCTAssertEqual(scene.projectorDepthRenderPassCount, passesBeforeFrustumOnly + 1)
        }
    }

    func testSyphonViewportOutputForSimpleRecorder() throws {
        let keys = [Preferences.Key.syphonOutputEnabled, Preferences.Key.syphonOutputResolution]
        keys.forEach(UserDefaults.standard.removeObject(forKey:))
        defer { keys.forEach(UserDefaults.standard.removeObject(forKey:)) }

        let model = DocumentModel()
        model.viewport.syphonIsPrivateForTesting = true
        let scene = ViewportScene(model: SyntheticModel.cube())
        model.present(scene, seconds: 0.05)
        defer { model.stopSyphonOutput() }

        try XCTSkipUnless(model.isSyphonAvailable, "Syphon.framework not available on this machine")
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())

        // Enable 720p (1280x720) Syphon export and publish a frame
        model.setSyphonOutputResolution(.hd720p)
        XCTAssertTrue(model.syphonOutputEnabled)
        XCTAssertEqual(model.syphonOutputResolution, .hd720p)
        XCTAssertTrue(model.viewport.publishSyphonFrameNow(waitUntilDone: true))
        XCTAssertGreaterThanOrEqual(model.viewport.syphonPublishedFrameCount, 1)
        XCTAssertEqual(model.viewport.syphonLastPublishedSize.width, 1280)
        XCTAssertEqual(model.viewport.syphonLastPublishedSize.height, 720)

        let srvDesc = try XCTUnwrap(model.viewport.syphonServer?.serverDescription)
        let client = try XCTUnwrap(SSKPVideoSyphonClient(
            serverDescription: srvDesc,
            identifier: "syphon:simpleskp-test-out",
            device: device,
            onNewFrame: nil
        ))
        defer { client.stop() }

        // Move camera (as when driven by OSCScore) and publish frames while pumping the runloop so the client receives the IOSurface
        let deadline = Date(timeIntervalSinceNow: 1.0)
        var receivedTex: MTLTexture? = nil
        var step: Float = 0
        while Date() < deadline {
            step += 0.2
            model.setCameraPosition(SIMD3<Float>(2.0 + step, -4.0, 1.8))
            _ = model.viewport.publishSyphonFrameNow(waitUntilDone: true)
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
            if let tex = client.currentTexture(), tex.width == 1280, tex.height == 720 {
                receivedTex = tex
                break
            }
        }

        let tex = try XCTUnwrap(receivedTex, "Syphon client (SimpleRecorder) must receive 1280x720 frames from SimpleSKP")
        XCTAssertEqual(tex.width, 1280)
        XCTAssertEqual(tex.height, 720)

        // Verify OSC toggle for Syphon output
        let server = RemoteControlServer.shared
        server.overrideModel = model
        defer { server.overrideModel = nil }

        server.handleOSCMessage(OSCCodec.Message(address: "/simpleskp/syphon/resolution", arguments: [.string("1080p")]))
        XCTAssertEqual(model.syphonOutputResolution, .hd1080p)
        _ = model.viewport.publishSyphonFrameNow(waitUntilDone: true)
        XCTAssertEqual(model.viewport.syphonLastPublishedSize.width, 1920)
        XCTAssertEqual(model.viewport.syphonLastPublishedSize.height, 1080)

        // Test WUXGA 16:10 (1920x1200)
        server.handleOSCMessage(OSCCodec.Message(address: "/simpleskp/syphon/resolution", arguments: [.string("1920x1200")]))
        XCTAssertEqual(model.syphonOutputResolution, .wuxga1200)
        _ = model.viewport.publishSyphonFrameNow(waitUntilDone: true)
        XCTAssertEqual(model.viewport.syphonLastPublishedSize.width, 1920)
        XCTAssertEqual(model.viewport.syphonLastPublishedSize.height, 1200)

        // Test Vertical 9:16 (1080x1920)
        server.handleOSCMessage(OSCCodec.Message(address: "/simpleskp/syphon/resolution", arguments: [.string("9:16")]))
        XCTAssertEqual(model.syphonOutputResolution, .portrait1080x1920)
        _ = model.viewport.publishSyphonFrameNow(waitUntilDone: true)
        XCTAssertEqual(model.viewport.syphonLastPublishedSize.width, 1080)
        XCTAssertEqual(model.viewport.syphonLastPublishedSize.height, 1920)

        // Verify all preset pixel sizes and parser aliases
        XCTAssertEqual(SyphonOutputResolution.parse("1280x800"), .wxga800)
        XCTAssertEqual(SyphonOutputResolution.parse("wuxga"), .wuxga1200)
        XCTAssertEqual(SyphonOutputResolution.parse("2560x1440"), .qhd1440p)
        XCTAssertEqual(SyphonOutputResolution.parse("2560x1600"), .wqxga1600)
        XCTAssertEqual(SyphonOutputResolution.parse("3840x2160"), .uhd4k)
        XCTAssertEqual(SyphonOutputResolution.parse("3840x2400"), .wquxga2400)
        XCTAssertEqual(SyphonOutputResolution.parse("720x1280"), .portrait720x1280)
        XCTAssertEqual(SyphonOutputResolution.parse("1080x1920"), .portrait1080x1920)
        XCTAssertEqual(SyphonOutputResolution.parse("1200x1920"), .portrait1200x1920)
        XCTAssertEqual(SyphonOutputResolution.parse("2160x3840"), .portrait2160x3840)

        server.handleOSCMessage(OSCCodec.Message(address: "/simpleskp/syphon/enable", arguments: [.int(0)]))
        XCTAssertFalse(model.syphonOutputEnabled)
        XCTAssertNil(model.viewport.syphonServer)
    }

    func testFrameProfilerAndMarkdownExport() {
        let profiler = FrameProfiler.shared
        let prevEnabled = profiler.isEnabled
        defer {
            profiler.isEnabled = prevEnabled
            profiler.reset()
        }

        profiler.reset()
        profiler.isEnabled = true

        let baseTime: CFTimeInterval = 1_000.0
        for i in 0..<60 {
            let now = baseTime + Double(i) * (1.0 / 60.0)
            profiler.recordDuration(seconds: 0.00042, for: "render.scene")
            profiler.recordDuration(seconds: 0.00003, for: "osc.update")
            profiler.recordAsyncGPUDuration(seconds: 0.00195)
            profiler.frameEnd(totalSeconds: 0.00048, now: now)
        }

        // Rolling 1-second FPS at the end of the 60-frame burst (spanning 59/60 s < 1.0 s) is 60 fps
        let fpsAtEnd = profiler.framesInLastSecond(at: baseTime + 59.0 / 60.0)
        XCTAssertEqual(fpsAtEnd, 60)

        // 1.5 seconds later (idle), live rolling FPS drops to 0, while profilerDisplayFPS keeps the ~60.0 fps cadence
        XCTAssertEqual(profiler.framesInLastSecond(at: baseTime + 2.5), 0)
        XCTAssertEqual(profiler.profilerDisplayFPS(at: baseTime + 2.5), 60.0, accuracy: 1.0)

        let stats = profiler.copyStats()
        XCTAssertEqual(stats.first?.name, "frame.total", "frame.total must always be the first row")
        XCTAssertEqual(stats.first?.samples, 60)
        XCTAssertGreaterThan(stats.first?.p50Ms ?? 0, 0.4)

        let md = profiler.markdownTable(now: baseTime + 59.0 / 60.0)
        XCTAssertTrue(md.contains("| Zone | p50 ms | p95 ms | max ms | frames |"), md)
        XCTAssertTrue(md.contains("|---|---|---|---|---|"), md)
        XCTAssertTrue(md.contains("| frame.total |"), md)
        XCTAssertTrue(md.contains("| gpu.render |"), md)
        XCTAssertTrue(md.contains("| render.scene |"), md)
        XCTAssertTrue(md.contains("| osc.update |"), md)
        XCTAssertTrue(md.contains("60.0 fps"), md)

        // Verify FrameProfilerWindowController builds and refreshes cleanly
        let wc = FrameProfilerWindowController.shared
        wc.show()
        wc.refresh()
        XCTAssertTrue(wc.isVisible)
        wc.toggle()
        XCTAssertFalse(wc.isVisible)
    }

    func testRemoteControlStateJSONSafetySectionBookmarksTechSheetAnd12MCPTools() throws {
        let model = DocumentModel()
        model.present(ViewportScene(model: SyntheticModel.cube()), seconds: 0.1)

        // Add a projector aiming into empty sky so surfaceDistance is nil -> must serialize as NSNull, never crash JSONSerialization
        model.addVideoProjector(spec: .optomaZU920ST)
        model.updateSelectedVideoProjector { vp in
            vp.position = SIMD3<Float>(0, 0, 10)
            vp.target = SIMD3<Float>(0, 0, 20)
        }
        let state = RemoteControlServer.shared.buildStateDictionary(for: model)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(state))
        let stateData = try JSONSerialization.data(withJSONObject: state)
        XCTAssertGreaterThan(stateData.count, 100)

        // Section plane, bookmarks, heatmap, and tech sheet via DocumentModel & OSC
        let server = RemoteControlServer.shared
        server.overrideModel = model
        defer { server.overrideModel = nil }

        server.handleOSCMessage(OSCCodec.Message(address: "/simpleskp/section/enable", arguments: [.int(1)]))
        server.handleOSCMessage(OSCCodec.Message(address: "/simpleskp/section/axis", arguments: [.string("x")]))
        server.handleOSCMessage(OSCCodec.Message(address: "/simpleskp/section/position", arguments: [.float(0.4)]))
        XCTAssertTrue(model.sectionPlaneEnabled)
        XCTAssertEqual(model.sectionPlaneAxis, 0)
        XCTAssertEqual(model.sectionPlanePosition, 0.4, accuracy: 1e-4)

        server.handleOSCMessage(OSCCodec.Message(address: "/simpleskp/projectors/heatmap", arguments: [.int(1)]))
        XCTAssertTrue(model.projectorCoverageHeatmap)

        model.addCameraBookmark(name: "Salle Face")
        XCTAssertEqual(model.cameraBookmarks.count, 1)
        XCTAssertTrue(model.exportTechnicalSheetMarkdown().contains("Optoma"))
        XCTAssertTrue(model.exportTechnicalSheetCSV().contains("Optoma"))

        // Verify all 12 MCP tools are exposed and snapshot PDF writes raw binary without UTF-8 corruption
        var lastMethod = ""
        var lastPath = ""
        let fakePDF = Data("%PDF-1.4\n\u{00FF}\u{00FE}binary".utf8)
        let mcp = SimpleSKPMCPServer(transport: { method, path, _ in
            lastMethod = method
            lastPath = path
            if path == "/v1/pdf" {
                return APIResponse(status: 200, data: fakePDF, contentType: "application/pdf")
            }
            return APIResponse(status: 200, data: Data(#"{"ok":true}"#.utf8), contentType: "application/json")
        })
        let listResp = try XCTUnwrap(mcp.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}"#))
        for tool in [
            "simpleskp_state", "simpleskp_help", "simpleskp_open", "simpleskp_camera",
            "simpleskp_scene", "simpleskp_layers", "simpleskp_rendering", "simpleskp_snapshot",
            "simpleskp_projector", "simpleskp_millumin", "simpleskp_section", "simpleskp_techsheet"
        ] {
            XCTAssertTrue(listResp.contains(tool), "missing MCP tool \(tool)")
        }

        _ = mcp.handle(line: #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"simpleskp_projector","arguments":{"action":"add","spec":"optoma-zu920st"}}}"#)
        XCTAssertEqual(lastMethod, "POST")
        XCTAssertEqual(lastPath, "/v1/projector")

        _ = mcp.handle(line: #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"simpleskp_section","arguments":{"enabled":true,"axis":"z","position":1.2}}}"#)
        XCTAssertEqual(lastPath, "/v1/section")

        let pdfOut = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-test-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: pdfOut) }
        let snapResp = try XCTUnwrap(mcp.handle(line: "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"simpleskp_snapshot\",\"arguments\":{\"format\":\"pdf\",\"outputPath\":\"\(pdfOut.path)\"}}}"))
        XCTAssertEqual(lastPath, "/v1/pdf")
        XCTAssertTrue(snapResp.contains(pdfOut.path), snapResp)
        XCTAssertEqual(try Data(contentsOf: pdfOut), fakePDF)
    }

    func testOSCIncomingCoalescerBoundsDiscreteFloodAndCoalescesProjectorAndSectionCurves() {
        let coalescer = OSCIncomingCoalescer()

        // 1. Flood of 2,000 discrete messages must be capped to prevent unbounded memory growth
        var flood: [OSCCodec.Message] = []
        flood.reserveCapacity(2000)
        for i in 0..<2000 {
            flood.append(OSCCodec.Message(address: "/simpleskp/unknown/\(i)", arguments: [.int(Int32(i))]))
        }
        _ = coalescer.enqueue(flood, now: 100.0)
        let drainedFlood = coalescer.drain(now: 100.1)
        XCTAssertLessThanOrEqual(drainedFlood.count, 512, "Discrete OSC backlog must be bounded")
        XCTAssertEqual(drainedFlood.last?.int(at: 0), 1999, "Most recent discrete message must be retained")

        // 2. Continuous projector & section curves must coalesce latest-value-wins per parameter
        var curves: [OSCCodec.Message] = []
        for i in 1...50 {
            curves.append(OSCCodec.Message(address: "/simpleskp/projector/1/intensity", arguments: [.float(Float(i) / 50.0)]))
            curves.append(OSCCodec.Message(address: "/simpleskp/section/position", arguments: [.float(Float(i) * 0.1)]))
        }
        _ = coalescer.enqueue(curves, now: 101.0)
        let drainedCurves = coalescer.drain(now: 101.1)
        XCTAssertEqual(drainedCurves.count, 2, "Projector intensity and section position curves must coalesce to latest values")
        XCTAssertEqual(drainedCurves.first(where: { $0.address == "/simpleskp/projector/1/intensity" })?.float(at: 0) ?? 0, 1.0, accuracy: 1e-5)
        XCTAssertEqual(drainedCurves.first(where: { $0.address == "/simpleskp/section/position" })?.float(at: 0) ?? 0, 5.0, accuracy: 1e-5)
    }

    func testAxisGizmoProjectionMatchesCameraRigBasisAndPreferencesFallbackIsSafe() throws {
        // At yaw = 0, pitch = 0, CameraRig.Pose looks along +X with right = -Y and up = +Z.
        let axes = AxisGizmoView.projectedAxes(yaw: 0, pitch: 0)
        let axisX = try XCTUnwrap(axes.first(where: { $0.label == "X" }))
        let axisY = try XCTUnwrap(axes.first(where: { $0.label == "Y" }))
        let axisZ = try XCTUnwrap(axes.first(where: { $0.label == "Z" }))

        XCTAssertEqual(axisX.depth, 1.0, accuracy: 1e-5, "+X must point straight forward along view axis")
        XCTAssertEqual(axisX.sx, 0.0, accuracy: 1e-5)
        XCTAssertEqual(axisY.sx, -1.0, accuracy: 1e-5, "+Y must project to screen left (right = -Y)")
        XCTAssertEqual(axisZ.sy, -1.0, accuracy: 1e-5, "+Z must project upward on screen (negative screen Y)")

        // Unknown UserDefaults key must safely fall back to false without force-cast trap
        XCTAssertFalse(Preferences.bool("nonexistent_test_key_g102"))
    }
}
