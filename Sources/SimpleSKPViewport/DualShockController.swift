// DualShockController.swift — Pilote natif macOS PS4 DualShock 4 & PS5 DualSense pour SimpleSKP (cie Adrien M)
// Architecture multi-documents (NSDocument) : un seul observateur GameController + CoreHaptics partagé pour tout le processus,
// routant les sticks C², les gâchettes analogiques, le pavé tactile capacitif 1/2 doigts, le gyroscope sur embrayage PS
// et les boutons vers la ViewportView active (avec support optionnel arrière-plan Millumin / OSCScore).
// Zéro framework tiers, Bluetooth + USB, neutralisation des gestes système PS/Share, barre LED RGB & 0 % CPU au repos.

import AppKit
import CoreHaptics
import Foundation
@preconcurrency import GameController
import QuartzCore
import SimpleSKPCore
import simd

public extension Notification.Name {
    static let dualShockStateChanged = Notification.Name("SimpleSKP.dualShockStateChanged")
}

@MainActor
public final class DualShockController {
    public static let shared = DualShockController(defaultCameraLayer: .cameraOrbit, enabled: false)

    private struct WeakViewport {
        weak var view: ViewportView?
    }

    public private(set) var isConnected: Bool = false
    public private(set) var deviceName: String? = nil
    public private(set) var batteryLevel: Float? = nil
    public private(set) var speedGear: DualShockSpeedGear = .normal
    public private(set) var modeSwitcher: DualShockModeSwitcher
    public private(set) var analogState: DualShockAnalogState = .zero

    /// Affiche ou masque la fiche mémo HUD manette dans le viewport actif (bouton `Options` ou menu).
    public var isHUDHelpVisible: Bool = false {
        didSet {
            guard isHUDHelpVisible != oldValue else { return }
            NotificationCenter.default.post(name: .dualShockStateChanged, object: self)
        }
    }

    /// Autorise le pilotage même lorsque l'application est en arrière-plan (ex. Millumin au premier plan en répétition).
    public var allowBackgroundEvents: Bool = false {
        didSet {
            guard allowBackgroundEvents != oldValue else { return }
            GCController.shouldMonitorBackgroundEvents = allowBackgroundEvents
            if !allowBackgroundEvents && !(NSApp?.isActive ?? true) {
                zeroTransientInputs()
            }
            NotificationCenter.default.post(name: .dualShockStateChanged, object: self)
        }
    }

    /// Active les micro-crans haptiques lors des changements de mode, d'allure ou de scène/projecteur.
    public var hapticsEnabled: Bool = true {
        didSet {
            guard hapticsEnabled != oldValue else { return }
            NotificationCenter.default.post(name: .dualShockStateChanged, object: self)
        }
    }

    /// Mode Régie Noire : éteint complètement la barre LED RGB de la manette en spectacle.
    public var darkStageLED: Bool = false {
        didSet {
            guard darkStageLED != oldValue else { return }
            lastSentLED = SIMD3<Float>(-1, -1, -1)
            updateLightbar()
            NotificationCenter.default.post(name: .dualShockStateChanged, object: self)
        }
    }

    public var activeLayer: DualShockControlLayer {
        modeSwitcher.activeLayer
    }

    /// Callbacks optionnels supplémentaires (tests unitaires ou observateurs externes).
    public var onAnalogStateChanged: ((DualShockAnalogState, DualShockControlLayer, DualShockSpeedGear) -> Void)?
    public var onTouchpadOneFingerDelta: ((SIMD2<Float>, DualShockControlLayer) -> Void)?
    public var onTouchpadTwoFingerDeltaY: ((Float, DualShockControlLayer) -> Void)?
    public var onAction: ((DualShockAction, DualShockControlLayer) -> Void)?
    public var onModeOrGearChanged: ((DualShockControlLayer, DualShockSpeedGear) -> Void)?
    public var onConnectionChanged: ((Bool, String?) -> Void)?

