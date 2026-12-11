// SpaceMouseController.swift — Contrôleur partagé SpaceNavigator / SpaceMouse sans pilote pour SimpleSKP (cie Adrien M)
// Architecture multi-documents (NSDocument) : un seul IOHIDManager et un seul filtre NSEvent pour tout le processus,
// routant les événements 6 axes et les boutons vers la ViewportView de la fenêtre clé active (hors NSText et feuille modale).

import AppKit
import CoreGraphics
import Foundation
import IOKit
import IOKit.hid
import QuartzCore
import SimpleSKPCore

public extension Notification.Name {
    static let spaceMouseStateChanged = Notification.Name("SimpleSKP.spaceMouseStateChanged")
}

/// Contrôleur macOS `IOHIDManager` partagé sans dépendance pour SpaceNavigator & SpaceMouse.
/// Inclut la neutralisation complète de l'émulation système PowerMate du noyau macOS (`IOHIDEventService`).
@MainActor
public final class SpaceMouseController {
    public static let shared = SpaceMouseController(enabled: false)

    private struct WeakViewport {
        weak var view: ViewportView?
    }

    private final class DeviceContext {
        weak var owner: SpaceMouseController?
        let device: IOHIDDevice
        let name: String
        let reportBuffer: UnsafeMutablePointer<UInt8>
        static let bufferSize = 64
        var decoder = SpaceMouseReportDecoder()

        init(owner: SpaceMouseController, device: IOHIDDevice, name: String) {
            self.owner = owner
            self.device = device
            self.name = name
            self.reportBuffer = .allocate(capacity: Self.bufferSize)
            self.reportBuffer.initialize(repeating: 0, count: Self.bufferSize)
        }

        deinit {
            reportBuffer.deallocate()
        }
    }

    public private(set) var isConnected: Bool = false
    public private(set) var deviceName: String? = nil
    /// Vrai tant que le capuchon est sollicité (avec une garde de `160 ms` couvrant `_multiAxis.timer` de macOS).
    public private(set) var isCapActive: Bool = false
    /// Vrai uniquement pendant que `SpaceMouseController` détient réellement `CGAssociateMouseAndMouseCursorPosition(0)`.
    public var isCursorDissociated: Bool { cursorDissociated }
    public private(set) var optionHeld: Bool = false

    public var mode: SpaceMouseMode = .orbit {
        didSet {
            guard mode != oldValue else { return }
            pruneViewports()
            for entry in registeredViewports {
                entry.view?.rig.spaceMouseMode = mode
            }
            NotificationCenter.default.post(name: .spaceMouseStateChanged, object: self)
        }
    }

    public var effectiveMode: SpaceMouseMode {
        guard optionHeld else { return mode }
        return mode == .orbit ? .cameraFly : .orbit
    }

    /// Callbacks optionnels supplémentaires (tests ou observateurs externes).
    public var onAxesChanged: ((SpaceMouseAxes, Bool, Bool) -> Void)?
    public var onLeftButtonPressed: (() -> Void)?
    public var onRightButtonPressed: (() -> Void)?
    public var onConnectionChanged: ((Bool, String?) -> Void)?

    private var registeredViewports: [WeakViewport] = []
    private var hidManager: IOHIDManager?
    private var devices: [UnsafeRawPointer: DeviceContext] = [:]
    private var resignObserver: NSObjectProtocol?
    private var resignKeyObserver: NSObjectProtocol?
    private var menuTrackingObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?
    private var eventMonitor: Any?
    private var capReleaseTimer: Timer?
    private var lastHIDReportTime: CFTimeInterval = 0
    private var lastRawDeflectionTime: CFTimeInterval = 0
    private var lastButtonEmulationTime: CFTimeInterval = 0
    private var lastStationaryCursorLocation: CGPoint? = nil
    private var cursorDissociated: Bool = false
    private var swallowingSyntheticClick: Bool = false

    public init(enabled: Bool = true) {
        guard enabled else { return }
        start()
    }

