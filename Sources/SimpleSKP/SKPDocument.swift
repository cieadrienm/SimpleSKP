import AppKit
import os
import SimpleSKPCore
import SimpleSKPViewport
import SwiftUI

/// One `.skp`, read-only: the header is read by AppKit's open (milliseconds), the model loads in the
/// background once the window shows. Nothing is ever written.
@MainActor
final class SKPDocument: NSDocument {
    let model = DocumentModel()
    /// Read off the main thread by the reader's `isCancelled` (and by the tests).
    let cancelled = OSAllocatedUnfairLock(initialState: false)
    private var loadStarted = false

    override class var autosavesInPlace: Bool { false }
    override class var readableTypes: [String] {
        [
            DocumentController.skpType,
            DocumentController.dwgType,
            DocumentController.dxfType,
            DocumentController.daeType,
            DocumentController.objType,
            DocumentController.fbxType,
            DocumentController.glbType,
            DocumentController.gltfType,
            DocumentController.plyType,
            DocumentController.splatType,
            DocumentController.spzType,
            DocumentController.xyzType,
            DocumentController.ptsType,
            DocumentController.pcdType,
            DocumentController.sskpType,
        ]
    }
    override class var writableTypes: [String] { [] }
    override class func isNativeType(_ type: String) -> Bool { false }
    override var isDocumentEdited: Bool { model.sskpURL != nil && model.hasUnsavedSSKPChanges }

    override func read(from url: URL, ofType typeName: String) throws {
        let info = try SKPFileInfo.read(url)
        let project: SSKPProject? = url.pathExtension.lowercased() == "sskp"
            ? try SSKPProject.read(from: url)
            : nil
        // AppKit reads on the main thread: concurrent reading is off by default.
        MainActor.assumeIsolated {
            model.info = info
            model.onSSKPURLChanged = { [weak self] newURL in
                self?.fileURL = newURL
                self?.windowControllers.forEach { $0.synchronizeWindowTitleWithDocumentName() }
            }
            if let project {
                model.sskpURL = url
                model.pendingSSKPProject = project
                model.hasUnsavedSSKPChanges = false
            }
        }
    }

    override func makeWindowControllers() {
        addWindowController(ModelWindowController(document: self))
    }

    override func showWindows() {
        super.showWindows()
        startLoading()
    }