    private var registeredViewports: [WeakViewport] = []
    private weak var lastFocusedViewport: ViewportView?
    private weak var activeController: GCController?
    private var hapticEngine: CHHapticEngine?
    private var touchpadTracker = DualShockTouchpadTracker()
    private var connectObserver: NSObjectProtocol?
    private var disconnectObserver: NSObjectProtocol?
    private var currentObserver: NSObjectProtocol?
    private var resignObserver: NSObjectProtocol?
    private var becomeActiveObserver: NSObjectProtocol?
    private var keyWindowObserver: NSObjectProtocol?
    private var lastSentLED: SIMD3<Float> = SIMD3<Float>(-1, -1, -1)
    private var gyroBaselineDeg: SIMD2<Float>? = nil

    // Détection de fronts montants sur les boutons
    private var prevL1 = false
    private var prevR1 = false
    private var prevL3 = false
    private var prevR3 = false
    private var prevCross = false
    private var prevCircle = false
    private var prevSquare = false
    private var prevTriangle = false
    private var prevTouchClick = false
    private var prevShare = false
    private var prevOptions = false
    private var prevPS = false
    private var prevDpadLeft = false
    private var prevDpadRight = false
    private var prevDpadUp = false
    private var prevDpadDown = false

    public init(defaultCameraLayer: DualShockControlLayer = .cameraOrbit, enabled: Bool = true) {
        self.modeSwitcher = DualShockModeSwitcher(defaultCameraLayer: defaultCameraLayer)
        guard enabled else { return }
        start()
    }

    deinit {
        if let obs = connectObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = disconnectObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = currentObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = resignObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = becomeActiveObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = keyWindowObserver { NotificationCenter.default.removeObserver(obs) }
        hapticEngine?.stop(completionHandler: nil)
    }

    // MARK: - Multi-Document Viewport Registration

    public func register(viewport: ViewportView) {
        pruneViewports()
        if !registeredViewports.contains(where: { $0.view === viewport }) {
            registeredViewports.append(WeakViewport(view: viewport))
        }
        if lastFocusedViewport == nil || viewport.window?.isKeyWindow == true {
            lastFocusedViewport = viewport
        }
        viewport.rig.dualShockLayer = modeSwitcher.activeLayer
        viewport.rig.dualShockSpeedGear = speedGear
    }

    public func unregister(viewport: ViewportView) {
        viewport.resetDualShockInput()
        if lastFocusedViewport === viewport {
            lastFocusedViewport = nil
        }
        registeredViewports.removeAll { $0.view == nil || $0.view === viewport }
    }

    private func pruneViewports() {
        registeredViewports.removeAll { $0.view == nil }
    }

    /// Retourne la `ViewportView` active recevant les commandes manette PS4/PS5 :
    /// - Lorsque `SimpleSKP` est au premier plan : fenêtre clé (`isKeyWindow` ou popover enfant), sans feuille modale et hors édition texte (`NSText`).
    /// - Lorsque `allowBackgroundEvents` est actif et que `SimpleSKP` est en arrière-plan (ex. Millumin au premier plan) :
    ///   cible la dernière `ViewportView` focalisée ou la fenêtre principale visible sans feuille modale.
    public func activeTargetViewport() -> ViewportView? {
        pruneViewports()
        let appIsActive = (NSApp == nil) || (NSApp?.isActive == true)

        if appIsActive {
            if NSApp?.keyWindow?.firstResponder is NSText {
                return nil
            }
            for entry in registeredViewports {
                guard let view = entry.view, let window = view.window else { continue }
                let isKeyOrChildKey = window.isKeyWindow
                    || (window.childWindows?.contains(where: { $0.isKeyWindow }) == true)
                guard isKeyOrChildKey else { continue }
                guard window.attachedSheet == nil else { continue }
                guard !(window.firstResponder is NSText) else { continue }
                lastFocusedViewport = view
                return view
            }
            return nil
        }

        guard allowBackgroundEvents else { return nil }
        if let last = lastFocusedViewport,
           let window = last.window,
           window.isVisible,
           window.attachedSheet == nil {
            return last
        }
        if let mainWin = NSApp?.mainWindow {
            for entry in registeredViewports {
                if let view = entry.view, view.window === mainWin, mainWin.attachedSheet == nil {
                    lastFocusedViewport = view
                    return view
                }
            }
        }
        for entry in registeredViewports {
            if let view = entry.view, let window = view.window, window.isVisible, window.attachedSheet == nil {
                lastFocusedViewport = view
                return view
            }
        }
        return nil
    }

