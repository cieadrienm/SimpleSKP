import AppKit
import SimpleSKPCore
import SimpleSKPViewport

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Created on the normal launch path only: its init schedules the daily update check.
    static var updater: SimpleUpdater?

    var documentController: DocumentController!
    private var snapshotRequest: (output: String, input: String?, view: String?, size: CGSize?)?
    private var selfTestRequested = false
    private var selfTestFile: String?
    private var cliMode: Bool { snapshotRequest != nil || selfTestRequested }

    func applicationWillFinishLaunching(_ notification: Notification) {
        Preferences.register()
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSApp.setActivationPolicy(.regular)
        // The first document controller made becomes `NSDocumentController.shared`.
        documentController = DocumentController()
        NSApp.mainMenu = MainMenu.build(delegate: self)
        NSWindow.allowsAutomaticWindowTabbing = false

        let args = Array(CommandLine.arguments.dropFirst())
        func operand(after index: Int) -> String? {
            index < args.count && !args[index].hasPrefix("-") ? args[index] : nil
        }
        let viewArg: String? = {
            guard let i = args.firstIndex(of: "--view"), i + 1 < args.count else { return nil }
            return args[i + 1]
        }()
        let sizeArg: CGSize? = {
            if let i = args.firstIndex(of: "--size"), i + 1 < args.count {
                let parts = args[i + 1].lowercased().split(separator: "x").compactMap { Double($0) }
                if parts.count == 2, parts[0] >= 640, parts[1] >= 480 {
                    return CGSize(width: parts[0], height: parts[1])
                }
            }
            let w = args.firstIndex(of: "--width").flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil }
            let h = args.firstIndex(of: "--height").flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil }
            if let w, let h, w >= 640, h >= 480 {
                return CGSize(width: w, height: h)
            }
            return nil
        }()
        if let index = args.firstIndex(of: "--snapshot") {
            snapshotRequest = (operand(after: index + 1) ?? "/tmp/simpleskp-snapshot.png", operand(after: index + 2), viewArg, sizeArg)
        } else if let index = args.firstIndex(of: "--self-test") {
            selfTestRequested = true
            selfTestFile = operand(after: index + 1)
        } else {
            // Leftovers of a crashed session; not in the CLI modes, whose models may still load textures from there.
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("SimpleSKP"))
            let updater = SimpleUpdater()
            updater.onRequestTerminate = { NSApp.terminate(nil) }
            Self.updater = updater
            RemoteControlServer.shared.start()
            SpaceMouseController.shared.start()
            DualShockController.shared.start()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if selfTestRequested { SelfTest.runAndExit(file: selfTestFile) }
        if let snapshotRequest { Snapshot.run(output: snapshotRequest.output, input: snapshotRequest.input, view: snapshotRequest.view, size: snapshotRequest.size) }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Never in the CLI modes: they must stay headless.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { !cliMode }

    /// A viewer has no untitled document: AppKit calls this only when nothing was opened or restored, so ask for a file.
    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        documentController.openDocument(nil)
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Finder opens and command-line paths (`swift run SimpleSKP salle.skp`); the CLI modes' operands are not documents.
    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        defer { sender.reply(toOpenOrPrint: .success) }
        guard !cliMode else { return }
        var skip = 0
        for name in filenames {
            if skip > 0 { skip -= 1; continue }
            if name == "--lang" { skip = 1; continue }
            if name.hasPrefix("--") { continue }
            if name.hasPrefix("-") { skip = 1; continue }   // `-key value`, read by UserDefaults
            documentController.openDocument(withContentsOf: URL(fileURLWithPath: name), display: true) { _, _, error in
                if let error { NSApp.presentError(error) }
            }
        }
    }

    // MARK: Menu actions

    @objc func showAbout(_ sender: Any?) { AboutWindowController.shared.show() }

    @objc func checkForUpdates(_ sender: Any?) {
        Self.updater?.checkForUpdates(silent: false)
        UpdateWindowController.shared.show()
    }

    @objc func showSettings(_ sender: Any?) { SettingsWindowController.shared.show() }
    @objc func showHelp(_ sender: Any?) { HelpWindowController.shared.show() }
    @objc func showShortcuts(_ sender: Any?) { ShortcutsWindowController.shared.show() }

    @objc func toggleFrameProfiler(_ sender: Any?) {
        FrameProfilerWindowController.shared.toggle()
    }

    @objc func copyFrameProfileMarkdown(_ sender: Any?) {
        FrameProfilerWindowController.shared.copyMarkdownToPasteboard()
        activeSKPDocument?.model.flash(L("Profil de frame copié (Markdown)", "Frame profile copied (Markdown)"))
    }

    @objc func resetFrameProfiler(_ sender: Any?) {
        FrameProfiler.shared.reset()
        if FrameProfilerWindowController.shared.isVisible {
            FrameProfilerWindowController.shared.refresh()
        }
        activeSKPDocument?.model.flash(L("Profileur de frame réinitialisé", "Frame profiler reset"))
    }

    private var activeSKPDocument: SKPDocument? {
        if let doc = NSApp.keyWindow?.windowController?.document as? SKPDocument { return doc }
        if let doc = NSApp.keyWindow?.parent?.windowController?.document as? SKPDocument { return doc }
        if let doc = NSApp.mainWindow?.windowController?.document as? SKPDocument { return doc }
        if let doc = documentController?.currentDocument as? SKPDocument { return doc }
        return documentController?.documents.compactMap({ $0 as? SKPDocument }).first
    }

    @objc func performUndo(_ sender: Any?) {
        activeSKPDocument?.performUndo(sender)
    }

    @objc func performRedo(_ sender: Any?) {
        activeSKPDocument?.performRedo(sender)
    }

    @objc func selectSpaceMouseMode(_ sender: NSMenuItem) {
        let mode: SpaceMouseMode = sender.tag == 1 ? .cameraFly : .orbit
        if let doc = activeSKPDocument {
            doc.model.setSpaceMouseMode(mode)
        } else {
            Preferences.spaceMouseMode = mode
        }
    }

    @objc func toggleSpaceMouseMode(_ sender: Any?) {
        let next: SpaceMouseMode = Preferences.spaceMouseMode == .orbit ? .cameraFly : .orbit
        if let doc = activeSKPDocument {
            doc.model.setSpaceMouseMode(next)
        } else {
            Preferences.spaceMouseMode = next
        }
    }

    @objc func selectDualShockLayer(_ sender: NSMenuItem) {
        let layer: DualShockControlLayer
        switch sender.tag {
        case 1: layer = .cameraFly
        case 2: layer = .scenicSculpt
        default: layer = .cameraOrbit
        }
        if let doc = activeSKPDocument {
            doc.model.setDualShockLayer(layer)
        } else {
            DualShockController.shared.setControlLayer(layer)
        }
    }

    @objc func cycleDualShockLayer(_ sender: Any?) {
        if let doc = activeSKPDocument {
            doc.model.cycleDualShockLayer()
        } else {
            DualShockController.shared.cycleControlLayer()
        }
    }

    @objc func selectDualShockSpeedGear(_ sender: NSMenuItem) {
        let gear = DualShockSpeedGear(rawValue: sender.tag) ?? .normal
        if let doc = activeSKPDocument {
            doc.model.setDualShockSpeedGear(gear)
        } else {
            Preferences.dualShockSpeedGear = gear
        }
    }

    @objc func toggleDualShockHUDHelp(_ sender: Any?) {
        if let doc = activeSKPDocument {
            doc.model.toggleDualShockHUDHelp()
        } else {
            DualShockController.shared.isHUDHelpVisible.toggle()
        }
    }

    @objc func toggleDualShockBackground(_ sender: Any?) {
        let next = !Preferences.dualShockAllowBackground
        if let doc = activeSKPDocument {
            doc.model.setDualShockAllowBackground(next)
        } else {
            Preferences.dualShockAllowBackground = next
        }
    }

    @objc func toggleDualShockDarkStageLED(_ sender: Any?) {
        let next = !Preferences.dualShockDarkStageLED
        if let doc = activeSKPDocument {
            doc.model.setDualShockDarkStageLED(next)
        } else {
            Preferences.dualShockDarkStageLED = next
        }
    }

    @objc func toggleDualShockHaptics(_ sender: Any?) {
        let next = !Preferences.dualShockHapticsEnabled
        if let doc = activeSKPDocument {
            doc.model.setDualShockHapticsEnabled(next)
        } else {
            Preferences.dualShockHapticsEnabled = next
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(performUndo(_:)):
            guard let doc = activeSKPDocument else { return false }
            item.title = doc.model.undoMenuTitle
            return doc.model.canUndo
        case #selector(performRedo(_:)):
            guard let doc = activeSKPDocument else { return false }
            item.title = doc.model.redoMenuTitle
            return doc.model.canRedo
        case #selector(selectSpaceMouseMode(_:)):
            let targetMode: SpaceMouseMode = item.tag == 1 ? .cameraFly : .orbit
            item.state = Preferences.spaceMouseMode == targetMode ? .on : .off
            return true
        case #selector(toggleSpaceMouseMode(_:)):
            return true
        case #selector(selectDualShockLayer(_:)):
            let targetLayer: DualShockControlLayer
            switch item.tag {
            case 1: targetLayer = .cameraFly
            case 2: targetLayer = .scenicSculpt
            default: targetLayer = .cameraOrbit
            }
            item.state = DualShockController.shared.activeLayer == targetLayer ? .on : .off
            return true
        case #selector(selectDualShockSpeedGear(_:)):
            let targetGear = DualShockSpeedGear(rawValue: item.tag) ?? .normal
            item.state = DualShockController.shared.speedGear == targetGear ? .on : .off
            return true
        case #selector(toggleDualShockHUDHelp(_:)):
            item.state = DualShockController.shared.isHUDHelpVisible ? .on : .off
            return true
        case #selector(toggleDualShockBackground(_:)):
            item.state = Preferences.dualShockAllowBackground ? .on : .off
            return true
        case #selector(toggleDualShockDarkStageLED(_:)):
            item.state = Preferences.dualShockDarkStageLED ? .on : .off
            return true
        case #selector(toggleDualShockHaptics(_:)):
            item.state = Preferences.dualShockHapticsEnabled ? .on : .off
            return true
        default:
            return true
        }
    }
}