    /// Runs once per document, whatever calls `showWindows` again (restoration, Window menu).
    func startLoading() {
        guard !loadStarted, let url = fileURL else { return }
        loadStarted = true
        let model = self.model
        let cancelled = self.cancelled
        let start = Date()
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let skp = try SKPReader.load(url, progress: { progress in
                    DispatchQueue.main.async { if case .loading = model.state { model.state = .loading(progress) } }
                }, isCancelled: { cancelled.withLock { $0 } })
                if cancelled.withLock({ $0 }) {
                    Self.removeTextures(of: skp)
                    return
                }
                DispatchQueue.main.async {
                    if case .loading = model.state {
                        model.state = .loading(SKPReader.Progress(
                            phase: L("Assemblage de la géométrie GPU…", "Assembling GPU geometry…"),
                            faces: skp.stats.faces,
                            fraction: 0.94,
                            edges: skp.stats.edges,
                            blocks: skp.stats.definitions,
                            layers: skp.layers.count
                        ))
                    }
                }
                let useProgressive = skp.layers.filter(\.isVisible).count > 1
                let scene = ViewportScene(model: skp, deferInitialLayerBuild: useProgressive)
                DispatchQueue.main.async {
                    guard !cancelled.withLock({ $0 }) else { return Self.removeTextures(of: skp) }
                    RemoteControlServer.shared.attachFeedbackIfNeeded(to: model)
                    model.present(scene, seconds: Date().timeIntervalSince(start), progressiveConstruction: useProgressive)
                }
            } catch {
                DispatchQueue.main.async { model.fail(error) }
            }
        }
    }

    override func close() {
        cancelled.withLock { $0 = true }
        model.cancelProgressiveConstruction()
        model.stopSyphonOutput()
        model.stopDualShockSculpting()
        if let skp = model.skp { Self.removeTextures(of: skp) }
        super.close()
    }

    nonisolated private static func removeTextures(of model: SKPModel) {
        if let directory = model.textureDirectory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: Menu actions (reached through the responder chain)

    @objc func openInSketchUp(_ sender: Any?) { model.openInSketchUp() }
    @objc func revealInFinder(_ sender: Any?) { model.revealInFinder() }
    @objc func saveSSKP(_ sender: Any?) { model.saveSSKPProject() }
    @objc func saveSSKPAs(_ sender: Any?) { model.saveSSKPProjectAs() }
    @objc func performUndo(_ sender: Any?) { model.undo() }
    @objc func performRedo(_ sender: Any?) { model.redo() }
    @objc func copyImage(_ sender: Any?) { model.copyImage() }
    @objc func exportImage(_ sender: Any?) { model.exportImage() }
    @objc func exportVectorPDF(_ sender: Any?) { model.exportVectorPDF() }
    @objc func importMillumin(_ sender: Any?) { model.promptImportMillumin() }
    @objc func toggleSidebarPanel(_ sender: Any?) { model.toggleSidebar() }
    @objc func toggleProjectorInspectorPanel(_ sender: Any?) { model.toggleProjectorInspector() }
    @objc func toggleEdges(_ sender: Any?) { model.toggleEdges() }
    @objc func toggleGrid(_ sender: Any?) { model.toggleGrid() }
    @objc func togglePerspective(_ sender: Any?) { model.togglePerspective() }
    @objc func resetView(_ sender: Any?) { model.resetView() }
    @objc func zoomExtents(_ sender: Any?) { model.zoomExtents() }
    @objc func toggleShadows(_ sender: Any?) { model.toggleShadows() }
    @objc func toggleLightingMode(_ sender: Any?) { model.setLightingMode(model.lightingMode == .sun ? .point : .sun) }
    @objc func toggleAmbientOcclusion(_ sender: Any?) { model.toggleAmbientOcclusion() }
    @objc func hideSelectedLayer(_ sender: Any?) { model.hideSelectedLayer() }
    @objc func toggleMeasureTool(_ sender: Any?) { model.toggleMeasureTool() }
    @objc func toggleFreeFlight(_ sender: Any?) { model.toggleFreeFlight() }
    @objc func toggleSyphonOutput(_ sender: Any?) { model.toggleSyphonOutput() }
    @objc func previousScene(_ sender: Any?) { model.previousScene() }
    @objc func nextScene(_ sender: Any?) { model.nextScene() }
    @objc func previousSceneSlow(_ sender: Any?) { model.previousScene(slow: true) }
    @objc func nextSceneSlow(_ sender: Any?) { model.nextScene(slow: true) }

    @objc func selectShadingStyle(_ sender: NSMenuItem) {
        let styles = ShadingStyle.allCases
        guard styles.indices.contains(sender.tag) else { return }
        model.setShadingStyle(styles[sender.tag])
    }

    /// Camera menu: the item's tag indexes `MainMenu.cameraViews`.
    @objc func lookStandard(_ sender: NSMenuItem) {
        guard MainMenu.cameraViews.indices.contains(sender.tag) else { return }
        model.look(MainMenu.cameraViews[sender.tag].view)
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let isEditingText = windowControllers.first?.window?.firstResponder is NSText
        switch item.action {
        case #selector(openInSketchUp(_:)):
            item.isHidden = model.sketchUpApp == nil   // SketchUp is optional (D1)
            return !item.isHidden
        case #selector(saveSSKP(_:)), #selector(saveSSKPAs(_:)):
            item.isHidden = !model.showsHiddenFeaturesUI
            return !item.isHidden && model.isReady && model.underlyingModelURL != nil
        case #selector(importMillumin(_:)):
            return model.isReady
        case #selector(performUndo(_:)):
            item.title = model.undoMenuTitle
            return model.canUndo
        case #selector(performRedo(_:)):
            item.title = model.redoMenuTitle
            return model.canRedo
        case #selector(revealInFinder(_:)):
            return true
        case #selector(toggleSidebarPanel(_:)):
            item.state = model.showSidebar ? .on : .off
            return model.skp != nil
        case #selector(toggleProjectorInspectorPanel(_:)):
            item.state = model.showProjectorInspector ? .on : .off
            return model.isReady
        case #selector(toggleEdges(_:)):
            item.state = model.showsEdges ? .on : .off
            return model.isReady
        case #selector(toggleGrid(_:)):
            item.state = model.showsGrid ? .on : .off
            return model.isReady
        case #selector(togglePerspective(_:)):
            item.state = model.isPerspective ? .on : .off
            return model.isReady
        case #selector(toggleShadows(_:)):
            item.state = model.shadowsEnabled ? .on : .off
            return model.isReady
        case #selector(toggleLightingMode(_:)):
            item.state = model.lightingMode == .point ? .on : .off
            return model.isReady
        case #selector(toggleAmbientOcclusion(_:)):
            item.state = model.ambientOcclusionEnabled ? .on : .off
            return model.isReady
        case #selector(toggleMeasureTool(_:)):
            item.state = model.isMeasuring ? .on : .off
            return model.isReady
        case #selector(toggleFreeFlight(_:)):
            item.state = model.isFreeFlying ? .on : .off
            return model.isReady
        case #selector(toggleSyphonOutput(_:)):
            item.state = model.syphonOutputEnabled ? .on : .off
            return model.isReady && model.isSyphonAvailable
        case #selector(selectShadingStyle(_:)):
            let styles = ShadingStyle.allCases
            if styles.indices.contains(item.tag) {
                item.state = model.shadingStyle == styles[item.tag] ? .on : .off
            }
            return model.isReady
        case #selector(previousScene(_:)), #selector(nextScene(_:)), #selector(previousSceneSlow(_:)), #selector(nextSceneSlow(_:)):
            return model.isReady && !(model.skp?.scenes.isEmpty ?? true)
        case #selector(hideSelectedLayer(_:)):
            return model.isReady && model.isCAD && !isEditingText && !model.isFreeFlying
                && (model.selectedLayerIndex != nil || model.selectedLayerGroupID != nil || model.hoveredLayerIndex != nil)
        case #selector(resetView(_:)), #selector(zoomExtents(_:)):
            let hasSheet = windowControllers.first?.window?.attachedSheet != nil
            return model.isReady && !isEditingText && !model.isFreeFlying && !hasSheet
        case #selector(copyImage(_:)), #selector(exportImage(_:)), #selector(exportVectorPDF(_:)), #selector(lookStandard(_:)):
            return model.isReady
        default:
            return super.validateMenuItem(item)
        }
    }
}

/// One window per model, no tabs.
final class ModelWindowController: NSWindowController {
    init(document: SKPDocument) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1380, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.minSize = NSSize(width: 760, height: 480)
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Theme.background
        window.tabbingMode = .disallowed
        window.contentView = NSHostingView(rootView: ContentView(model: document.model))
        window.center()
        super.init(window: window)
        shouldCascadeWindows = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}