    deinit {
        capReleaseTimer?.invalidate()
        if let mon = eventMonitor { NSEvent.removeMonitor(mon) }
        if let obs = resignObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = resignKeyObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = menuTrackingObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = terminateObserver { NotificationCenter.default.removeObserver(obs) }
        for ctx in devices.values {
            IOHIDDeviceRegisterInputReportCallback(ctx.device, ctx.reportBuffer, 0, nil, nil)
        }
        if let manager = hidManager {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
    }

    // MARK: - Multi-Document Viewport Registration

    public func register(viewport: ViewportView) {
        pruneViewports()
        if !registeredViewports.contains(where: { $0.view === viewport }) {
            registeredViewports.append(WeakViewport(view: viewport))
        }
        viewport.rig.spaceMouseMode = mode
        start()
    }

    public func unregister(viewport: ViewportView) {
        viewport.resetSpaceMouseInput()
        registeredViewports.removeAll { $0.view == nil || $0.view === viewport }
    }

    private func pruneViewports() {
        registeredViewports.removeAll { $0.view == nil }
    }

    /// Retourne la `ViewportView` active recevant les commandes SpaceMouse :
    /// fenêtre clé (`isKeyWindow` ou popover enfant de la fenêtre clé), sans feuille modale attachée et hors édition texte (`NSText`).
    public func activeTargetViewport() -> ViewportView? {
        pruneViewports()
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
            return view
        }
        return nil
    }

    private var anyViewportHasCapturedCursor: Bool {
        for entry in registeredViewports {
            if let v = entry.view, v.cursorHides > 0 {
                return true
            }
        }
        return false
    }

    // MARK: - Lifecycle