    private func resetOtherViewports(keeping target: ViewportView?) {
        pruneViewports()
        for entry in registeredViewports {
            if let v = entry.view, v !== target {
                v.resetDualShockInput()
            }
        }
    }

    // MARK: - Lifecycle

    public func start() {
        guard connectObserver == nil else { return }
        GCController.shouldMonitorBackgroundEvents = allowBackgroundEvents

        connectObserver = NotificationCenter.default.addObserver(
            forName: .GCControllerDidConnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshControllers()
            }
        }

        disconnectObserver = NotificationCenter.default.addObserver(
            forName: .GCControllerDidDisconnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshControllers()
            }
        }

        currentObserver = NotificationCenter.default.addObserver(
            forName: .GCControllerDidBecomeCurrent,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshControllers()
            }
        }

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.allowBackgroundEvents else { return }
                self.zeroTransientInputs()
            }
        }

        becomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.lastSentLED = SIMD3<Float>(-1, -1, -1)
                self?.updateLightbar()
            }
        }

        keyWindowObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let win = note.object as? NSWindow else { return }
                for entry in self.registeredViewports {
                    if let view = entry.view, view.window === win {
                        self.lastFocusedViewport = view
                        break
                    }
                }
            }
        }

        GCController.startWirelessControllerDiscovery(completionHandler: nil)
        refreshControllers()
    }

    public func shutdown() {
        zeroTransientInputs()
        if let obs = connectObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = disconnectObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = currentObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = resignObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = becomeActiveObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = keyWindowObserver { NotificationCenter.default.removeObserver(obs) }
        connectObserver = nil
        disconnectObserver = nil
        currentObserver = nil
        resignObserver = nil
        becomeActiveObserver = nil
        keyWindowObserver = nil
        GCController.stopWirelessControllerDiscovery()
        if let prev = activeController {
            teardownController(prev)
        }
        hapticEngine?.stop(completionHandler: nil)
        hapticEngine = nil
        activeController = nil
        if isConnected {
            isConnected = false
            deviceName = nil
            batteryLevel = nil
            onConnectionChanged?(false, nil)
            NotificationCenter.default.post(name: .dualShockStateChanged, object: self)
        }
    }

    // MARK: - Mode & Speed Controls

    public func setControlLayer(_ layer: DualShockControlLayer, playHaptic: Bool = true) {
        guard modeSwitcher.activeLayer != layer else { return }
        modeSwitcher.setLayer(layer)
        updateLightbar()
        if playHaptic {
            playDetentHaptic(intensity: 0.55, sharpness: 0.65)
        }
        propagateLayerAndGearToTarget()
        onModeOrGearChanged?(modeSwitcher.activeLayer, speedGear)
        NotificationCenter.default.post(name: .dualShockStateChanged, object: self)
    }

    public func cycleControlLayer() {
        switch modeSwitcher.activeLayer {
        case .cameraOrbit: setControlLayer(.cameraFly)
        case .cameraFly: setControlLayer(.scenicSculpt)
        case .scenicSculpt: setControlLayer(.cameraOrbit)
        }
    }

    public func setSpeedGear(_ gear: DualShockSpeedGear, playHaptic: Bool = true) {
        guard speedGear != gear else { return }
        speedGear = gear
        updateLightbar()
        if playHaptic {
            let sharp: Float = (speedGear == .fast) ? 0.85 : ((speedGear == .normal) ? 0.55 : 0.25)
            playDetentHaptic(intensity: 0.48, sharpness: sharp)
        }
        propagateLayerAndGearToTarget()
        onModeOrGearChanged?(modeSwitcher.activeLayer, speedGear)
        NotificationCenter.default.post(name: .dualShockStateChanged, object: self)
    }

    public func cycleSpeedGear() {
        setSpeedGear(speedGear.next, playHaptic: true)
    }

    private func propagateLayerAndGearToTarget() {
        pruneViewports()
        let target = activeTargetViewport()
        for entry in registeredViewports {
            guard let view = entry.view else { continue }
            if view === target {
                view.applyDualShockInput(
                    analog: analogState,
                    layer: modeSwitcher.activeLayer,
                    speedGear: speedGear
                )
            } else {
                view.rig.dualShockLayer = modeSwitcher.activeLayer
                view.rig.dualShockSpeedGear = speedGear
                view.resetDualShockInput()
            }
        }
    }

    /// Joue une impulsion haptique discrète lors des changements de couche, d'allure ou de scène/projecteur.
    public func playDetentHaptic(intensity: Float = 0.45, sharpness: Float = 0.55) {
        guard hapticsEnabled, isConnected else { return }
        if hapticEngine == nil {
            createAndStartHapticEngine()
        }
        guard let engine = hapticEngine else { return }
        let event = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: min(max(intensity, 0.05), 1.0)),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: min(max(sharpness, 0.05), 1.0)),
            ],
            relativeTime: 0
        )
        guard let pattern = try? CHHapticPattern(events: [event], parameters: []) else { return }
        do {
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            // Engine may have been stopped by macOS sleep or Bluetooth reconnect: recreate and retry once.
            createAndStartHapticEngine()
            if let retryEngine = hapticEngine,
               let retryPlayer = try? retryEngine.makePlayer(with: pattern) {
                try? retryPlayer.start(atTime: CHHapticTimeImmediate)
            }
        }
    }

    private func createAndStartHapticEngine() {
        hapticEngine?.stop(completionHandler: nil)
        hapticEngine = nil
        guard let haptics = activeController?.haptics,
              let engine = haptics.createEngine(withLocality: .default) else { return }
        engine.stoppedHandler = { [weak self] _ in
            Task { @MainActor in
                self?.hapticEngine = nil
            }
        }
        engine.resetHandler = { [weak self] in
            Task { @MainActor in
                try? self?.hapticEngine?.start()
            }
        }
        if (try? engine.start()) != nil {
            hapticEngine = engine
        }
    }

    // MARK: - Connexion & Configuration Matérielle

    private var shouldAcceptInput: Bool {
        allowBackgroundEvents || NSApp == nil || NSApp.isActive
    }

    private func refreshControllers() {
        let controllers = GCController.controllers()
        // Privilégie une manette PlayStation (DualShock 4 / DualSense) si plusieurs contrôleurs sont présents
        let preferred = controllers.first(where: {
            $0.physicalInputProfile is GCDualShockGamepad || $0.physicalInputProfile is GCDualSenseGamepad
        }) ?? controllers.first(where: { $0.extendedGamepad != nil })

        if let preferred {
            if activeController !== preferred {
                if let prev = activeController {
                    teardownController(prev)
                }
                activeController = preferred
                hapticEngine?.stop(completionHandler: nil)
                hapticEngine = nil
                configureController(preferred)
            }
            let name = preferred.vendorName ?? "DualShock 4"
            let newBat = preferred.battery?.batteryLevel
            let changed = !isConnected || deviceName != name || batteryLevel != newBat
            let connChanged = !isConnected || deviceName != name
            isConnected = true
            deviceName = name
            batteryLevel = newBat
            lastSentLED = SIMD3<Float>(-1, -1, -1)
            updateLightbar()
            if connChanged {
                onConnectionChanged?(true, name)
            }
            if changed {
                NotificationCenter.default.post(name: .dualShockStateChanged, object: self)
            }
        } else {
            if let prev = activeController {
                teardownController(prev)
            }
            activeController = nil
            hapticEngine?.stop(completionHandler: nil)
            hapticEngine = nil
            zeroTransientInputs()
            if isConnected {
                isConnected = false
                deviceName = nil
                batteryLevel = nil
                onConnectionChanged?(false, nil)
                NotificationCenter.default.post(name: .dualShockStateChanged, object: self)
            }
        }
    }

    private func configureController(_ controller: GCController) {
        controller.handlerQueue = .main

        if let pad = controller.extendedGamepad {
            // Neutralise l'ouverture de Launchpad / Jeux macOS sur PS et la capture vidéo système sur Share
            pad.buttonHome?.preferredSystemGestureState = .disabled
            pad.buttonOptions?.preferredSystemGestureState = .disabled
            pad.buttonMenu.preferredSystemGestureState = .disabled
            for elem in controller.physicalInputProfile.allButtons {
                elem.preferredSystemGestureState = .disabled
            }

            pad.valueChangedHandler = { [weak self, weak controller] gamepad, _ in
                MainActor.assumeIsolated {
                    guard let self, let controller, self.activeController === controller else { return }
                    self.pollGamepadState(controller: controller, gamepad: gamepad)
                }
            }

            pad.buttonHome?.pressedChangedHandler = { [weak self, weak controller] _, _, pressed in
                MainActor.assumeIsolated {
                    guard let self, let controller, self.activeController === controller else { return }
                    self.handleGyroClutchChanged(controller: controller, pressed: pressed)
                }
            }
        }

        if let ds4 = controller.physicalInputProfile as? GCDualShockGamepad {
            installTouchpadHandlers(
                controller: controller,
                touchButton: ds4.touchpadButton,
                primary: ds4.touchpadPrimary,
                secondary: ds4.touchpadSecondary
            )
        } else if let ds5 = controller.physicalInputProfile as? GCDualSenseGamepad {
            installTouchpadHandlers(
                controller: controller,
                touchButton: ds5.touchpadButton,
                primary: ds5.touchpadPrimary,
                secondary: ds5.touchpadSecondary
            )
        }

        if let motion = controller.motion {
            if motion.sensorsRequireManualActivation {
                motion.sensorsActive = false
            }
            motion.valueChangedHandler = { [weak self, weak controller] m in
                MainActor.assumeIsolated {
                    guard let self, let controller, self.activeController === controller else { return }
                    guard self.shouldAcceptInput, self.analogState.isGyroClutchHeld else { return }
                    let r = m.rotationRate
                    let rate = SIMD3<Float>(Float(r.x), Float(r.y), Float(r.z))
                    let g = m.gravity
                    let curAngles = DualShockSignalShaper.gravityAnglesDegrees(
                        SIMD3<Float>(Float(g.x), Float(g.y), Float(g.z))
                    )
                    if self.gyroBaselineDeg == nil {
                        self.gyroBaselineDeg = curAngles
                    }
                    let tiltDelta = curAngles - (self.gyroBaselineDeg ?? curAngles)
                    if simd_distance_squared(rate, self.analogState.gyroRate) > 1e-5
                        || simd_distance_squared(tiltDelta, self.analogState.gyroTiltDeltaDeg) > 1e-3 {
                        self.analogState.gyroRate = rate
                        self.analogState.gyroTiltDeltaDeg = tiltDelta
                        self.dispatchAnalogState()
                    }
                }
            }
        }
    }

    private func installTouchpadHandlers(
        controller: GCController,
        touchButton: GCControllerButtonInput,
        primary: GCControllerDirectionPad,
        secondary: GCControllerDirectionPad
    ) {
        touchButton.preferredSystemGestureState = .disabled
        touchButton.pressedChangedHandler = { [weak self, weak controller] _, _, pressed in
            MainActor.assumeIsolated {
                guard let self, let controller, self.activeController === controller else { return }
                guard self.shouldAcceptInput else {
                    self.prevTouchClick = false
                    return
                }
                if pressed && !self.prevTouchClick {
                    self.playDetentHaptic(intensity: 0.50, sharpness: 0.70)
                    self.dispatchAction(.touchpadClick)
                }
                self.prevTouchClick = pressed
            }
        }

        primary.valueChangedHandler = { [weak self] _, _, _ in
            MainActor.assumeIsolated {
                self?.pollActiveTouchpad()
            }
        }
        secondary.valueChangedHandler = { [weak self] _, _, _ in
            MainActor.assumeIsolated {
                self?.pollActiveTouchpad()
            }
        }
    }

    private func pollActiveTouchpad() {
        guard shouldAcceptInput, let controller = activeController else {
            touchpadTracker.reset()
            return
        }
        let primary: GCControllerDirectionPad
        let secondary: GCControllerDirectionPad
        if let ds4 = controller.physicalInputProfile as? GCDualShockGamepad {
            primary = ds4.touchpadPrimary
            secondary = ds4.touchpadSecondary
        } else if let ds5 = controller.physicalInputProfile as? GCDualSenseGamepad {
            primary = ds5.touchpadPrimary
            secondary = ds5.touchpadSecondary
        } else {
            return
        }
        let ev = touchpadTracker.update(
            primaryX: primary.xAxis.value,
            primaryY: primary.yAxis.value,
            secondaryX: secondary.xAxis.value,
            secondaryY: secondary.yAxis.value,
            timestamp: CACurrentMediaTime()
        )
        let layer = modeSwitcher.activeLayer
        switch ev {
        case .none:
            break
        case .oneFingerDelta(let delta):
            activeTargetViewport()?.handleDualShockTouchpadOneFinger(delta: delta, layer: layer, speedGear: speedGear)
            onTouchpadOneFingerDelta?(delta, layer)
        case .twoFingerDeltaY(let dy):
            activeTargetViewport()?.handleDualShockTouchpadTwoFingerY(deltaY: dy, layer: layer, speedGear: speedGear)
            onTouchpadTwoFingerDeltaY?(dy, layer)
        }
    }

    private func handleGyroClutchChanged(controller: GCController, pressed: Bool) {
        guard shouldAcceptInput else {
            setGyroActive(controller: controller, active: false)
            prevPS = false
            return
        }
        if pressed != prevPS {
            prevPS = pressed
            setGyroActive(controller: controller, active: pressed)
            if pressed {
                playDetentHaptic(intensity: 0.35, sharpness: 0.40)
            }
            dispatchAnalogState()
        }
    }

    private func setGyroActive(controller: GCController, active: Bool) {
        analogState.isGyroClutchHeld = active
        if !active {
            analogState.gyroRate = .zero
            analogState.gyroTiltDeltaDeg = .zero
            gyroBaselineDeg = nil
        } else if let m = controller.motion {
            let g = m.gravity
            gyroBaselineDeg = DualShockSignalShaper.gravityAnglesDegrees(
                SIMD3<Float>(Float(g.x), Float(g.y), Float(g.z))
            )
        }
        if let motion = controller.motion, motion.sensorsRequireManualActivation {
            motion.sensorsActive = active
        }
    }

    private func pollGamepadState(controller: GCController, gamepad: GCExtendedGamepad) {
        guard shouldAcceptInput else {
            zeroTransientInputs()
            return
        }

        let newBat = controller.battery?.batteryLevel
        if newBat != batteryLevel {
            batteryLevel = newBat
            NotificationCenter.default.post(name: .dualShockStateChanged, object: self)
        }
        let now = CACurrentMediaTime()

        // 1. Changements de mode & d'allure (L3, R3, Share)
        let l3 = gamepad.leftThumbstickButton?.isPressed ?? false
        if l3 && !prevL3 {
            cycleSpeedGear()
        }
        prevL3 = l3

        let r3 = gamepad.rightThumbstickButton?.isPressed ?? false
        if r3 && !prevR3 {
            _ = modeSwitcher.toggleCameraModeR3()
            updateLightbar()
            playDetentHaptic(intensity: 0.55, sharpness: 0.65)
            propagateLayerAndGearToTarget()
            onModeOrGearChanged?(modeSwitcher.activeLayer, speedGear)
            NotificationCenter.default.post(name: .dualShockStateChanged, object: self)
        }
        prevR3 = r3

        // Note Apple SDK : sur DualShock 4 / DualSense, `buttonOptions` = bouton physique `SHARE` / `CREATE`,
        // tandis que `buttonMenu` = bouton physique `OPTIONS` !
        let sharePressed = gamepad.buttonOptions?.isPressed ?? false
        if sharePressed != prevShare {
            prevShare = sharePressed
            let previousLayer = modeSwitcher.activeLayer
            let nextLayer = sharePressed
                ? modeSwitcher.handleSharePressed(at: now)
                : modeSwitcher.handleShareReleased(at: now)
            if nextLayer != previousLayer {
                updateLightbar()
                playDetentHaptic(intensity: 0.60, sharpness: nextLayer == .scenicSculpt ? 0.75 : 0.45)
                propagateLayerAndGearToTarget()
                onModeOrGearChanged?(nextLayer, speedGear)
                NotificationCenter.default.post(name: .dualShockStateChanged, object: self)
            }
        }

        let optionsPressed = gamepad.buttonMenu.isPressed
        if optionsPressed && !prevOptions {
            isHUDHelpVisible.toggle()
            playDetentHaptic(intensity: 0.35, sharpness: 0.50)
            onAction?(.toggleHUDHelp, modeSwitcher.activeLayer)
        }
        prevOptions = optionsPressed

        // 2. Boutons d'action discrets (L1/R1, Symboles, D-Pad fronts montants)
        let l1 = gamepad.leftShoulder.isPressed
        if l1 && !prevL1 {
            playDetentHaptic(intensity: 0.38, sharpness: 0.55)
            dispatchAction(.previousPresetOrScene)
        }
        prevL1 = l1

        let r1 = gamepad.rightShoulder.isPressed
        if r1 && !prevR1 {
            playDetentHaptic(intensity: 0.38, sharpness: 0.55)
            dispatchAction(.nextPresetOrScene)
        }
        prevR1 = r1

        let cross = gamepad.buttonA.isPressed
        if cross && !prevCross {
            playDetentHaptic(intensity: 0.32, sharpness: 0.50)
            dispatchAction(.buttonSouthCross)
        }
        prevCross = cross

        let circle = gamepad.buttonB.isPressed
        if circle && !prevCircle {
            playDetentHaptic(intensity: 0.32, sharpness: 0.50)
            dispatchAction(.buttonEastCircle)
        }
        prevCircle = circle

        let square = gamepad.buttonX.isPressed
        if square && !prevSquare {
            playDetentHaptic(intensity: 0.32, sharpness: 0.50)
            dispatchAction(.buttonWestSquare)
        }
        prevSquare = square

        let triangle = gamepad.buttonY.isPressed
        if triangle && !prevTriangle {
            playDetentHaptic(intensity: 0.32, sharpness: 0.50)
            dispatchAction(.buttonNorthTriangle)
        }
        prevTriangle = triangle

        let dLeft = gamepad.dpad.left.isPressed
        if dLeft && !prevDpadLeft {
            playDetentHaptic(intensity: 0.30, sharpness: 0.55)
            dispatchAction(.dpadLeftTap)
        }
        prevDpadLeft = dLeft

        let dRight = gamepad.dpad.right.isPressed
        if dRight && !prevDpadRight {
            playDetentHaptic(intensity: 0.30, sharpness: 0.55)
            dispatchAction(.dpadRightTap)
        }
        prevDpadRight = dRight

        let dUp = gamepad.dpad.up.isPressed
        if dUp && !prevDpadUp { dispatchAction(.dpadUpTap) }
        prevDpadUp = dUp

        let dDown = gamepad.dpad.down.isPressed
        if dDown && !prevDpadDown { dispatchAction(.dpadDownTap) }
        prevDpadDown = dDown

        // 3. Axes analogiques continus mis en forme
        let nextAnalog = DualShockAnalogState(
            leftStick: DualShockSignalShaper.shapeStick(
                x: gamepad.leftThumbstick.xAxis.value,
                y: gamepad.leftThumbstick.yAxis.value
            ),
            rightStick: DualShockSignalShaper.shapeStick(
                x: gamepad.rightThumbstick.xAxis.value,
                y: gamepad.rightThumbstick.yAxis.value
            ),
            leftTrigger: DualShockSignalShaper.shapeTrigger(gamepad.leftTrigger.value),
            rightTrigger: DualShockSignalShaper.shapeTrigger(gamepad.rightTrigger.value),
            dpad: SIMD2<Float>(gamepad.dpad.xAxis.value, gamepad.dpad.yAxis.value),
            gyroRate: analogState.gyroRate,
            gyroTiltDeltaDeg: analogState.gyroTiltDeltaDeg,
            isGyroClutchHeld: analogState.isGyroClutchHeld
        )

        if nextAnalog != analogState {
            analogState = nextAnalog
            dispatchAnalogState()
        }
    }

    private func dispatchAnalogState() {
        let target = activeTargetViewport()
        resetOtherViewports(keeping: target)
        target?.applyDualShockInput(
            analog: analogState,
            layer: modeSwitcher.activeLayer,
            speedGear: speedGear
        )
        onAnalogStateChanged?(analogState, modeSwitcher.activeLayer, speedGear)
    }

    private func dispatchAction(_ action: DualShockAction) {
        let layer = modeSwitcher.activeLayer
        activeTargetViewport()?.handleDualShockAction(action, layer: layer)
        onAction?(action, layer)
    }

    private func teardownController(_ controller: GCController) {
        controller.extendedGamepad?.valueChangedHandler = nil
        controller.extendedGamepad?.buttonHome?.pressedChangedHandler = nil
        if let ds4 = controller.physicalInputProfile as? GCDualShockGamepad {
            ds4.touchpadButton.pressedChangedHandler = nil
            ds4.touchpadPrimary.valueChangedHandler = nil
            ds4.touchpadSecondary.valueChangedHandler = nil
        } else if let ds5 = controller.physicalInputProfile as? GCDualSenseGamepad {
            ds5.touchpadButton.pressedChangedHandler = nil
            ds5.touchpadPrimary.valueChangedHandler = nil
            ds5.touchpadSecondary.valueChangedHandler = nil
        }
        if let motion = controller.motion {
            motion.valueChangedHandler = nil
            if motion.sensorsRequireManualActivation {
                motion.sensorsActive = false
            }
        }
    }

    private func zeroTransientInputs() {
        touchpadTracker.reset()
        modeSwitcher.cancelPendingShareHold()
        prevL1 = false; prevR1 = false; prevL3 = false; prevR3 = false
        prevCross = false; prevCircle = false; prevSquare = false; prevTriangle = false
        prevTouchClick = false; prevShare = false; prevOptions = false; prevPS = false
        prevDpadLeft = false; prevDpadRight = false; prevDpadUp = false; prevDpadDown = false

        if let ctrl = activeController {
            setGyroActive(controller: ctrl, active: false)
        }
        let hadAnalog = !analogState.isZero
        analogState = .zero
        resetOtherViewports(keeping: nil)
        if hadAnalog {
            onAnalogStateChanged?(.zero, modeSwitcher.activeLayer, speedGear)
        }
    }

    /// Met à jour la barre lumineuse LED RGB à intensité studio douce (~22 %, ou éteinte en Mode Régie Noire).
    public func updateLightbar() {
        guard let light = activeController?.light else { return }
        let target: SIMD3<Float>
        if darkStageLED {
            target = .zero
        } else if let bat = activeController?.battery,
                  bat.batteryState == .discharging,
                  bat.batteryLevel > 0,
                  bat.batteryLevel < 0.10 {
            target = SIMD3<Float>(0.28, 0.03, 0.03)
        } else {
            let g = speedGear.lightGain
            switch modeSwitcher.activeLayer {
            case .cameraOrbit:
                target = SIMD3<Float>(min(0.26 * g, 0.45), min(0.15 * g, 0.28), min(0.03 * g, 0.08))
            case .cameraFly:
                target = SIMD3<Float>(min(0.03 * g, 0.08), min(0.20 * g, 0.34), min(0.25 * g, 0.42))
            case .scenicSculpt:
                target = SIMD3<Float>(min(0.19 * g, 0.34), min(0.06 * g, 0.14), min(0.26 * g, 0.44))
            }
        }
        guard simd_distance_squared(target, lastSentLED) > 1e-5 else { return }
        lastSentLED = target
        light.color = GCColor(red: target.x, green: target.y, blue: target.z)
    }
}