    public func start() {
        guard hidManager == nil else { return }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))

        // Cible uniquement MultiAxisController (0x01/0x08) et les PIDs 3Dconnexion/Logitech :
        // ne cible jamais les claviers (0x06), donc aucune alerte TCC « Surveillance de l'entrée ».
        var criteria: [[String: Any]] = [
            [
                kIOHIDDeviceUsagePageKey as String: kHIDPage_GenericDesktop,
                kIOHIDDeviceUsageKey as String: kHIDUsage_GD_MultiAxisController,
            ],
            [
                kIOHIDVendorIDKey as String: SpaceMouseReportDecoder.connexionVendorID,
                kIOHIDDeviceUsagePageKey as String: kHIDPage_GenericDesktop,
                kIOHIDDeviceUsageKey as String: kHIDUsage_GD_Joystick,
            ],
        ]
        for pid in SpaceMouseReportDecoder.logitech3DMouseProductIDs {
            criteria.append([
                kIOHIDVendorIDKey as String: SpaceMouseReportDecoder.logitechVendorID,
                kIOHIDProductIDKey as String: pid,
            ])
        }

        IOHIDManagerSetDeviceMatchingMultiple(manager, criteria as CFArray)

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, device in
            guard let ctx else { return }
            let controller = Unmanaged<SpaceMouseController>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated {
                controller.handleDeviceMatched(device)
            }
        }, selfPtr)

        IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, device in
            guard let ctx else { return }
            let controller = Unmanaged<SpaceMouseController>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated {
                controller.handleDeviceRemoved(device)
            }
        }, selfPtr)

        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let openStatus = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if openStatus != kIOReturnSuccess {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            return
        }
        self.hidManager = manager
        installSystemEmulationFilter()

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.zeroAllDecoders()
            }
        }

        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.activeTargetViewport() == nil {
                    self.zeroAllDecoders()
                }
            }
        }

        menuTrackingObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.zeroAllDecoders()
            }
        }

        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.releaseSystemCursorCapture()
            }
        }
    }

    public func shutdown() {
        releaseSystemCursorCapture()
        if let mon = eventMonitor {
            NSEvent.removeMonitor(mon)
            eventMonitor = nil
        }
        if let obs = resignObserver {
            NotificationCenter.default.removeObserver(obs)
            resignObserver = nil
        }
        if let obs = resignKeyObserver {
            NotificationCenter.default.removeObserver(obs)
            resignKeyObserver = nil
        }
        if let obs = menuTrackingObserver {
            NotificationCenter.default.removeObserver(obs)
            menuTrackingObserver = nil
        }
        if let obs = terminateObserver {
            NotificationCenter.default.removeObserver(obs)
            terminateObserver = nil
        }
        for ctx in devices.values {
            IOHIDDeviceRegisterInputReportCallback(ctx.device, ctx.reportBuffer, 0, nil, nil)
        }
        devices.removeAll()
        if let manager = hidManager {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            hidManager = nil
        }
        resetAllViewportsSpaceMouseInput()
        if isConnected {
            isConnected = false
            deviceName = nil
            onAxesChanged?(.zero, false, false)
            onConnectionChanged?(false, nil)
            NotificationCenter.default.post(name: .spaceMouseStateChanged, object: self)
        }
    }

    // MARK: - PowerMate Emulation Neutralization

    /// Neutralise l'émulation système `IOHIDEventService::dispatchMultiAxisPointerEvent` de macOS DriverKit
    /// (héritée de la molette Griffin PowerMate) qui transforme sinon `rZ` en rafales `NSScrollWheel` à `125 Hz`,
    /// `x/y` en dérive du curseur 2D et `z > 0.75` / boutons en clics souris synthétiques.
    private func installSystemEmulationFilter() {
        guard eventMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [
            .mouseMoved,
            .scrollWheel,
            .leftMouseDown, .leftMouseDragged, .leftMouseUp,
            .rightMouseDown, .rightMouseDragged, .rightMouseUp,
            .flagsChanged,
        ]
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self else { return event }
            let swallow = MainActor.assumeIsolated {
                self.shouldSwallowSyntheticNSEvent(event)
            }
            return swallow ? nil : event
        }
    }

    /// Utilisé également en ceinture et bretelles par `ViewportView.scrollWheel(with:)`.
    public func shouldIgnoreDiscreteScrollWheel(_ event: NSEvent) -> Bool {
        guard isConnected, event.phase.isEmpty, event.momentumPhase.isEmpty else { return false }
        let now = CACurrentMediaTime()
        let freshHID = (now - lastHIDReportTime < 0.24)
        let recentCap = isCapActive
            || (now - lastRawDeflectionTime < 0.22)
            || (freshHID && devices.values.contains(where: { $0.decoder.needsCursorLock }))
        // PowerMate spikes only happen in proximity to SpaceMouse HID activity; never swallow fast normal mouse wheels at rest.
        let recentPowerMateSpike = (now - lastRawDeflectionTime < 0.45)
            && !event.hasPreciseScrollingDeltas
            && abs(event.scrollingDeltaY) > 6
        return recentCap || recentPowerMateSpike
    }

    private func shouldSwallowSyntheticNSEvent(_ event: NSEvent) -> Bool {
        if event.type == .flagsChanged {
            let newOption = event.modifierFlags.contains(.option)
            let newShift = event.modifierFlags.contains(.shift)
            let optionChanged = (optionHeld != newOption)
            if optionChanged {
                optionHeld = newOption
            }
            if isConnected {
                if let target = activeTargetViewport(), !target.rig.spaceMouseAxes.isZero {
                    target.applySpaceMouseInput(axes: target.rig.spaceMouseAxes, shift: newShift, option: newOption)
                }
                if optionChanged {
                    NotificationCenter.default.post(name: .spaceMouseStateChanged, object: self)
                }
            }
            return false
        }

        guard isConnected, NSApp == nil || NSApp.isActive else { return false }
        let now = CACurrentMediaTime()

        switch event.type {
        case .mouseMoved:
            // Fail-safe: if HID packets stopped arriving, immediately restore real mouse tracking.
            if cursorDissociated && (now - lastHIDReportTime >= 0.25) {
                releaseSystemCursorCapture()
            }
            let freshHID = (now - lastHIDReportTime < 0.22)
            let recentCap = isCapActive
                || (now - lastRawDeflectionTime < 0.16)
                || (freshHID && devices.values.contains(where: { $0.decoder.needsCursorLock }))
            if recentCap {
                return true
            }
            if let loc = CGEvent(source: nil)?.location {
                lastStationaryCursorLocation = loc
            }
            return false

        case .scrollWheel:
            // Les gestes Trackpad Apple et Magic Mouse portent toujours un `phase` ou `momentumPhase` non vide.
            if !event.phase.isEmpty || !event.momentumPhase.isEmpty {
                return false
            }
            return shouldIgnoreDiscreteScrollWheel(event)

        case .leftMouseDown, .rightMouseDown:
            if cursorDissociated && (now - lastHIDReportTime >= 0.20) {
                releaseSystemCursorCapture()
            }
            let freshHID = (now - lastHIDReportTime < 0.22)
            let buttonEmulated = (now - lastButtonEmulationTime < 0.18)
                || (freshHID && devices.values.contains(where: { $0.decoder.isEmulatingSystemMouseButton }))
            if buttonEmulated {
                swallowingSyntheticClick = true
                return true
            }
            swallowingSyntheticClick = false
            return false

        case .leftMouseDragged, .rightMouseDragged:
            if swallowingSyntheticClick && (now - lastButtonEmulationTime > 0.35) && !devices.values.contains(where: { $0.decoder.isEmulatingSystemMouseButton }) {
                swallowingSyntheticClick = false
            }
            return swallowingSyntheticClick

        case .leftMouseUp, .rightMouseUp:
            if swallowingSyntheticClick {
                swallowingSyntheticClick = false
                return true
            }
            return false

        default:
            return false
        }
    }

    private func updateCapActivityState() {
        let now = CACurrentMediaTime()
        let anyNeedsCursorLock = devices.values.contains(where: { $0.decoder.needsCursorLock })
        let anyButtonEmul = devices.values.contains(where: { $0.decoder.isEmulatingSystemMouseButton })

        if anyButtonEmul {
            lastButtonEmulationTime = now
        }
        if anyNeedsCursorLock {
            lastRawDeflectionTime = now
            if !isCapActive {
                isCapActive = true
            }
            if !cursorDissociated {
                cursorDissociated = true
                CGAssociateMouseAndMouseCursorPosition(0)
                if CGPreflightPostEventAccess(),
                   let anchor = lastStationaryCursorLocation,
                   let cur = CGEvent(source: nil)?.location {
                    let dx = cur.x - anchor.x
                    let dy = cur.y - anchor.y
                    let dist2 = dx * dx + dy * dy
                    if dist2 > 0.25 && dist2 < 2500.0 {
                        CGEventSource(stateID: .combinedSessionState)?.localEventsSuppressionInterval = 0.0
                        CGWarpMouseCursorPosition(anchor)
                    }
                } else if lastStationaryCursorLocation == nil {
                    lastStationaryCursorLocation = CGEvent(source: nil)?.location
                }
            }
            ensureCapReleaseTimer()
        } else if cursorDissociated || isCapActive {
            ensureCapReleaseTimer()
        }
    }

    private func ensureCapReleaseTimer() {
        guard capReleaseTimer == nil else { return }
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated {
                let now = CACurrentMediaTime()
                let idleSinceLock = now - self.lastRawDeflectionTime
                let idleSinceReport = now - self.lastHIDReportTime
                let stillLocked = self.devices.values.contains(where: { $0.decoder.needsCursorLock })
                let cameraMoving = self.devices.values.contains(where: { !$0.decoder.normalizedAxes.isZero })
                let targetMissing = (self.activeTargetViewport() == nil)
                let staleAtRest = !cameraMoving && idleSinceReport >= 0.20
                let hardStaleTimeout = idleSinceReport >= 0.60
                // Always release cursor capture when:
                // 1) no 3D viewport is active (sheet/menu/text field/background),
                // 2) cap returned below lock threshold for >= 160 ms,
                // 3) camera is stationary and no HID packet arrived for >= 200 ms (resting optical drift), OR
                // 4) no HID packet has arrived for >= 600 ms (dropped zero-packet / USB suspend failsafe).
                if targetMissing || (!stillLocked && idleSinceLock >= 0.16) || staleAtRest || hardStaleTimeout {
                    if staleAtRest || hardStaleTimeout {
                        for ctx in self.devices.values {
                            ctx.decoder.reset()
                        }
                        self.resetAllViewportsSpaceMouseInput()
                    }
                    self.releaseSystemCursorCapture()
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        capReleaseTimer = t
    }

    private func releaseSystemCursorCapture() {
        capReleaseTimer?.invalidate()
        capReleaseTimer = nil
        isCapActive = false
        swallowingSyntheticClick = false
        if cursorDissociated {
            cursorDissociated = false
            if !anyViewportHasCapturedCursor {
                CGAssociateMouseAndMouseCursorPosition(1)
            }
            lastStationaryCursorLocation = CGEvent(source: nil)?.location
        }
    }

    private func resetAllViewportsSpaceMouseInput() {
        pruneViewports()
        for entry in registeredViewports {
            entry.view?.resetSpaceMouseInput()
        }
    }

    private func zeroAllDecoders() {
        for ctx in devices.values {
            ctx.decoder.reset()
        }
        releaseSystemCursorCapture()
        optionHeld = false
        resetAllViewportsSpaceMouseInput()
        onAxesChanged?(.zero, false, false)
    }

    // MARK: - HID Callbacks

    private func handleDeviceMatched(_ device: IOHIDDevice) {
        let key = UnsafeRawPointer(Unmanaged.passUnretained(device).toOpaque())
        guard devices[key] == nil else { return }

        let prodName = (IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let label = (prodName?.isEmpty == false) ? prodName! : "SpaceNavigator"
        let ctx = DeviceContext(owner: self, device: device, name: label)
        devices[key] = ctx

        let ctxPtr = Unmanaged.passUnretained(ctx).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(
            device,
            ctx.reportBuffer,
            DeviceContext.bufferSize,
            { rawCtx, _, _, _, reportID, reportPtr, reportLength in
                guard let rawCtx, reportLength > 0 else { return }
                let devCtx = Unmanaged<DeviceContext>.fromOpaque(rawCtx).takeUnretainedValue()
                let bytes = Array(UnsafeBufferPointer(start: reportPtr, count: reportLength))
                MainActor.assumeIsolated {
                    devCtx.owner?.handleInputReport(context: devCtx, reportID: reportID, bytes: bytes)
                }
            },
            ctxPtr
        )

        refreshConnectionState()
    }

    private func handleDeviceRemoved(_ device: IOHIDDevice) {
        let key = UnsafeRawPointer(Unmanaged.passUnretained(device).toOpaque())
        if let ctx = devices.removeValue(forKey: key) {
            IOHIDDeviceRegisterInputReportCallback(ctx.device, ctx.reportBuffer, 0, nil, nil)
        }
        refreshConnectionState()
        if devices.isEmpty {
            releaseSystemCursorCapture()
            optionHeld = false
            resetAllViewportsSpaceMouseInput()
            onAxesChanged?(.zero, false, false)
        }
    }

    private func refreshConnectionState() {
        let connected = !devices.isEmpty
        let firstName = devices.values.first?.name
        if isConnected != connected || deviceName != firstName {
            isConnected = connected
            deviceName = firstName
            onConnectionChanged?(connected, firstName)
            NotificationCenter.default.post(name: .spaceMouseStateChanged, object: self)
        }
    }

    private func handleInputReport(context: DeviceContext, reportID: UInt32, bytes: [UInt8]) {
        guard NSApp == nil || NSApp.isActive else {
            context.decoder.reset()
            releaseSystemCursorCapture()
            return
        }
        let targetViewport = activeTargetViewport()
        // Never capture or dissociate the mouse cursor when no 3D viewport is active (sheets, menus, settings, text fields).
        guard targetViewport != nil || onAxesChanged != nil else {
            context.decoder.reset()
            releaseSystemCursorCapture()
            resetAllViewportsSpaceMouseInput()
            return
        }
        guard let event = context.decoder.decode(reportID: reportID, bytes: bytes) else { return }
        lastHIDReportTime = CACurrentMediaTime()
        updateCapActivityState()

        let cgFlags = CGEventSource.flagsState(.combinedSessionState)
        let shiftHeld = cgFlags.contains(.maskShift)
        let optHeld = cgFlags.contains(.maskAlternate)
        if optionHeld != optHeld {
            optionHeld = optHeld
            NotificationCenter.default.post(name: .spaceMouseStateChanged, object: self)
        }

        for entry in registeredViewports {
            if let v = entry.view, v !== targetViewport, !v.rig.spaceMouseAxes.isZero {
                v.resetSpaceMouseInput()
            }
        }

        switch event {
        case .motion(let axes):
            targetViewport?.applySpaceMouseInput(axes: axes, shift: shiftHeld, option: optHeld)
            onAxesChanged?(axes, shiftHeld, optHeld)

        case .buttons(let pressedMask, _):
            if (pressedMask & 0x01) != 0 {
                targetViewport?.handleSpaceMouseLeftButton()
                onLeftButtonPressed?()
            }
            if (pressedMask & 0x02) != 0 {
                targetViewport?.handleSpaceMouseRightButton()
                onRightButtonPressed?()
            }
        }
    }
}
