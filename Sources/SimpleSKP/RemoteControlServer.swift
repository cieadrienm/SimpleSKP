import AppKit
import Darwin
import Foundation
import simd
import SimpleSKPCore
import SimpleSKPViewport

/// Thread-safe value box for bridging async `@MainActor` HTTP handlers back to BSD socket threads.
final class LockBox<T>: @unchecked Sendable {
    private var value: T
    private let lock = NSLock()
    init(_ value: T) { self.value = value }
    func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ newValue: T) { lock.lock(); value = newValue; lock.unlock() }
}

/// Thread-safe coalescing buffer for incoming UDP OSC messages.
/// Absorbs high-frequency curve streams on the background UDP receive thread using *latest-value-wins* per continuous
/// parameter address while preserving discrete cues, ensuring at most one main-thread wakeup per display frame (<= 120 Hz)
/// and zero backlog lag behind `OSCScore`'s playhead.
final class OSCIncomingCoalescer: @unchecked Sendable {
    private struct Entry {
        var key: String?
        var message: OSCCodec.Message
    }

    private let lock = NSLock()
    private var entries: [Entry] = []
    private var isDrainScheduled = false
    private var lastDrainTime: CFAbsoluteTime = 0
    /// Minimum interval between main-thread batch drains (120 Hz ProMotion frame budget).
    static let minDrainInterval: CFAbsoluteTime = 1.0 / 120.0
    /// Hard upper bound on queued entries to prevent unbounded memory growth under 24h stage OSC floods.
    static let maxEntries = 512

    /// Enqueues a burst of decoded OSC messages from the background UDP thread.
    /// Returns the delay (in seconds, `0` for immediate) if the caller should schedule a main-thread drain,
    /// or `nil` if a drain is already scheduled.
    func enqueue(_ messages: [OSCCodec.Message], now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) -> CFAbsoluteTime? {
        guard !messages.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }

        for msg in messages {
            appendOrCoalesceLocked(msg)
        }

        guard !isDrainScheduled else { return nil }
        isDrainScheduled = true
        let elapsed = now - lastDrainTime
        if elapsed >= Self.minDrainInterval {
            return 0
        }
        return Self.minDrainInterval - elapsed
    }

    /// Atomically drains all coalesced messages for single-pass execution on `@MainActor`.
    func drain(now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) -> [OSCCodec.Message] {
        lock.lock()
        defer { lock.unlock() }
        isDrainScheduled = false
        lastDrainTime = now
        guard !entries.isEmpty else { return [] }
        let out = entries.map(\.message)
        entries.removeAll(keepingCapacity: true)
        return out
    }

    private func appendOrCoalesceLocked(_ message: OSCCodec.Message) {
        let classification = Self.classify(address: message.address)
        switch classification {
        case .discrete:
            entries.append(Entry(key: nil, message: message))
            if entries.count > Self.maxEntries {
                if let oldestDiscrete = entries.firstIndex(where: { $0.key == nil }) {
                    entries.remove(at: oldestDiscrete)
                } else {
                    entries.removeFirst()
                }
            }

        case .orbitDelta:
            let dYaw = message.float(at: 0) ?? 0
            let dPitch = message.float(at: 1) ?? 0
            if let idx = entries.firstIndex(where: { $0.key == "camera/orbit" }) {
                let prevYaw = entries[idx].message.float(at: 0) ?? 0
                let prevPitch = entries[idx].message.float(at: 1) ?? 0
                let merged = OSCCodec.Message(
                    address: message.address,
                    arguments: [.float(prevYaw + dYaw), .float(prevPitch + dPitch)]
                )
                entries.remove(at: idx)
                entries.append(Entry(key: "camera/orbit", message: merged))
            } else {
                entries.append(Entry(key: "camera/orbit", message: message))
            }

        case .continuous(let key, let supersededKeys):
            if !supersededKeys.isEmpty {
                entries.removeAll { entry in
                    guard let k = entry.key else { return false }
                    return k == key || supersededKeys.contains(k)
                }
            } else if let idx = entries.firstIndex(where: { $0.key == key }) {
                entries.remove(at: idx)
            }
            entries.append(Entry(key: key, message: message))
        }
    }

    private enum Classification {
        case discrete
        case orbitDelta
        case continuous(key: String, supersedes: Set<String>)
    }

    private static func classify(address: String) -> Classification {
        let rawParts = address
            .lowercased()
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        guard !rawParts.isEmpty else { return .discrete }
        let route = rawParts.first == "simpleskp" ? Array(rawParts.dropFirst()) : rawParts
        guard let head = route.first else { return .discrete }

        switch head {
        case "camera":
            let sub = route.count > 1 ? route[1] : "position"
            switch sub {
            case "position", "pos":
                return .continuous(key: "camera/position", supersedes: ["camera/x", "camera/y", "camera/z"])
            case "x":
                return .continuous(key: "camera/x", supersedes: [])
            case "y":
                return .continuous(key: "camera/y", supersedes: [])
            case "z":
                return .continuous(key: "camera/z", supersedes: [])
            case "target":
                return .continuous(key: "camera/target", supersedes: [])
            case "lookat":
                return .continuous(
                    key: "camera/lookat",
                    supersedes: ["camera/position", "camera/x", "camera/y", "camera/z", "camera/target", "camera/orientation", "camera/yaw", "camera/pitch"]
                )
            case "orientation", "angles":
                return .continuous(key: "camera/orientation", supersedes: ["camera/yaw", "camera/pitch"])
            case "yaw", "azimuth":
                return .continuous(key: "camera/yaw", supersedes: [])
            case "pitch", "elevation", "tilt":
                return .continuous(key: "camera/pitch", supersedes: [])
            case "distance", "dist":
                return .continuous(key: "camera/distance", supersedes: [])
            case "orbit":
                return .orbitDelta
            case "fov", "focal":
                return .continuous(key: "camera/fov", supersedes: [])
            case "exposure":
                return .continuous(key: "camera/exposure", supersedes: [])
            case "ortho_scale", "orthoscale":
                return .continuous(key: "camera/ortho_scale", supersedes: [])
            case "speed":
                return .continuous(key: "camera/speed", supersedes: [])
            case "eye_height", "eyeheight":
                return .continuous(key: "camera/eye_height", supersedes: [])
            default:
                return .discrete
            }

        case "ssao":
            return .continuous(key: "ssao", supersedes: [])

        case "ambient":
            return .continuous(key: "lighting/ambient", supersedes: [])

        case "lighting":
            let sub = route.count > 1 ? route[1] : "mode"
            if sub == "ambient" {
                return .continuous(key: "lighting/ambient", supersedes: [])
            }
            return .discrete

        case "sun":
            let sub = route.count > 1 ? route[1] : "angles"
            switch sub {
            case "angles":
                return .continuous(key: "sun/angles", supersedes: ["sun/azimuth", "sun/elevation"])
            case "azimuth":
                return .continuous(key: "sun/azimuth", supersedes: [])
            case "elevation":
                return .continuous(key: "sun/elevation", supersedes: [])
            case "intensity", "power":
                return .continuous(key: "sun/intensity", supersedes: [])
            default:
                return .discrete
            }

        case "light":
            let sub = route.count > 1 ? route[1] : "intensity"
            switch sub {
            case "position":
                return .continuous(key: "light/position", supersedes: ["light/x", "light/y", "light/z"])
            case "x":
                return .continuous(key: "light/x", supersedes: [])
            case "y":
                return .continuous(key: "light/y", supersedes: [])
            case "z":
                return .continuous(key: "light/z", supersedes: [])
            case "intensity":
                return .continuous(key: "light/intensity", supersedes: [])
            default:
                return .discrete
            }

        case "backdrop":
            let sub = route.count > 1 ? route[1] : "style"
            if sub == "color" {
                return .continuous(key: "backdrop/color", supersedes: [])
            }
            return .discrete

        case "projector", "projectors", "vp":
            guard route.count >= 3 else { return .discrete }
            let idx = route[1]
            let prop = route[2]
            switch prop {
            case "position", "target", "intensity", "dimmer", "reverb", "throw", "throw_ratio",
                 "shift", "shift_h", "shift_v", "lens_shift", "roll", "color", "rgb", "white",
                 "shutter", "shutters", "blend", "softness", "pan", "tilt", "pan_tilt", "zoom", "beam", "angle":
                return .continuous(key: "projector/\(idx)/\(prop)", supersedes: [])
            default:
                return .discrete
            }

        case "section":
            let sub = route.count > 1 ? route[1] : "position"
            if sub == "position" || sub == "offset" {
                return .continuous(key: "section/position", supersedes: [])
            }
            return .discrete

        default:
            return .discrete
        }
    }
}

/// Manages SimpleSKP's remote control endpoints:
/// - UDP OSC input on `0.0.0.0:9150` (`SIMPLESKP_OSC_IN_PORT`)
/// - UDP OSC feedback output to `127.0.0.1:9151` (`SIMPLESKP_OSC_OUT_PORT`)
/// - TCP HTTP `/v1` API + OSCQuery server on `:17950` (`SIMPLESKP_API_PORT`)
/// - Bonjour advertisement (`_oscjson._tcp.` and `_osc._udp.`) for automatic discovery in `OSCScore`.
@MainActor
final class RemoteControlServer: NSObject, NetServiceDelegate {
    static let shared = RemoteControlServer()

    private(set) var oscServer: OSCUDPServer?
    private(set) var httpPort: UInt16 = kSimpleSKPDefaultHTTPPort
    private var httpListenFD: Int32 = -1
    private var oscQueryNetService: NetService?
    private var oscUDPNetService: NetService?
    private var bonjourRenameAttempted = false
    private var isApplyingRemoteOSC = false
    private var lastFeedbackTime: CFAbsoluteTime = 0
    nonisolated let oscCoalescer = OSCIncomingCoalescer()
    private let cachedOSCInPortBox = LockBox<UInt16>(kSimpleSKPDefaultOSCInPort)

    /// Optional explicit document model for unit tests or headless invocations.
    weak var overrideModel: DocumentModel?

    var oscInPort: UInt16 {
        oscServer?.port ?? kSimpleSKPDefaultOSCInPort
    }

    var isOSCListening: Bool {
        oscServer?.isRunning ?? false
    }

    var isHTTPListening: Bool {
        httpListenFD >= 0
    }

    /// Resolves the active `DocumentModel` (override for tests, else frontmost document window, else first open document).
    var activeModel: DocumentModel? {
        if let overrideModel {
            attachFeedbackIfNeeded(to: overrideModel)
            return overrideModel
        }
        if let current = NSDocumentController.shared.currentDocument as? SKPDocument {
            attachFeedbackIfNeeded(to: current.model)
            return current.model
        }
        if let first = NSDocumentController.shared.documents.compactMap({ $0 as? SKPDocument }).first {
            attachFeedbackIfNeeded(to: first.model)
            return first.model
        }
        return nil
    }

    func attachFeedbackIfNeeded(to model: DocumentModel) {
        if model.onCameraFeedback == nil {
            model.onCameraFeedback = { [weak self] changedModel in
                self?.sendCameraFeedbackIfNeeded(from: changedModel)
            }
        }
    }

    // MARK: - Lifecycle

    func start(
        oscPort: UInt16? = nil,
        httpPort: UInt16? = nil,
        publishBonjour: Bool = true
    ) {
        let envOSC = ProcessInfo.processInfo.environment["SIMPLESKP_OSC_IN_PORT"].flatMap(UInt16.init)
        let targetOSC = oscPort ?? envOSC ?? kSimpleSKPDefaultOSCInPort
        startOSCServer(port: targetOSC)

        let envHTTP = ProcessInfo.processInfo.environment["SIMPLESKP_API_PORT"].flatMap(UInt16.init)
        let targetHTTP = httpPort ?? envHTTP ?? kSimpleSKPDefaultHTTPPort
        startHTTPServer(port: targetHTTP)

        if publishBonjour {
            publishBonjourServices()
        }
    }

    func stop() {
        oscServer?.stop()
        oscServer = nil
        stopHTTPServer()
        oscQueryNetService?.stop()
        oscQueryNetService = nil
        oscUDPNetService?.stop()
        oscUDPNetService = nil
    }

    func startOSCServer(port: UInt16 = kSimpleSKPDefaultOSCInPort) {
        oscServer?.stop()
        let coalescer = self.oscCoalescer
        let srv = OSCUDPServer(
            port: port,
            batchHandler: { [weak self] burst in
                guard let delay = coalescer.enqueue(burst) else { return }
                if delay <= 0 {
                    DispatchQueue.main.async { [weak self] in
                        self?.drainPendingOSCMessages()
                    }
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        self?.drainPendingOSCMessages()
                    }
                }
            },
            handler: { [weak self] msg in
                guard let delay = coalescer.enqueue([msg]) else { return }
                if delay <= 0 {
                    DispatchQueue.main.async { [weak self] in
                        self?.drainPendingOSCMessages()
                    }
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        self?.drainPendingOSCMessages()
                    }
                }
            }
        )
        _ = srv.start()
        self.oscServer = srv
        self.cachedOSCInPortBox.set(srv.port)
    }

    func drainPendingOSCMessages() {
        let batch = oscCoalescer.drain()
        guard !batch.isEmpty else { return }
        handleOSCBatch(batch)
    }

    func startHTTPServer(port: UInt16 = kSimpleSKPDefaultHTTPPort, maxAttempts: Int = 16) {
        stopHTTPServer()
        let attempts = port == 0 ? 1 : max(1, maxAttempts)
        var boundFD: Int32 = -1
        var boundPort: UInt16 = 0

        for offset in 0..<attempts {
            let candidate: UInt16
            if port == 0 {
                candidate = 0
            } else {
                let next = Int(port) + offset
                guard next <= 65535 else { break }
                candidate = UInt16(next)
            }

            let fd = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
            guard fd >= 0 else { return }
            var yes: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = candidate.bigEndian
            // Bind INADDR_ANY so both 127.0.0.1 (MCP) and Bonjour .local (OSCScore) can connect.
            addr.sin_addr.s_addr = INADDR_ANY

            let bindRes = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if bindRes == 0 && Darwin.listen(fd, 32) == 0 {
                var bound = sockaddr_in()
                var len = socklen_t(MemoryLayout<sockaddr_in>.size)
                _ = withUnsafeMutablePointer(to: &bound) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.getsockname(fd, $0, &len)
                    }
                }
                boundFD = fd
                boundPort = UInt16(bigEndian: bound.sin_port)
                break
            }
            Darwin.close(fd)
        }

        guard boundFD >= 0 else { return }
        self.httpListenFD = boundFD
        self.httpPort = boundPort

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            while true {
                var caddr = sockaddr_in()
                var clen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let cfd = withUnsafeMutablePointer(to: &caddr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.accept(boundFD, $0, &clen)
                    }
                }
                if cfd < 0 {
                    if errno == EINTR || errno == EAGAIN { continue }
                    break
                }
                var one: Int32 = 1
                setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
                setsockopt(cfd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
                var timeout = timeval(tv_sec: 5, tv_usec: 0)
                setsockopt(cfd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                setsockopt(cfd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    self?.handleHTTPConnection(cfd)
                }
            }
        }
    }

    func stopHTTPServer() {
        if httpListenFD >= 0 {
            Darwin.shutdown(httpListenFD, SHUT_RDWR)
            Darwin.close(httpListenFD)
            httpListenFD = -1
        }
    }

    // MARK: - Bonjour (`_oscjson._tcp.` & `_osc._udp.`)

    func publishBonjourServices(serviceName: String = "SimpleSKP", resetRetry: Bool = true) {
        oscQueryNetService?.stop()
        oscUDPNetService?.stop()
        if resetRetry {
            bonjourRenameAttempted = false
        }

        if httpListenFD >= 0, httpPort > 0 {
            let oscQuery = NetService(domain: "", type: "_oscjson._tcp.", name: serviceName, port: Int32(httpPort))
            oscQuery.delegate = self
            oscQuery.publish()
            self.oscQueryNetService = oscQuery
        }

        if let osc = oscServer, osc.isRunning, osc.port > 0 {
            let oscUDP = NetService(domain: "", type: "_osc._udp.", name: serviceName, port: Int32(osc.port))
            oscUDP.delegate = self
            oscUDP.publish()
            self.oscUDPNetService = oscUDP
        }
    }

    nonisolated func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        let code = errorDict[NetService.errorCode]?.intValue ?? 0
        Task { @MainActor [weak self] in
            guard let self else { return }
            if code == NetService.ErrorCode.collisionError.rawValue && !self.bonjourRenameAttempted {
                self.bonjourRenameAttempted = true
                self.publishBonjourServices(serviceName: "SimpleSKP \(self.httpPort)", resetRetry: false)
            }
        }
    }

    // MARK: - OSC Feedback (`127.0.0.1:9151`)

    func sendCameraFeedbackIfNeeded(from model: DocumentModel) {
        guard !isApplyingRemoteOSC, Preferences.oscFeedbackEnabled, model === activeModel else { return }
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastFeedbackTime >= (1.0 / 60.0) else { return }
        lastFeedbackTime = now

        let host = Preferences.oscOutHost
        let port = Preferences.oscOutPort
        let pos = model.cameraPosition
        let tgt = model.cameraTarget
        let yaw = model.cameraYawDegrees
        let pitch = model.cameraPitchDegrees

        OSCUDPServer.sendBatch(
            [
                OSCCodec.Message(address: "/simpleskp/camera/position", arguments: [.float(pos.x), .float(pos.y), .float(pos.z)]),
                OSCCodec.Message(address: "/simpleskp/camera/target", arguments: [.float(tgt.x), .float(tgt.y), .float(tgt.z)]),
                OSCCodec.Message(address: "/simpleskp/camera/orientation", arguments: [.float(yaw), .float(pitch)]),
                OSCCodec.Message(address: "/simpleskp/camera/fov", arguments: [.float(model.cameraFOV)]),
            ],
            toHost: host,
            port: port
        )
    }

    // MARK: - OSC Incoming Message Routing

    func handleOSCBatch(_ messages: [OSCCodec.Message]) {
        guard !messages.isEmpty else { return }
        let t0 = CACurrentMediaTime()
        defer { FrameProfiler.shared.recordDuration(seconds: CACurrentMediaTime() - t0, for: "osc.update") }
        for message in messages {
            let rawParts = message.address
                .lowercased()
                .split(separator: "/", omittingEmptySubsequences: true)
                .map(String.init)
            let route = rawParts.first == "simpleskp" ? Array(rawParts.dropFirst()) : rawParts
            if route.first == "open", let pathStr = message.string(at: 0), !pathStr.isEmpty {
                let url = URL(fileURLWithPath: (pathStr as NSString).expandingTildeInPath)
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
            }
        }

        guard let model = activeModel else { return }
        attachFeedbackIfNeeded(to: model)

        isApplyingRemoteOSC = true
        defer { isApplyingRemoteOSC = false }

        model.performBatchedRemoteUpdate {
            for message in messages {
                applyOSCMessage(message, to: model)
            }
        }
    }

    func handleOSCMessage(_ message: OSCCodec.Message) {
        let t0 = CACurrentMediaTime()
        defer { FrameProfiler.shared.recordDuration(seconds: CACurrentMediaTime() - t0, for: "osc.update") }
        let rawParts = message.address
            .lowercased()
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        guard !rawParts.isEmpty else { return }

        let route = rawParts.first == "simpleskp" ? Array(rawParts.dropFirst()) : rawParts
        guard let head = route.first else { return }

        if head == "open", let pathStr = message.string(at: 0), !pathStr.isEmpty {
            let url = URL(fileURLWithPath: (pathStr as NSString).expandingTildeInPath)
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
            return
        }

        guard let model = activeModel else { return }
        attachFeedbackIfNeeded(to: model)

        isApplyingRemoteOSC = true
        defer { isApplyingRemoteOSC = false }

        model.performBatchedRemoteUpdate {
            applyOSCMessage(message, to: model)
        }
    }

    private func applyOSCMessage(_ message: OSCCodec.Message, to model: DocumentModel) {
        let rawParts = message.address
            .lowercased()
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        guard !rawParts.isEmpty else { return }

        // Accept both `/simpleskp/camera/fov` and `/camera/fov`
        let route = rawParts.first == "simpleskp" ? Array(rawParts.dropFirst()) : rawParts
        guard let head = route.first, head != "open" else { return }

        switch head {
        case "camera":
            handleCameraOSC(route: Array(route.dropFirst()), message: message, model: model)

        case "scene":
            let sub = route.count > 1 ? route[1] : "index"
            switch sub {
            case "next":
                model.nextScene()
            case "prev", "previous":
                model.previousScene()
            case "name":
                if let name = message.string(at: 0),
                   let idx = model.skp?.scenes.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                    model.selectScene(idx)
                }
            default:
                if let idx = message.int(at: 0) {
                    model.selectScene(idx)
                } else if let name = message.string(at: 0),
                          let idx = model.skp?.scenes.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                    model.selectScene(idx)
                }
            }

        case "layer":
            guard route.count >= 2 else { return }
            if route[1] == "all", let b = message.bool(at: 0) {
                model.setAllLayers(visible: b)
            } else if route[1] == "group", let groupName = message.string(at: 0),
                      let group = model.skp?.layerGroups.first(where: { $0.name.localizedCaseInsensitiveCompare(groupName) == .orderedSame }) {
                if let b = message.bool(at: 1) {
                    model.setLayerGroup(group, visible: b)
                } else {
                    model.toggleLayerGroup(group)
                }
            } else if route[1] == "solo" {
                if let idx = message.int(at: 0) {
                    model.soloLayer(idx)
                } else if let name = message.string(at: 0) {
                    if let idx = model.skp?.layers.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                        model.soloLayer(idx)
                    } else if let group = model.skp?.layerGroups.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                        model.soloLayerGroup(group)
                    }
                }
            } else if let idx = Int(route[1]), model.layerVisible.indices.contains(idx) {
                if let b = message.bool(at: 0) {
                    if model.layerVisible[idx] != b {
                        model.toggleLayer(idx)
                    }
                } else {
                    model.toggleLayer(idx)
                }
            }

        case "style":
            if let s = message.string(at: 0)?.lowercased() {
                switch s {
                case "textured", "pbr": model.setShadingStyle(.textured)
                case "clay", "blanc", "white": model.setShadingStyle(.clay)
                case "xray", "x-ray": model.setShadingStyle(.xray)
                case "wireframe", "wire", "filaire": model.setShadingStyle(.wireframe)
                default: break
                }
            }

        case "edges":
            if let b = message.bool(at: 0) {
                if model.showsEdges != b { model.toggleEdges() }
            } else {
                model.toggleEdges()
            }

        case "grid":
            if let b = message.bool(at: 0) {
                if model.showsGrid != b { model.toggleGrid() }
            } else {
                model.toggleGrid()
            }

        case "shadows":
            if let b = message.bool(at: 0) {
                if model.shadowsEnabled != b { model.toggleShadows() }
            } else {
                model.toggleShadows()
            }

        case "ssao":
            if let v = message.float(at: 0) {
                model.setAmbientOcclusionIntensity(v)
            }

        case "lighting", "ambient":
            if head == "ambient", let amb = message.float(at: 0) {
                model.setAmbientIntensity(amb)
                break
            }
            let sub = route.count > 1 ? route[1] : "mode"
            if sub == "ambient", let amb = message.float(at: 0) {
                model.setAmbientIntensity(amb)
            } else if sub == "mode", let s = message.string(at: 0)?.lowercased() {
                if s == "point" || s == "omni" || s == "ponctuel" {
                    model.setLightingMode(.point)
                } else if s == "sun" || s == "soleil" {
                    model.setLightingMode(.sun)
                }
            }

        case "sun":
            let sub = route.count > 1 ? route[1] : "angles"
            switch sub {
            case "azimuth":
                if let az = message.float(at: 0) {
                    model.setSun(azimuth: max(-180, min(180, az)), elevation: model.sunElevationDegrees)
                }
            case "elevation":
                if let el = message.float(at: 0) {
                    model.setSun(azimuth: model.sunAzimuthDegrees, elevation: max(8, min(85, el)))
                }
            case "intensity", "power":
                if let power = message.float(at: 0) {
                    model.setSunIntensity(power)
                }
            case "angles":
                if let az = message.float(at: 0), let el = message.float(at: 1) {
                    model.setSun(azimuth: max(-180, min(180, az)), elevation: max(8, min(85, el)))
                }
            case "reset":
                model.resetSun()
            default:
                break
            }

        case "light":
            if model.lightingMode != .point {
                model.setLightingMode(.point)
            }
            let sub = route.count > 1 ? route[1] : "intensity"
            let currentPos = model.selectedPointLight?.position ?? .zero
            switch sub {
            case "position":
                if let x = message.float(at: 0), let y = message.float(at: 1), let z = message.float(at: 2) {
                    model.updateSelectedPointLight(position: SIMD3<Float>(x, y, z))
                }
            case "x":
                if let x = message.float(at: 0) {
                    model.updateSelectedPointLight(position: SIMD3<Float>(x, currentPos.y, currentPos.z))
                }
            case "y":
                if let y = message.float(at: 0) {
                    model.updateSelectedPointLight(position: SIMD3<Float>(currentPos.x, y, currentPos.z))
                }
            case "z":
                if let z = message.float(at: 0) {
                    model.updateSelectedPointLight(position: SIMD3<Float>(currentPos.x, currentPos.y, z))
                }
            case "intensity":
                if let intensity = message.float(at: 0) {
                    model.updateSelectedPointLight(intensity: intensity)
                }
            case "gizmo":
                if let b = message.bool(at: 0) {
                    if model.showsPointLightGizmo != b { model.togglePointLightGizmo() }
                } else {
                    model.togglePointLightGizmo()
                }
            case "center":
                model.centerSelectedPointLight()
            case "to_camera", "camera":
                model.moveSelectedPointLightToCamera()
            default:
                break
            }

        case "backdrop":
            let sub = route.count > 1 ? route[1] : "style"
            switch sub {
            case "style":
                if let s = message.string(at: 0) {
                    if let style = BackdropStyle.allCases.first(where: { $0.rawValue.lowercased() == s.lowercased() }) {
                        model.setBackdropStyle(style)
                    } else if s.lowercased() == "sky" {
                        model.setBackdropStyle(.architecturalSky)
                    } else if s.lowercased() == "dark" || s.lowercased() == "studio" {
                        model.setBackdropStyle(.studioDark)
                    } else if s.lowercased() == "paper" {
                        model.setBackdropStyle(.warmPaper)
                    }
                }
            case "color":
                if let r = message.float(at: 0), let g = message.float(at: 1), let b = message.float(at: 2) {
                    model.setCustomBackdropColor(SIMD3<Float>(r, g, b))
                }
            default:
                break
            }

        case "projectors", "projector", "vp":
            let sub = route.count > 1 ? route[1] : "frustum_only"
            if let oneBased = Int(sub), oneBased >= 1, model.videoProjectors.indices.contains(oneBased - 1) {
                let idx = oneBased - 1
                let prop = route.count > 2 ? route[2] : "intensity"
                switch prop {
                case "intensity", "dimmer", "level":
                    if let f = message.float(at: 0) {
                        model.videoProjectors[idx].intensity = simd_clamp(f, 0.0, 3.0)
                        model.syncProjectorsToScene()
                    }
                case "enabled", "enable", "on":
                    if let b = message.bool(at: 0) {
                        model.videoProjectors[idx].isEnabled = b
                        model.syncProjectorsToScene()
                    }
                case "color", "rgb":
                    if let r = message.float(at: 0), let g = message.float(at: 1), let b = message.float(at: 2) {
                        model.videoProjectors[idx].lightColor = simd_clamp(SIMD3<Float>(r, g, b), .zero, SIMD3<Float>(repeating: 1))
                        if let w = message.float(at: 3) {
                            model.videoProjectors[idx].whiteChannel = simd_clamp(w, 0.0, 1.0)
                        }
                        model.syncProjectorsToScene()
                    }
                case "white", "w":
                    if let w = message.float(at: 0) {
                        model.videoProjectors[idx].whiteChannel = simd_clamp(w, 0.0, 1.0)
                        model.syncProjectorsToScene()
                    }
                case "throwratio", "throw_ratio", "zoom":
                    if let tr = message.float(at: 0) {
                        model.videoProjectors[idx].throwRatio = tr
                        model.videoProjectors[idx].sanitize()
                        model.syncProjectorsToScene()
                    }
                case "pan":
                    if let deg = message.float(at: 0) {
                        model.videoProjectors[idx].setPanTilt(panDegrees: deg, tiltDegrees: model.videoProjectors[idx].tiltDegrees)
                        model.syncProjectorsToScene()
                    }
                case "tilt":
                    if let deg = message.float(at: 0) {
                        model.videoProjectors[idx].setPanTilt(panDegrees: model.videoProjectors[idx].panDegrees, tiltDegrees: deg)
                        model.syncProjectorsToScene()
                    }
                default:
                    break
                }
                return
            }
            switch sub {
            case "frustum_only", "frustumonly", "fast":
                if let b = message.bool(at: 0) {
                    model.setProjectorsFrustumOnly(b)
                } else {
                    model.toggleProjectorsFrustumOnly()
                }
            case "photometric", "photo", "lux":
                if let b = message.bool(at: 0) {
                    model.setPhotometricSimulation(b)
                } else {
                    model.togglePhotometricSimulation()
                }
            case "reflux", "ref_lux", "calibration":
                if let f = message.float(at: 0) {
                    model.setPhotometricReferenceLux(f)
                }
            case "heatmap", "coverage", "overlap":
                if let b = message.bool(at: 0) {
                    model.setProjectorCoverageHeatmap(b)
                } else {
                    model.toggleProjectorCoverageHeatmap()
                }
            default:
                break
            }

        case "millumin", "cue", "cues":
            let sub = route.count > 1 ? route[1] : "cue"
            switch sub {
            case "next":
                model.nextMilluminCue()
            case "prev", "previous":
                model.previousMilluminCue()
            case "cue", "index", "select":
                if let idx = message.int(at: 0) {
                    model.applyMilluminCue(at: idx)
                }
            default:
                break
            }

        case "section", "clip":
            let sub = route.count > 1 ? route[1] : "enabled"
            switch sub {
            case "enabled", "enable", "on":
                if let b = message.bool(at: 0) {
                    model.setSectionPlane(enabled: b)
                } else {
                    model.toggleSectionPlane()
                }
            case "axis":
                if let i = message.int(at: 0) {
                    model.setSectionPlane(axis: i)
                } else if let s = message.string(at: 0)?.lowercased() {
                    let axis = (s == "x") ? 0 : (s == "y" ? 1 : 2)
                    model.setSectionPlane(axis: axis)
                }
            case "position", "pos", "z":
                if let f = message.float(at: 0) {
                    model.setSectionPlane(enabled: true, position: f)
                }
            case "inverted", "flip":
                if let b = message.bool(at: 0) {
                    model.setSectionPlane(inverted: b)
                }
            default:
                break
            }

        case "syphon":
            let sub = route.count > 1 ? route[1] : "enable"
            switch sub {
            case "enable", "enabled", "active", "on":
                if let b = message.bool(at: 0) {
                    model.setSyphonOutputEnabled(b)
                } else {
                    model.toggleSyphonOutput()
                }
            case "resolution", "res", "format":
                if let s = message.string(at: 0), let parsed = SyphonOutputResolution.parse(s) {
                    model.setSyphonOutputResolution(parsed)
                }
            default:
                break
            }

        case "profiler", "profile":
            let sub = route.count > 1 ? route[1] : "enabled"
            switch sub {
            case "enable", "enabled", "active", "on":
                if let b = message.bool(at: 0) {
                    FrameProfiler.shared.isEnabled = b
                } else {
                    FrameProfiler.shared.isEnabled.toggle()
                }
            case "reset":
                FrameProfiler.shared.reset()
            default:
                break
            }

        default:
            break
        }
    }

    private func handleCameraOSC(route: [String], message: OSCCodec.Message, model: DocumentModel) {
        let sub = route.first ?? "position"
        let currentPos = model.viewport.cameraModelPosition
        switch sub {
        case "position", "pos":
            if let x = message.float(at: 0), let y = message.float(at: 1), let z = message.float(at: 2) {
                model.setCameraPosition(SIMD3<Float>(x, y, z))
            }
        case "x":
            if let x = message.float(at: 0) {
                model.setCameraPosition(SIMD3<Float>(x, currentPos.y, currentPos.z))
            }
        case "y":
            if let y = message.float(at: 0) {
                model.setCameraPosition(SIMD3<Float>(currentPos.x, y, currentPos.z))
            }
        case "z":
            if let z = message.float(at: 0) {
                model.setCameraPosition(SIMD3<Float>(currentPos.x, currentPos.y, z))
            }
        case "target":
            if let tx = message.float(at: 0), let ty = message.float(at: 1), let tz = message.float(at: 2) {
                model.setCameraTarget(SIMD3<Float>(tx, ty, tz))
            }
        case "lookat":
            if let x = message.float(at: 0), let y = message.float(at: 1), let z = message.float(at: 2),
               let tx = message.float(at: 3), let ty = message.float(at: 4), let tz = message.float(at: 5) {
                model.setCameraLookAt(position: SIMD3<Float>(x, y, z), target: SIMD3<Float>(tx, ty, tz))
            }
        case "orientation", "angles":
            if let yaw = message.float(at: 0), let pitch = message.float(at: 1) {
                model.setCameraOrientation(yawDegrees: yaw, pitchDegrees: pitch)
            }
        case "yaw", "azimuth":
            if let yaw = message.float(at: 0) {
                model.setCameraOrientation(yawDegrees: yaw)
            }
        case "pitch", "elevation", "tilt":
            if let pitch = message.float(at: 0) {
                model.setCameraOrientation(pitchDegrees: pitch)
            }
        case "distance", "dist":
            if let d = message.float(at: 0) {
                model.setCameraDistance(d)
            }
        case "orbit":
            let dYaw = message.float(at: 0) ?? 0
            let dPitch = message.float(at: 1) ?? 0
            model.orbitCameraByDegrees(yaw: dYaw, pitch: dPitch)
        case "fov":
            if let fov = message.float(at: 0) {
                model.setCameraFOV(fov)
            }
        case "focal":
            if let mm = message.float(at: 0) {
                model.setCameraFocalLength(mm)
            }
        case "exposure":
            if let ev = message.float(at: 0) {
                model.setCameraExposure(ev)
            }
        case "ortho_scale", "orthoscale":
            if let s = message.float(at: 0) {
                model.setCameraOrthoScale(s)
            }
        case "perspective":
            if let b = message.bool(at: 0) {
                model.setPerspective(b)
            } else {
                model.togglePerspective()
            }
        case "speed":
            if let s = message.float(at: 0) {
                model.setCameraSpeedScale(s)
            }
        case "view":
            if let s = message.string(at: 0)?.lowercased() {
                switch s {
                case "iso": model.look(.iso)
                case "top", "dessus": model.look(.top)
                case "bottom", "dessous": model.look(.bottom)
                case "front", "face": model.look(.front)
                case "back", "arriere", "arrière": model.look(.back)
                case "left", "gauche": model.look(.left)
                case "right", "droite": model.look(.right)
                default: break
                }
            }
        case "eye_height", "eyeheight":
            let h = message.float(at: 0) ?? 1.70
            model.setCameraEyeHeight(h)
        case "center":
            model.centerCameraInModel()
        case "level":
            model.levelCameraHorizon(animated: false)
        case "reset":
            model.resetView()
        case "zoom_extents", "zoomextents", "frame":
            model.zoomExtents()
        default:
            break
        }
    }

    // MARK: - OSCQuery Parameter Tree for OSCScore

    func oscQueryParameters() -> [OSCQueryParameterSpec] {
        let model = activeModel
        let posRange = model?.cameraCoordinateRange ?? (-100.0...100.0)
        let distRange = model?.cameraDistanceRange ?? (0.1...200.0)
        let pos = model?.cameraPosition ?? .zero
        let tgt = model?.cameraTarget ?? SIMD3<Float>(0, 1, 0)
        let yaw = Double(model?.cameraYawDegrees ?? 0)
        let pitch = Double(model?.cameraPitchDegrees ?? 0)
        let dist = Double(model?.cameraDistance ?? 10)
        let fov = Double(model?.cameraFOV ?? 35)
        let focal = Double(model?.cameraFocalLengthMM ?? 38)
        let exposure = Double(model?.cameraExposure ?? -0.62)
        let ortho = Double(model?.cameraOrthoScale ?? 5)
        let persp = (model?.isPerspective ?? true) ? 1 : 0
        let speed = Double(model?.cameraSpeedScale ?? 1)
        let sunAz = Double(model?.sunAzimuthDegrees ?? -135)
        let sunEl = Double(model?.sunElevationDegrees ?? 45)
        let sunInt = Double(model?.sunIntensity ?? 1.0)
        let ambientInt = Double(model?.ambientIntensity ?? 1.0)
        let ssao = Double(model?.ambientOcclusionEnabled == true ? (model?.ambientOcclusionIntensity ?? 0.7) : 0.0)
        let lightPos = model?.selectedPointLight?.position ?? .zero
        let lightIntensity = Double(model?.selectedPointLight?.intensity ?? 1.0)
        let bg = model?.customBackdropColor ?? Rendering.defaultCustomBackdropColor
        let sceneCount = max(1, model?.skp?.scenes.count ?? 1)

        return [
            // Camera 3D / 2D vector tracks for OSCScore
            OSCQueryParameterSpec(
                path: "/simpleskp/camera/position",
                typeTag: "fff",
                description: "Position 3D de la caméra (X, Y, Z en mètres)",
                min: posRange.lowerBound,
                max: posRange.upperBound,
                values: [Double(pos.x), Double(pos.y), Double(pos.z)]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/camera/target",
                typeTag: "fff",
                description: "Point visé 3D par la caméra (X, Y, Z en mètres)",
                min: posRange.lowerBound,
                max: posRange.upperBound,
                values: [Double(tgt.x), Double(tgt.y), Double(tgt.z)]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/camera/orientation",
                typeTag: "ff",
                description: "Orientation caméra : Azimut/Lacet (-180..180°) et Inclinaison/Tangage (-89..89°)",
                componentRanges: [(-180.0, 180.0), (-89.0, 89.0)],
                values: [yaw, pitch]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/camera/lookat",
                typeTag: "ffffff",
                description: "Position caméra (X,Y,Z) et point visé (TX,TY,TZ) simultanés en mètres",
                min: posRange.lowerBound,
                max: posRange.upperBound,
                values: [Double(pos.x), Double(pos.y), Double(pos.z), Double(tgt.x), Double(tgt.y), Double(tgt.z)]
            ),
            // Camera individual scalar tracks for OSCScore
            OSCQueryParameterSpec(
                path: "/simpleskp/camera/x",
                typeTag: "f",
                description: "Position caméra X (mètres)",
                min: posRange.lowerBound,
                max: posRange.upperBound,
                values: [Double(pos.x)]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/camera/y",
                typeTag: "f",
                description: "Position caméra Y (mètres)",
                min: posRange.lowerBound,
                max: posRange.upperBound,
                values: [Double(pos.y)]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/camera/z",
                typeTag: "f",
                description: "Position caméra Z / hauteur (mètres)",
                min: posRange.lowerBound,
                max: posRange.upperBound,
                values: [Double(pos.z)]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/camera/yaw",
                typeTag: "f",
                description: "Azimut / Lacet caméra en degrés (-180..180°)",
                min: -180.0,
                max: 180.0,
                values: [yaw]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/camera/pitch",
                typeTag: "f",
                description: "Inclinaison / Tangage caméra en degrés (-89..89°)",
                min: -89.0,
                max: 89.0,
                values: [pitch]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/camera/distance",
                typeTag: "f",
                description: "Distance de la caméra à la cible d'orbite (mètres)",
                min: distRange.lowerBound,
                max: distRange.upperBound,
                values: [dist]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/camera/fov",
                typeTag: "f",
                description: "Angle d'ouverture vertical de la caméra (FOV 10..120°)",
                min: 10.0,
                max: 120.0,
                values: [fov]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/camera/focal",
                typeTag: "f",
                description: "Focale équivalente 24x36 de la caméra (5..135 mm)",
                min: 5.0,
                max: 135.0,
                values: [focal]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/camera/exposure",
                typeTag: "f",
                description: "Exposition HDR de la caméra (-3..+3 EV)",
                min: -3.0,
                max: 3.0,
                values: [exposure]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/camera/ortho_scale",
                typeTag: "f",
                description: "Demi-hauteur orthographique en projection parallèle (mètres)",
                min: 0.1,
                max: distRange.upperBound,
                values: [ortho]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/camera/perspective",
                typeTag: "i",
                description: "Projection perspective (1) ou parallèle (0)",
                min: 0,
                max: 1,
                values: [persp]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/camera/speed",
                typeTag: "f",
                description: "Multiplicateur de vitesse de déplacement caméra (0.1..16)",
                min: 0.1,
                max: 16.0,
                values: [speed]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/camera/view",
                typeTag: "s",
                description: "Vue standard (iso, top, bottom, front, back, left, right)",
                values: [model?.activeStandardView.map { "\($0)" } ?? "iso"]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/camera/eye_height",
                typeTag: "f",
                description: "Place la caméra à hauteur d'oeil au-dessus du sol (défaut 1.70 m) et met l'horizon droit",
                min: 0.2,
                max: 10.0,
                values: [1.70]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/camera/level",
                typeTag: "I",
                access: 2,
                description: "Remet l'horizon de la caméra à plat (tangage 0°)"
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/camera/reset",
                typeTag: "I",
                access: 2,
                description: "Réinitialise la caméra à la vue initiale du fichier (Z)"
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/camera/zoom_extents",
                typeTag: "I",
                access: 2,
                description: "Cadre l'ensemble du modèle visible (Zoom étendu ⇧Z)"
            ),
            // Scenes
            OSCQueryParameterSpec(
                path: "/simpleskp/scene/index",
                typeTag: "i",
                description: "Indice de la scène SketchUp active (0..N-1)",
                min: 0,
                max: Double(max(0, sceneCount - 1)),
                values: [model?.selectedScene ?? 0]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/scene/name",
                typeTag: "s",
                description: "Nom de la scène SketchUp à activer",
                values: [
                    model.flatMap { m in
                        m.selectedScene.flatMap { idx in m.skp?.scenes.indices.contains(idx) == true ? m.skp?.scenes[idx].name : nil }
                    } ?? ""
                ]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/scene/next",
                typeTag: "I",
                access: 2,
                description: "Passe à la scène suivante (⌘])"
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/scene/prev",
                typeTag: "I",
                access: 2,
                description: "Passe à la scène précédente (⌘[)"
            ),
            // Rendering & Lighting
            OSCQueryParameterSpec(
                path: "/simpleskp/style",
                typeTag: "s",
                description: "Style de rendu (textured, clay, xray, wireframe)",
                values: [model?.shadingStyle.rawValue ?? ShadingStyle.textured.rawValue]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/edges",
                typeTag: "i",
                description: "Afficher les arêtes (0 ou 1)",
                min: 0,
                max: 1,
                values: [(model?.showsEdges ?? true) ? 1 : 0]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/grid",
                typeTag: "i",
                description: "Afficher la grille et les axes XYZ (0 ou 1)",
                min: 0,
                max: 1,
                values: [(model?.showsGrid ?? false) ? 1 : 0]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/shadows",
                typeTag: "i",
                description: "Activer les ombres portées du soleil (0 ou 1)",
                min: 0,
                max: 1,
                values: [(model?.shadowsEnabled ?? true) ? 1 : 0]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/ssao",
                typeTag: "f",
                description: "Importance de l'occlusion ambiante SSAO (0.0..2.0)",
                min: 0.0,
                max: 2.0,
                values: [ssao]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/lighting/mode",
                typeTag: "s",
                description: "Mode d'éclairage (sun ou point)",
                values: [model?.lightingMode.rawValue ?? LightingMode.sun.rawValue]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/lighting/ambient",
                typeTag: "f",
                description: "Puissance de la lumière ambiante (0.0..2.0, 0 = noir complet quand les lumières sont à 0%)",
                min: 0.0,
                max: 2.0,
                values: [ambientInt]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/sun/angles",
                typeTag: "ff",
                description: "Orientation du soleil : Azimut (-180..180°) et Hauteur (8..85°)",
                componentRanges: [(-180.0, 180.0), (8.0, 85.0)],
                values: [sunAz, sunEl]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/sun/azimuth",
                typeTag: "f",
                description: "Azimut du soleil (-180..180°)",
                min: -180.0,
                max: 180.0,
                values: [sunAz]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/sun/elevation",
                typeTag: "f",
                description: "Hauteur du soleil (8..85°)",
                min: 8.0,
                max: 85.0,
                values: [sunEl]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/sun/intensity",
                typeTag: "f",
                description: "Puissance du soleil (0.0..3.0)",
                min: 0.0,
                max: 3.0,
                values: [sunInt]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/light/position",
                typeTag: "fff",
                description: "Position 3D de la lumière ponctuelle active (X, Y, Z en mètres)",
                min: posRange.lowerBound,
                max: posRange.upperBound,
                values: [Double(lightPos.x), Double(lightPos.y), Double(lightPos.z)]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/light/x",
                typeTag: "f",
                description: "Coordonnée X de la lumière ponctuelle (mètres)",
                min: posRange.lowerBound,
                max: posRange.upperBound,
                values: [Double(lightPos.x)]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/light/y",
                typeTag: "f",
                description: "Coordonnée Y de la lumière ponctuelle (mètres)",
                min: posRange.lowerBound,
                max: posRange.upperBound,
                values: [Double(lightPos.y)]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/light/z",
                typeTag: "f",
                description: "Coordonnée Z de la lumière ponctuelle (mètres)",
                min: posRange.lowerBound,
                max: posRange.upperBound,
                values: [Double(lightPos.z)]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/light/intensity",
                typeTag: "f",
                description: "Intensité de la lumière ponctuelle (0.0..3.0)",
                min: 0.0,
                max: 3.0,
                values: [lightIntensity]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/backdrop/style",
                typeTag: "s",
                description: "Style de fond (architecturalSky, studioDark, warmPaper, customColor)",
                values: [model?.backdropStyle.rawValue ?? BackdropStyle.architecturalSky.rawValue]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/backdrop/color",
                typeTag: "ffff",
                description: "Couleur personnalisée du fond (R, G, B, A entre 0 et 1)",
                min: 0.0,
                max: 1.0,
                values: [Double(bg.x), Double(bg.y), Double(bg.z), 1.0],
                unit: ["color.rgba"]
            ),
            // Projectors, Stage Lights, Section Plane, Millumin Cues & Syphon for OSCScore
            OSCQueryParameterSpec(
                path: "/simpleskp/projectors/photometric",
                typeTag: "i",
                description: "Simulation photométrique réaliste en Lux (0/1)",
                min: 0.0,
                max: 1.0,
                values: [(model?.photometricSimulation ?? true) ? 1 : 0]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/projectors/ref_lux",
                typeTag: "f",
                description: "Étalonnage photométrique de référence en Lux (50..2000 lx)",
                min: 50.0,
                max: 2000.0,
                values: [Double(model?.photometricReferenceLux ?? 250.0)]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/projectors/frustum_only",
                typeTag: "i",
                description: "Afficher uniquement les volumes de projection 3D (0/1)",
                min: 0.0,
                max: 1.0,
                values: [(model?.projectorsFrustumOnly ?? false) ? 1 : 0]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/projectors/heatmap",
                typeTag: "i",
                description: "Carte de recouvrement multi-VP fausses couleurs (0/1)",
                min: 0.0,
                max: 1.0,
                values: [(model?.projectorCoverageHeatmap ?? false) ? 1 : 0]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/section/enabled",
                typeTag: "i",
                description: "Activer le plan de coupe architectural (0/1)",
                min: 0.0,
                max: 1.0,
                values: [(model?.sectionPlaneEnabled ?? false) ? 1 : 0]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/section/axis",
                typeTag: "i",
                description: "Axe du plan de coupe (0=X, 1=Y, 2=Z)",
                min: 0.0,
                max: 2.0,
                values: [model?.sectionPlaneAxis ?? 2]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/section/position",
                typeTag: "f",
                description: "Position du plan de coupe en mètres",
                min: posRange.lowerBound,
                max: posRange.upperBound,
                values: [Double(model?.sectionPlanePosition ?? 10.0)]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/millumin/cue",
                typeTag: "i",
                description: "Index de l'état lumineux Millumin actif",
                min: 0.0,
                max: Double(max(0, (model?.milluminCues.count ?? 1) - 1)),
                values: [model?.activeMilluminCueIndex ?? 0]
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/millumin/next",
                typeTag: "I",
                access: 2,
                description: "État lumineux Millumin suivant"
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/millumin/prev",
                typeTag: "I",
                access: 2,
                description: "État lumineux Millumin précédent"
            ),
            OSCQueryParameterSpec(
                path: "/simpleskp/syphon/enabled",
                typeTag: "i",
                description: "Publication Syphon du viewport 3D (0/1)",
                min: 0.0,
                max: 1.0,
                values: [(model?.syphonOutputEnabled ?? false) ? 1 : 0]
            ),
        ] + (model?.videoProjectors.prefix(16).enumerated().flatMap { idx, p -> [OSCQueryParameterSpec] in
            let n = idx + 1
            return [
                OSCQueryParameterSpec(
                    path: "/simpleskp/projectors/\(n)/intensity",
                    typeTag: "f",
                    description: "\(p.name) — Intensité / Gradateur (0..3)",
                    min: 0.0,
                    max: 3.0,
                    values: [Double(p.intensity)]
                ),
                OSCQueryParameterSpec(
                    path: "/simpleskp/projectors/\(n)/enabled",
                    typeTag: "i",
                    description: "\(p.name) — Actif (0/1)",
                    min: 0.0,
                    max: 1.0,
                    values: [p.isEnabled ? 1 : 0]
                ),
                OSCQueryParameterSpec(
                    path: "/simpleskp/projectors/\(n)/color",
                    typeTag: "ffff",
                    description: "\(p.name) — Couleur RGBW (0..1)",
                    min: 0.0,
                    max: 1.0,
                    values: [Double(p.lightColor.x), Double(p.lightColor.y), Double(p.lightColor.z), Double(p.whiteChannel)],
                    unit: ["color.rgba"]
                ),
            ]
        } ?? [])
    }

    // MARK: - HTTP Connection Handling (`/v1` + OSCQuery)

    nonisolated private func handleHTTPConnection(_ fd: Int32) {
        defer { Darwin.close(fd) }
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)
        var headerEndIndex: Int?
        var expectedContentLength = 0

        while true {
            let n = Darwin.recv(fd, &chunk, chunk.count, 0)
            if n < 0 {
                if errno == EINTR { continue }
                break
            }
            if n == 0 { break }
            buffer.append(contentsOf: chunk[0..<n])

            if headerEndIndex == nil, let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
                headerEndIndex = range.upperBound
                let headerStr = String(decoding: buffer[..<range.lowerBound], as: UTF8.self)
                for line in headerStr.split(separator: "\r\n").dropFirst() {
                    let parts = line.split(separator: ":", maxSplits: 1)
                    if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                        let parsedLen = Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0
                        if parsedLen < 0 || parsedLen > 4 * 1024 * 1024 { return }
                        expectedContentLength = parsedLen
                    }
                }
            }
            if let end = headerEndIndex, buffer.count - end >= expectedContentLength {
                break
            }
            if buffer.count > 4 * 1024 * 1024 { return }
        }

        guard let end = headerEndIndex else { return }
        let headerString = String(decoding: buffer[..<(end - 4)], as: UTF8.self)
        let firstLine = headerString.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let tokens = firstLine.split(separator: " ").map(String.init)
        guard tokens.count >= 2 else { return }
        let method = tokens[0].uppercased()
        let rawTarget = tokens[1]
        let pathParts = rawTarget.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let rawPath = String(pathParts.first ?? "/")
        let path = rawPath.removingPercentEncoding ?? rawPath
        let query = pathParts.count > 1 ? String(pathParts[1]) : ""

        let bodyEnd = end + min(buffer.count - end, expectedContentLength)
        let bodyData = end < bodyEnd ? Data(buffer[end..<bodyEnd]) : Data()
        let jsonArgs = ((try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any]) ?? [:]

        // Fast-path: answer OSCQuery `HOST_INFO` directly on the background HTTP socket thread without hopping to `@MainActor`.
        let attrQuery = query.split(separator: "&").first.flatMap { $0.split(separator: "=").first }.map(String.init) ?? ""
        if (method == "GET" || method == "HEAD") && attrQuery == "HOST_INFO" {
            let hostDict = OSCQueryTree.hostInfoJSON(name: "SimpleSKP", oscPort: cachedOSCInPortBox.get())
            let fullBody = (try? JSONSerialization.data(withJSONObject: hostDict, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
            let body = (method == "HEAD") ? Data() : fullBody
            let header = "HTTP/1.1 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nAccess-Control-Allow-Origin: *\r\nContent-Length: \(fullBody.count)\r\nConnection: close\r\n\r\n"
            var response = Data(header.utf8)
            response.append(body)
            response.withUnsafeBytes { ptr in
                guard let base = ptr.baseAddress else { return }
                var sent = 0
                while sent < response.count {
                    let w = Darwin.send(fd, base.advanced(by: sent), response.count - sent, 0)
                    if w <= 0 { break }
                    sent += w
                }
            }
            return
        }

        let sem = DispatchSemaphore(value: 0)
        let box = LockBox<Data>(Data("{\"ok\":true}".utf8))
        let statusBox = LockBox<Int>(200)
        let contentTypeBox = LockBox<String>("application/json; charset=utf-8")

        Task { @MainActor [weak self] in
            defer { sem.signal() }
            guard let self else { return }
            await self.dispatchHTTPRequest(
                method: method,
                path: path.isEmpty ? "/" : path,
                query: query,
                args: jsonArgs,
                box: box,
                statusBox: statusBox,
                contentTypeBox: contentTypeBox
            )
        }
        let waitResult = sem.wait(timeout: .now() + 15.0)
        let fullBody: Data
        let code: Int
        let ctype: String
        if waitResult == .timedOut {
            fullBody = Data("{\"error\":\"Request timed out\"}".utf8)
            code = 504
            ctype = "application/json; charset=utf-8"
        } else {
            fullBody = box.get()
            code = statusBox.get()
            ctype = contentTypeBox.get()
        }

        let body = method == "HEAD" ? Data() : fullBody
        let reason: String = switch code {
        case 200: "OK"
        case 204: "No Content"
        case 400: "Bad Request"
        case 404: "Not Found"
        case 504: "Gateway Timeout"
        default: "Error"
        }
        let header = "HTTP/1.1 \(code) \(reason)\r\nContent-Type: \(ctype)\r\nAccess-Control-Allow-Origin: *\r\nContent-Length: \(fullBody.count)\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(body)
        response.withUnsafeBytes { ptr in
            guard let base = ptr.baseAddress else { return }
            var sent = 0
            while sent < response.count {
                let w = Darwin.send(fd, base.advanced(by: sent), response.count - sent, 0)
                if w <= 0 { break }
                sent += w
            }
        }
    }

    private func dispatchHTTPRequest(
        method: String,
        path: String,
        query: String,
        args: [String: Any],
        box: LockBox<Data>,
        statusBox: LockBox<Int>,
        contentTypeBox: LockBox<String>
    ) async {
        func writeJSON(_ dict: [String: Any]) {
            if let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
                box.set(data)
            }
        }

        // 1. OSCQuery `HOST_INFO` query (on `/` or any path)
        let attrQuery = query.split(separator: "&").first.flatMap { $0.split(separator: "=").first }.map(String.init) ?? ""
        if (method == "GET" || method == "HEAD") && attrQuery == "HOST_INFO" {
            writeJSON(OSCQueryTree.hostInfoJSON(name: "SimpleSKP", oscPort: oscInPort))
            return
        }

        // 2. OSCQuery namespace requests (`GET /` or `GET /simpleskp/...`)
        if (method == "GET" || method == "HEAD") && (path == "/" || path.hasPrefix("/simpleskp")) {
            let root = OSCQueryTree.rootJSON(parameters: oscQueryParameters())
            guard let node = OSCQueryTree.nodeJSON(at: path, in: root) else {
                statusBox.set(404)
                writeJSON(["error": "OSCQuery path not found", "path": path])
                return
            }
            if attrQuery.isEmpty {
                writeJSON(node)
                return
            }
            if let val = node[attrQuery] {
                writeJSON([attrQuery: val])
            } else {
                statusBox.set(204)
                box.set(Data())
            }
            return
        }

        // 3. `/v1` REST API for MCP and CLI automation
        switch (method, path) {
        case ("GET", "/v1/state"), ("GET", "/v1/status"):
            writeJSON(buildStateDictionary())

        case ("GET", "/v1/help"):
            writeJSON(buildHelpDictionary())

        case ("GET", "/v1/profile"):
            writeJSON(buildProfileDictionary())

        case ("POST", "/v1/profile"):
            if let enabled = args["enabled"] as? Bool {
                FrameProfiler.shared.isEnabled = enabled
            }
            if (args["reset"] as? Bool) == true || (args["action"] as? String)?.lowercased() == "reset" {
                FrameProfiler.shared.reset()
            }
            writeJSON(buildProfileDictionary())

        case ("GET", "/v1/camera"):
            writeJSON(buildCameraDictionary(model: activeModel))

        case ("POST", "/v1/camera"):
            guard let model = activeModel else {
                statusBox.set(400)
                writeJSON(["error": "No .skp document is currently open in SimpleSKP"])
                return
            }
            applyCameraJSON(args, to: model)
            writeJSON([
                "ok": true,
                "camera": buildCameraDictionary(model: model),
            ])

        case ("POST", "/v1/open"):
            guard let rawPath = args["path"] as? String, !rawPath.isEmpty else {
                statusBox.set(400)
                writeJSON(["error": "Missing 'path' parameter"])
                return
            }
            let url = URL(fileURLWithPath: (rawPath as NSString).expandingTildeInPath)
            guard FileManager.default.fileExists(atPath: url.path) else {
                statusBox.set(400)
                writeJSON(["error": "File does not exist: \(url.path)"])
                return
            }
            let openedModel = await openDocumentAndWaitUntilReady(url: url)
            if let openedModel, openedModel.isReady {
                writeJSON([
                    "ok": true,
                    "path": url.path,
                    "state": buildStateDictionary(for: openedModel),
                ])
            } else {
                statusBox.set(500)
                writeJSON([
                    "ok": false,
                    "path": url.path,
                    "error": openedModel?.error?.localizedDescription ?? "Failed or timed out loading .skp file",
                ])
            }

        case ("POST", "/v1/scene"):
            guard let model = activeModel else {
                statusBox.set(400)
                writeJSON(["error": "No document is currently open"])
                return
            }
            let slow = (args["slow"] as? Bool) ?? false
            if let action = (args["action"] as? String)?.lowercased() {
                if action == "next" { model.nextScene(slow: slow) }
                else if action == "prev" || action == "previous" { model.previousScene(slow: slow) }
            } else if let idx = (args["index"] as? Int) ?? (args["index"] as? Double).map(Int.init) {
                model.selectScene(idx, slow: slow)
            } else if let name = args["name"] as? String,
                      let idx = model.skp?.scenes.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                model.selectScene(idx, slow: slow)
            }
            writeJSON([
                "ok": true,
                "selectedScene": model.selectedScene ?? NSNull(),
                "camera": buildCameraDictionary(model: model),
            ])

        case ("POST", "/v1/layers"):
            guard let model = activeModel else {
                statusBox.set(400)
                writeJSON(["error": "No .skp document is currently open"])
                return
            }
            if let all = args["all"] as? Bool {
                model.setAllLayers(visible: all)
            } else if let groupName = args["group"] as? String,
                      let group = model.skp?.layerGroups.first(where: { $0.name.localizedCaseInsensitiveCompare(groupName) == .orderedSame }) {
                if let visible = args["visible"] as? Bool {
                    model.setLayerGroup(group, visible: visible)
                } else {
                    model.toggleLayerGroup(group)
                }
            } else if let soloGroupName = args["soloGroup"] as? String,
                      let group = model.skp?.layerGroups.first(where: { $0.name.localizedCaseInsensitiveCompare(soloGroupName) == .orderedSame }) {
                model.soloLayerGroup(group)
            } else if let soloIdx = (args["solo"] as? Int) ?? (args["solo"] as? Double).map(Int.init) {
                model.soloLayer(soloIdx)
            } else if let soloName = args["solo"] as? String {
                if let idx = model.skp?.layers.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(soloName) == .orderedSame }) {
                    model.soloLayer(idx)
                } else if let group = model.skp?.layerGroups.first(where: { $0.name.localizedCaseInsensitiveCompare(soloName) == .orderedSame }) {
                    model.soloLayerGroup(group)
                }
            } else {
                var targetIndex: Int? = (args["index"] as? Int) ?? (args["index"] as? Double).map(Int.init)
                if targetIndex == nil, let name = args["name"] as? String {
                    targetIndex = model.skp?.layers.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame })
                }
                if let idx = targetIndex, model.layerVisible.indices.contains(idx) {
                    if let visible = args["visible"] as? Bool {
                        if model.layerVisible[idx] != visible { model.toggleLayer(idx) }
                    } else {
                        model.toggleLayer(idx)
                    }
                }
            }
            writeJSON([
                "ok": true,
                "visibleLayerCount": model.visibleLayerCount,
                "totalLayerCount": model.layerVisible.count,
            ])

        case ("POST", "/v1/rendering"):
            guard let model = activeModel else {
                statusBox.set(400)
                writeJSON(["error": "No .skp document is currently open"])
                return
            }
            applyRenderingJSON(args, to: model)
            writeJSON([
                "ok": true,
                "rendering": buildRenderingDictionary(model: model),
            ])

        case ("POST", "/v1/projector"), ("POST", "/v1/projectors"):
            guard let model = activeModel else {
                statusBox.set(400)
                writeJSON(["error": "No document is currently open"])
                return
            }
            if (args["action"] as? String)?.lowercased() == "compatible_lenses" {
                let width = (args["width"] as? NSNumber)?.floatValue ?? 6.0
                let distance = (args["distance"] as? NSNumber)?.floatValue ?? 5.0
                let vOff = (args["verticalOffset"] as? NSNumber)?.floatValue ?? 0.0
                let matches = VideoProjector.compatibleVideoProjectors(forWidth: width, atDistance: distance, verticalOffsetMeters: vOff)
                writeJSON([
                    "ok": true,
                    "requiredThrowRatio": distance / max(width, 0.05),
                    "matches": matches.map { m in
                        [
                            "specID": m.spec.id,
                            "model": m.spec.displayName,
                            "lumens": m.spec.lumens,
                            "throwRange": [m.spec.minThrowRatio, m.spec.maxThrowRatio],
                            "requiredThrowRatio": m.requiredThrowRatio,
                            "requiredShiftV": m.requiredShiftV,
                            "maxLensShiftV": m.spec.maxLensShiftV,
                            "lensShiftSaturated": m.lensShiftSaturated,
                            "pixelPitchMM": (width * 1000.0) / Float(max(m.spec.nativeWidth, 1)),
                        ] as [String: Any]
                    },
                ])
                return
            }
            let found = applyProjectorJSON(args, to: model)
            if !found {
                statusBox.set(404)
                writeJSON(["error": "Projector or stage light not found"])
                return
            }
            writeJSON([
                "ok": true,
                "videoProjectors": buildProjectorArray(model: model),
            ])

        case ("POST", "/v1/millumin"):
            guard let model = activeModel else {
                statusBox.set(400)
                writeJSON(["error": "No document is currently open"])
                return
            }
            let action = (args["action"] as? String)?.lowercased() ?? "cue"
            switch action {
            case "import":
                guard let path = args["path"] as? String, !path.isEmpty else {
                    statusBox.set(400)
                    writeJSON(["error": "Missing 'path' to .millumin project"])
                    return
                }
                let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
                model.importMilluminProject(from: url)
            case "next":
                model.nextMilluminCue()
            case "prev", "previous":
                model.previousMilluminCue()
            default:
                if let idx = (args["index"] as? Int) ?? (args["index"] as? Double).map(Int.init) {
                    model.applyMilluminCue(at: idx)
                } else if let title = args["title"] as? String,
                          let idx = model.milluminCues.firstIndex(where: { $0.title.localizedCaseInsensitiveCompare(title) == .orderedSame }) {
                    model.applyMilluminCue(at: idx)
                }
            }
            writeJSON([
                "ok": true,
                "boardName": model.milluminBoardName ?? NSNull(),
                "activeCueIndex": model.activeMilluminCueIndex ?? NSNull(),
                "cueCount": model.milluminCues.count,
                "cues": model.milluminCues.enumerated().map { idx, cue in
                    ["index": idx, "title": cue.title, "transitionDuration": cue.transitionDuration] as [String: Any]
                },
            ])

        case ("POST", "/v1/section"):
            guard let model = activeModel else {
                statusBox.set(400)
                writeJSON(["error": "No document is currently open"])
                return
            }
            let enabled = args["enabled"] as? Bool
            var axis: Int? = (args["axis"] as? Int) ?? (args["axis"] as? Double).map(Int.init)
            if axis == nil, let axisStr = (args["axis"] as? String)?.lowercased() {
                axis = (axisStr == "x") ? 0 : (axisStr == "y" ? 1 : 2)
            }
            let pos = (args["position"] as? NSNumber)?.floatValue
            let inv = args["inverted"] as? Bool
            model.setSectionPlane(enabled: enabled, axis: axis, position: pos, inverted: inv)
            writeJSON([
                "ok": true,
                "enabled": model.sectionPlaneEnabled,
                "axis": ["x", "y", "z"][max(0, min(2, model.sectionPlaneAxis))],
                "position": model.sectionPlanePosition,
                "inverted": model.sectionPlaneInverted,
            ])

        case ("POST", "/v1/bookmark"), ("POST", "/v1/bookmarks"):
            guard let model = activeModel else {
                statusBox.set(400)
                writeJSON(["error": "No document is currently open"])
                return
            }
            let action = (args["action"] as? String)?.lowercased() ?? "add"
            let slow = (args["slow"] as? Bool) ?? false
            switch action {
            case "add":
                model.addCameraBookmark(name: args["name"] as? String)
            case "select":
                if let idx = (args["index"] as? Int) ?? (args["index"] as? Double).map(Int.init) {
                    model.selectCameraBookmark(at: idx, slow: slow)
                } else if let name = args["name"] as? String,
                          let idx = model.cameraBookmarks.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                    model.selectCameraBookmark(at: idx, slow: slow)
                }
            case "remove", "delete":
                if let idx = (args["index"] as? Int) ?? (args["index"] as? Double).map(Int.init) {
                    model.removeCameraBookmark(at: idx)
                }
            default:
                break
            }
            writeJSON([
                "ok": true,
                "bookmarks": model.cameraBookmarks.enumerated().map { idx, bm in
                    ["index": idx, "name": bm.name] as [String: Any]
                },
            ])

        case ("GET", "/v1/techsheet"), ("POST", "/v1/techsheet"):
            guard let model = activeModel else {
                statusBox.set(400)
                writeJSON(["error": "No document is currently open"])
                return
            }
            let fmt = (args["format"] as? String)?.lowercased() ?? "markdown"
            let content = (fmt == "csv") ? model.exportTechnicalSheetCSV() : model.exportTechnicalSheetMarkdown()
            if let savePath = args["path"] as? String, !savePath.isEmpty {
                let url = URL(fileURLWithPath: (savePath as NSString).expandingTildeInPath)
                do {
                    try content.write(to: url, atomically: true, encoding: .utf8)
                    writeJSON(["ok": true, "format": fmt, "path": url.path, "bytes": content.utf8.count])
                } catch {
                    statusBox.set(500)
                    writeJSON(["error": error.localizedDescription])
                }
            } else {
                writeJSON(["ok": true, "format": fmt, "content": content])
            }

        case ("POST", "/v1/project/save"):
            guard let model = activeModel else {
                statusBox.set(400)
                writeJSON(["error": "No document is currently open"])
                return
            }
            let targetURL: URL?
            if let path = args["path"] as? String, !path.isEmpty {
                var url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
                if url.pathExtension.lowercased() != "sskp" { url = url.appendingPathExtension("sskp") }
                targetURL = url
            } else {
                targetURL = model.sskpURL
            }
            guard let url = targetURL else {
                statusBox.set(400)
                writeJSON(["error": "Missing 'path' for .sskp project save"])
                return
            }
            let ok = model.writeSSKPProject(to: url)
            if !ok { statusBox.set(500) }
            writeJSON(["ok": ok, "path": url.path])

        case ("GET", "/v1/snapshot.png"):
            if let model = activeModel, model.isReady,
               let png = Snapshot.png(of: model.viewport.snapshot()) {
                contentTypeBox.set("image/png")
                box.set(png)
            } else {
                // Fallback: render synthetic model offscreen so snapshot tool always works even with no window open.
                let tempModel = DocumentModel()
                let scene = ViewportScene(model: SyntheticModel.cube())
                tempModel.present(scene, seconds: 0)
                if let png = Snapshot.png(of: tempModel.viewport.snapshot()) {
                    contentTypeBox.set("image/png")
                    box.set(png)
                } else {
                    statusBox.set(500)
                    writeJSON(["error": "Could not capture viewport snapshot"])
                }
            }

        case ("GET", "/v1/pdf"), ("POST", "/v1/pdf"):
            let targetModel: DocumentModel = {
                if let m = activeModel, m.isReady { return m }
                let temp = DocumentModel()
                temp.present(ViewportScene(model: SyntheticModel.cube()), seconds: 0)
                return temp
            }()
            let w = (args["width"] as? NSNumber)?.doubleValue
            let h = (args["height"] as? NSNumber)?.doubleValue
            let customSize: CGSize? = (w != nil && h != nil) ? CGSize(width: w!, height: h!) : nil
            guard let pdfData = targetModel.renderVectorPDF(pageSize: customSize) else {
                statusBox.set(500)
                writeJSON(["error": "Failed to generate vector PDF"])
                return
            }
            if let savePath = args["path"] as? String, !savePath.isEmpty {
                let url = URL(fileURLWithPath: (savePath as NSString).expandingTildeInPath)
                do {
                    try pdfData.write(to: url, options: .atomic)
                    writeJSON([
                        "ok": true,
                        "path": url.path,
                        "bytes": pdfData.count,
                        "vector": true,
                    ])
                } catch {
                    statusBox.set(500)
                    writeJSON(["error": error.localizedDescription])
                }
            } else {
                contentTypeBox.set("application/pdf")
                box.set(pdfData)
            }

        default:
            statusBox.set(404)
            writeJSON(["error": "not found", "path": path])
        }
    }

    // MARK: - Helpers & State Builders

    private func openDocumentAndWaitUntilReady(url: URL) async -> DocumentModel? {
        await withCheckedContinuation { continuation in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { doc, _, error in
                guard let skpDoc = doc as? SKPDocument, error == nil else {
                    continuation.resume(returning: nil)
                    return
                }
                Task { @MainActor in
                    let model = skpDoc.model
                    self.attachFeedbackIfNeeded(to: model)
                    let deadline = CFAbsoluteTimeGetCurrent() + 12.0
                    while !model.isReady && model.error == nil && CFAbsoluteTimeGetCurrent() < deadline {
                        try? await Task.sleep(nanoseconds: 40_000_000)
                    }
                    continuation.resume(returning: model)
                }
            }
        }
    }

    func applyCameraJSON(_ args: [String: Any], to model: DocumentModel) {
        model.performBatchedRemoteUpdate {
            if let action = (args["action"] as? String)?.lowercased() {
                switch action {
                case "reset": model.resetView()
                case "zoom_extents", "zoomextents", "frame": model.zoomExtents()
                case "level": model.levelCameraHorizon(animated: false)
                case "eye_height", "eyeheight":
                    let h = (args["eyeHeight"] as? Double).map(Float.init) ?? 1.70
                    model.setCameraEyeHeight(h)
                case "center":
                    model.centerCameraInModel()
                default: break
                }
            }
            if let viewStr = (args["standardView"] as? String)?.lowercased() ?? (args["view"] as? String)?.lowercased() {
                switch viewStr {
                case "iso": model.look(.iso)
                case "top", "dessus": model.look(.top)
                case "bottom", "dessous": model.look(.bottom)
                case "front", "face": model.look(.front)
                case "back", "arriere", "arrière": model.look(.back)
                case "left", "gauche": model.look(.left)
                case "right", "droite": model.look(.right)
                default: break
                }
            }
            if let persp = args["perspective"] as? Bool {
                model.setPerspective(persp)
            }
            if let fov = (args["fov"] as? Double).map(Float.init) ?? (args["fov"] as? Int).map(Float.init) {
                model.setCameraFOV(fov)
            }
            if let focal = (args["focalLengthMM"] as? Double).map(Float.init) ?? (args["focal"] as? Double).map(Float.init) {
                model.setCameraFocalLength(focal)
            }
            if let exp = (args["exposure"] as? Double).map(Float.init) {
                model.setCameraExposure(exp)
            }
            if let ortho = (args["orthoScale"] as? Double).map(Float.init) {
                model.setCameraOrthoScale(ortho)
            }
            if let speed = (args["speedScale"] as? Double).map(Float.init) ?? (args["speed"] as? Double).map(Float.init) {
                model.setCameraSpeedScale(speed)
            }

            var pos = model.viewport.cameraModelPosition
            var hasPosChange = false
            if let arr = args["position"] as? [Any], arr.count >= 3,
               let x = (arr[0] as? NSNumber)?.floatValue,
               let y = (arr[1] as? NSNumber)?.floatValue,
               let z = (arr[2] as? NSNumber)?.floatValue {
                pos = SIMD3<Float>(x, y, z)
                hasPosChange = true
            }
            if let x = (args["x"] as? NSNumber)?.floatValue { pos.x = x; hasPosChange = true }
            if let y = (args["y"] as? NSNumber)?.floatValue { pos.y = y; hasPosChange = true }
            if let z = (args["z"] as? NSNumber)?.floatValue { pos.z = z; hasPosChange = true }
            if hasPosChange {
                model.setCameraPosition(pos)
            }

            if let tgtArr = args["target"] as? [Any], tgtArr.count >= 3,
               let tx = (tgtArr[0] as? NSNumber)?.floatValue,
               let ty = (tgtArr[1] as? NSNumber)?.floatValue,
               let tz = (tgtArr[2] as? NSNumber)?.floatValue {
                model.setCameraTarget(SIMD3<Float>(tx, ty, tz), animated: false)
            }

            let yaw = (args["yaw"] as? NSNumber)?.floatValue
            let pitch = (args["pitch"] as? NSNumber)?.floatValue
            if yaw != nil || pitch != nil {
                model.setCameraOrientation(yawDegrees: yaw, pitchDegrees: pitch)
            }
            if let dist = (args["distance"] as? NSNumber)?.floatValue {
                model.setCameraDistance(dist)
            }
        }
    }

    func applyRenderingJSON(_ args: [String: Any], to model: DocumentModel) {
        model.performBatchedRemoteUpdate {
            if let styleStr = (args["style"] as? String)?.lowercased() {
                switch styleStr {
                case "textured", "pbr": model.setShadingStyle(.textured)
                case "clay", "blanc": model.setShadingStyle(.clay)
                case "xray", "x-ray": model.setShadingStyle(.xray)
                case "wireframe", "wire", "filaire": model.setShadingStyle(.wireframe)
                default: break
                }
            }
            if let edges = args["edges"] as? Bool, model.showsEdges != edges {
                model.toggleEdges()
            }
            if let grid = args["grid"] as? Bool, model.showsGrid != grid {
                model.toggleGrid()
            }
            if let shadows = args["shadows"] as? Bool, model.shadowsEnabled != shadows {
                model.toggleShadows()
            }
            if let ssao = (args["ssao"] as? NSNumber)?.floatValue {
                model.setAmbientOcclusionIntensity(ssao)
            }
            if let modeStr = (args["lightingMode"] as? String)?.lowercased() {
                if modeStr == "point" || modeStr == "omni" {
                    model.setLightingMode(.point)
                } else if modeStr == "sun" {
                    model.setLightingMode(.sun)
                }
            }
            let sunAz = (args["sunAzimuth"] as? NSNumber)?.floatValue
            let sunEl = (args["sunElevation"] as? NSNumber)?.floatValue
            if sunAz != nil || sunEl != nil {
                model.setSun(
                    azimuth: sunAz ?? model.sunAzimuthDegrees,
                    elevation: sunEl ?? model.sunElevationDegrees
                )
            }
            if let sunInt = (args["sunIntensity"] as? NSNumber)?.floatValue {
                model.setSunIntensity(sunInt)
            }
            if let ambInt = (args["ambientIntensity"] as? NSNumber)?.floatValue ?? (args["ambient"] as? NSNumber)?.floatValue {
                model.setAmbientIntensity(ambInt)
            }
            if let lpos = args["lightPosition"] as? [Any], lpos.count >= 3,
               let lx = (lpos[0] as? NSNumber)?.floatValue,
               let ly = (lpos[1] as? NSNumber)?.floatValue,
               let lz = (lpos[2] as? NSNumber)?.floatValue {
                if model.lightingMode != .point { model.setLightingMode(.point) }
                model.updateSelectedPointLight(position: SIMD3<Float>(lx, ly, lz))
            }
            if let lint = (args["lightIntensity"] as? NSNumber)?.floatValue {
                if model.lightingMode != .point { model.setLightingMode(.point) }
                model.updateSelectedPointLight(intensity: lint)
            }
            if let gizmo = args["lightGizmo"] as? Bool, model.showsPointLightGizmo != gizmo {
                model.togglePointLightGizmo()
            }
            if let bdStr = args["backdropStyle"] as? String,
               let bd = BackdropStyle.allCases.first(where: { $0.rawValue.lowercased() == bdStr.lowercased() }) {
                model.setBackdropStyle(bd)
            }
            if let rgb = args["backdropColor"] as? [Any], rgb.count >= 3,
               let r = (rgb[0] as? NSNumber)?.floatValue,
               let g = (rgb[1] as? NSNumber)?.floatValue,
               let b = (rgb[2] as? NSNumber)?.floatValue {
                model.setCustomBackdropColor(SIMD3<Float>(r, g, b))
            }
            if let frustumOnly = args["projectorsFrustumOnly"] as? Bool {
                model.setProjectorsFrustumOnly(frustumOnly)
            }
            if let photoSim = (args["photometricSimulation"] as? Bool ?? args["photometric"] as? Bool) {
                model.setPhotometricSimulation(photoSim)
            }
            if let refLux = (args["photometricReferenceLux"] as? NSNumber)?.floatValue ?? (args["referenceLux"] as? NSNumber)?.floatValue {
                model.setPhotometricReferenceLux(refLux)
            }
            if let syphonRes = (args["syphonOutputResolution"] as? String ?? args["syphonResolution"] as? String ?? args["syphonFormat"] as? String),
               let parsed = SyphonOutputResolution.parse(syphonRes) {
                model.setSyphonOutputResolution(parsed)
            }
            if let syphonOn = (args["syphonOutputEnabled"] as? Bool ?? args["syphon"] as? Bool) {
                model.setSyphonOutputEnabled(syphonOn)
            }
            if let heatmap = (args["coverageHeatmap"] as? Bool ?? args["projectorCoverageHeatmap"] as? Bool) {
                model.setProjectorCoverageHeatmap(heatmap)
            }
            if let shadowQ = (args["shadowQuality"] as? String)?.lowercased() {
                model.setShadowQuality(shadowQ != "low")
            }
            if let secOn = args["sectionPlaneEnabled"] as? Bool {
                model.setSectionPlane(enabled: secOn)
            }
        }
    }

    @discardableResult
    func applyProjectorJSON(_ args: [String: Any], to model: DocumentModel) -> Bool {
        var didFind = true
        model.performBatchedRemoteUpdate {
            let action = (args["action"] as? String)?.lowercased()
            let axisX = (args["axisX"] as? NSNumber)?.floatValue ?? 0

            if action == "add" {
                let specID = args["specID"] as? String
                let isStageLight = (args["isStageLight"] as? Bool) ?? false
                let chosenSpec: ProjectorSpec
                if let specID {
                    chosenSpec = ProjectorCatalog.spec(for: specID)
                } else {
                    chosenSpec = isStageLight ? .showtecPerformerProfileMini : .optomaZU920ST
                }
                model.addVideoProjector(spec: chosenSpec)
                let newIdx = model.videoProjectors.count - 1
                if model.videoProjectors.indices.contains(newIdx) {
                    applyProjectorFieldEdits(args, index: newIdx, to: model)
                }
                return
            }

            var targetIndex: Int? = (args["index"] as? Int) ?? (args["index"] as? Double).map(Int.init)
            if targetIndex == nil, let name = args["name"] as? String {
                targetIndex = model.videoProjectors.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame })
                if targetIndex == nil {
                    didFind = false
                    return
                }
            }
            let idx = targetIndex ?? model.selectedVideoProjectorIndex

            if action == "duplicate_symmetric" || action == "duplicatesymmetric" {
                guard model.videoProjectors.indices.contains(idx) else { didFind = false; return }
                model.selectVideoProjector(idx)
                model.duplicateSelectedProjectorSymmetricAcrossStage(axisX: axisX)
                return
            }
            if action == "mirror" || action == "symmetric" {
                guard model.videoProjectors.indices.contains(idx) else { didFind = false; return }
                model.selectVideoProjector(idx)
                model.mirrorSelectedProjectorsAcrossStage(axisX: axisX)
                return
            }
            if action == "remove" || action == "delete" {
                guard model.videoProjectors.indices.contains(idx) else { didFind = false; return }
                model.removeVideoProjector(idx)
                return
            }
            if action == "select" {
                guard model.videoProjectors.indices.contains(idx) else { didFind = false; return }
                model.selectVideoProjector(idx)
                return
            }
            if action == "look_through" || action == "lookthrough" {
                guard model.videoProjectors.indices.contains(idx) else { didFind = false; return }
                model.selectVideoProjector(idx)
                model.lookThroughSelectedProjector()
                return
            }
            if action == "aim_down" || action == "douche" {
                guard model.videoProjectors.indices.contains(idx) else { didFind = false; return }
                model.selectVideoProjector(idx)
                model.aimSelectedProjectorStraightDown()
                return
            }

            guard model.videoProjectors.indices.contains(idx) else { didFind = false; return }
            applyProjectorFieldEdits(args, index: idx, to: model)
        }
        return didFind
    }

    private func applyProjectorFieldEdits(_ args: [String: Any], index idx: Int, to model: DocumentModel) {
        model.recordUndoable(L("Modification VP", "Modify VP")) {
            if let specID = args["specID"] as? String, !specID.isEmpty {
                let s = ProjectorCatalog.spec(for: specID)
                model.videoProjectors[idx].specID = s.id
            }
            if let pos = args["position"] as? [NSNumber], pos.count >= 3 {
                model.videoProjectors[idx].position = SIMD3<Float>(pos[0].floatValue, pos[1].floatValue, pos[2].floatValue)
            }
            if let tgt = args["target"] as? [NSNumber], tgt.count >= 3 {
                model.videoProjectors[idx].target = SIMD3<Float>(tgt[0].floatValue, tgt[1].floatValue, tgt[2].floatValue)
            }
            if let pan = (args["panDegrees"] as? NSNumber)?.floatValue ?? (args["pan"] as? NSNumber)?.floatValue {
                let tilt = (args["tiltDegrees"] as? NSNumber)?.floatValue ?? (args["tilt"] as? NSNumber)?.floatValue ?? model.videoProjectors[idx].tiltDegrees
                model.videoProjectors[idx].setPanTilt(panDegrees: pan, tiltDegrees: tilt)
            } else if let tilt = (args["tiltDegrees"] as? NSNumber)?.floatValue ?? (args["tilt"] as? NSNumber)?.floatValue {
                model.videoProjectors[idx].setPanTilt(panDegrees: model.videoProjectors[idx].panDegrees, tiltDegrees: tilt)
            }
            if let shiftH = (args["lensShiftH"] as? NSNumber)?.floatValue {
                model.videoProjectors[idx].lensShiftH = shiftH
            }
            if let shiftV = (args["lensShiftV"] as? NSNumber)?.floatValue {
                model.videoProjectors[idx].lensShiftV = shiftV
            }
            if let roll = (args["rollDegrees"] as? NSNumber)?.floatValue ?? (args["roll"] as? NSNumber)?.floatValue {
                model.videoProjectors[idx].rollDegrees = roll
            }
            if let tr = (args["throwRatio"] as? NSNumber)?.floatValue {
                model.videoProjectors[idx].throwRatio = tr
            }
            if let beam = (args["beamAngleDegrees"] as? NSNumber)?.floatValue {
                model.videoProjectors[idx].beamAngleDegrees = beam
            }
            if let newName = args["newName"] as? String, !newName.isEmpty {
                model.videoProjectors[idx].name = newName
            }
            if let patStr = args["pattern"] as? String, let pat = ProjectionPattern(rawValue: patStr) {
                model.videoProjectors[idx].pattern = pat
            }
            if let imgPath = args["customImagePath"] as? String {
                model.videoProjectors[idx].customImagePath = imgPath.isEmpty ? nil : imgPath
            }
            if let enabled = args["isEnabled"] as? Bool {
                model.videoProjectors[idx].isEnabled = enabled
            }
            if let showsFrustum = args["showsFrustum"] as? Bool {
                model.videoProjectors[idx].showsFrustum = showsFrustum
            }
            if let intensity = (args["intensity"] as? NSNumber)?.floatValue {
                model.videoProjectors[idx].intensity = intensity
            }
            if let reverb = (args["reverbIntensity"] as? NSNumber)?.floatValue {
                model.videoProjectors[idx].reverbIntensity = reverb
            }
            if let rgb = args["lightColor"] as? [NSNumber], rgb.count >= 3 {
                model.videoProjectors[idx].lightColor = SIMD3<Float>(rgb[0].floatValue, rgb[1].floatValue, rgb[2].floatValue)
            }
            if let w = (args["whiteChannel"] as? NSNumber)?.floatValue {
                model.videoProjectors[idx].whiteChannel = w
            }
            if let soft = (args["edgeSoftness"] as? NSNumber)?.floatValue {
                model.videoProjectors[idx].edgeSoftness = soft
            }
            if let sh = args["shutters"] as? [NSNumber], sh.count >= 4 {
                model.videoProjectors[idx].shutterLeft = sh[0].floatValue
                model.videoProjectors[idx].shutterRight = sh[1].floatValue
                model.videoProjectors[idx].shutterTop = sh[2].floatValue
                model.videoProjectors[idx].shutterBottom = sh[3].floatValue
            }
            if let bl = args["blend"] as? [NSNumber], bl.count >= 4 {
                model.videoProjectors[idx].blendLeft = bl[0].floatValue
                model.videoProjectors[idx].blendRight = bl[1].floatValue
                model.videoProjectors[idx].blendTop = bl[2].floatValue
                model.videoProjectors[idx].blendBottom = bl[3].floatValue
                if bl.count >= 5 { model.videoProjectors[idx].blendGamma = bl[4].floatValue }
            }
            if let bg = (args["blendGamma"] as? NSNumber)?.floatValue {
                model.videoProjectors[idx].blendGamma = bg
            }
            if let uni = (args["dmxUniverse"] as? NSNumber)?.intValue {
                model.videoProjectors[idx].dmxUniverse = uni
            }
            if let ch = (args["dmxChannel"] as? NSNumber)?.intValue {
                model.videoProjectors[idx].dmxChannel = ch
            }
            if let dm = args["dmxMode"] as? String, !dm.isEmpty {
                model.videoProjectors[idx].dmxMode = dm
            }
            model.videoProjectors[idx].sanitize()
            model.syncProjectorsToScene()
        }
    }

    private func buildProjectorArray(model: DocumentModel?) -> [[String: Any]] {
        (model?.videoProjectors ?? []).enumerated().map { (idx, p) in
            let surfaceDist = model?.actualSurfaceDistance(for: p)
            let evalDist = surfaceDist ?? p.throwDistance
            return [
                "index": idx,
                "name": p.name,
                "specID": p.specID,
                "model": p.spec.displayName,
                "lumens": p.spec.lumens,
                "effectiveLumens": p.effectiveLumens,
                "isEnabled": p.isEnabled,
                "position": [p.position.x, p.position.y, p.position.z],
                "target": [p.target.x, p.target.y, p.target.z],
                "rollDegrees": p.rollDegrees,
                "throwRatio": p.throwRatio,
                "throwDistance": p.throwDistance,
                "lensShiftH": p.lensShiftH,
                "lensShiftV": p.lensShiftV,
                "surfaceDistance": surfaceDist ?? NSNull(),
                "projectedWidth": p.projectedWidth(atDistance: evalDist),
                "projectedHeight": p.projectedHeight(atDistance: evalDist),
                "projectedAreaM2": p.projectedArea(atDistance: evalDist),
                "projectedDiagonalM": p.projectedDiagonal(atDistance: evalDist),
                "pixelPitchMM": p.pixelPitchMM(atDistance: evalDist),
                "pixelsPerMeter": p.pixelsPerMeter(atDistance: evalDist),
                "beamAngleDegrees": p.beamAngleDegrees,
                "illuminanceLux": p.illuminanceLux(atDistance: evalDist),
                "luminanceNits": p.surfaceLuminanceNits(atDistance: evalDist),
                "lensTransmission": p.lensTransmission,
                "intensity": p.intensity,
                "reverbIntensity": p.reverbIntensity,
                "pattern": p.pattern.rawValue,
                "showsFrustum": p.showsFrustum,
                "isStageLight": p.isStageLight,
                "lightColor": [p.lightColor.x, p.lightColor.y, p.lightColor.z],
                "whiteChannel": p.whiteChannel,
                "edgeSoftness": p.edgeSoftness,
                "shutters": [p.shutterLeft, p.shutterRight, p.shutterTop, p.shutterBottom],
                "blend": [p.blendLeft, p.blendRight, p.blendTop, p.blendBottom, p.blendGamma],
                "dmxUniverse": p.dmxUniverse,
                "dmxChannel": p.dmxChannel,
                "dmxMode": p.dmxMode,
                "oflFixtureID": p.oflFixtureID ?? NSNull(),
                "oflModeName": p.oflModeName ?? NSNull(),
                "isSelected": model?.selectedVideoProjectorIndices.contains(idx) ?? false,
            ] as [String: Any]
        }
    }

    func buildProfileDictionary() -> [String: Any] {
        let stats = FrameProfiler.shared.copyStats()
        return [
            "enabled": FrameProfiler.shared.isEnabled,
            "fpsLastSecond": FrameProfiler.shared.framesInLastSecond(),
            "displayFPS": FrameProfiler.shared.profilerDisplayFPS(),
            "windowFrames": FrameProfiler.ringFrames,
            "markdown": FrameProfiler.shared.markdownTable(),
            "zones": stats.map { s in
                [
                    "name": s.name,
                    "lastMs": s.lastMs,
                    "p50Ms": s.p50Ms,
                    "p95Ms": s.p95Ms,
                    "maxMs": s.maxMs,
                    "samples": s.samples,
                ] as [String: Any]
            },
        ]
    }

    func buildCameraDictionary(model: DocumentModel?) -> [String: Any] {
        guard let model else {
            return ["ready": false]
        }
        let pos = model.cameraPosition
        let tgt = model.cameraTarget
        return [
            "ready": model.isReady,
            "isPerspective": model.isPerspective,
            "position": [pos.x, pos.y, pos.z],
            "target": [tgt.x, tgt.y, tgt.z],
            "yawDegrees": model.cameraYawDegrees,
            "pitchDegrees": model.cameraPitchDegrees,
            "distance": model.cameraDistance,
            "fovDegrees": model.cameraFOV,
            "focalLengthMM": model.cameraFocalLengthMM,
            "exposureEV": model.cameraExposure,
            "orthoScale": model.cameraOrthoScale,
            "speedScale": model.cameraSpeedScale,
        ]
    }

    func buildRenderingDictionary(model: DocumentModel?) -> [String: Any] {
        guard let model else { return [:] }
        let light = model.selectedPointLight
        return [
            "shadingStyle": model.shadingStyle.rawValue,
            "showsEdges": model.showsEdges,
            "showsGrid": model.showsGrid,
            "shadowsEnabled": model.shadowsEnabled,
            "ambientOcclusionEnabled": model.ambientOcclusionEnabled,
            "ambientOcclusionIntensity": model.ambientOcclusionIntensity,
            "lightingMode": model.lightingMode.rawValue,
            "ambientIntensity": model.ambientIntensity,
            "sunAzimuthDegrees": model.sunAzimuthDegrees,
            "sunElevationDegrees": model.sunElevationDegrees,
            "sunIntensity": model.sunIntensity,
            "pointLightCount": model.pointLights.count,
            "selectedPointLight": light.map {
                [
                    "name": $0.name,
                    "position": [$0.position.x, $0.position.y, $0.position.z],
                    "intensity": $0.intensity,
                    "isFromScene": $0.isFromScene,
                ] as [String: Any]
            } ?? NSNull(),
            "showsPointLightGizmo": model.showsPointLightGizmo,
            "projectorsFrustumOnly": model.projectorsFrustumOnly,
            "photometricSimulation": model.photometricSimulation,
            "photometricReferenceLux": model.photometricReferenceLux,
            "projectorCoverageHeatmap": model.projectorCoverageHeatmap,
            "shadowQuality": model.shadowQualityIsHigh ? "high" : "low",
            "sectionPlane": [
                "enabled": model.sectionPlaneEnabled,
                "axis": ["x", "y", "z"][max(0, min(2, model.sectionPlaneAxis))],
                "position": model.sectionPlanePosition,
                "inverted": model.sectionPlaneInverted,
            ] as [String: Any],
            "syphonOutputEnabled": model.syphonOutputEnabled,
            "syphonOutputResolution": model.syphonOutputResolution.rawValue,
            "backdropStyle": model.backdropStyle.rawValue,
            "customBackdropColor": [model.customBackdropColor.x, model.customBackdropColor.y, model.customBackdropColor.z],
        ]
    }

    func buildStateDictionary(for specificModel: DocumentModel? = nil) -> [String: Any] {
        let model = specificModel ?? activeModel
        let skp = model?.skp
        let size = model?.visibleSize ?? skp?.size ?? .zero
        return [
            "app": "SimpleSKP",
            "version": AppVersion.current.version,
            "build": AppVersion.current.build ?? "",
            "oscInPort": Int(oscInPort),
            "oscOutHost": Preferences.oscOutHost,
            "oscOutPort": Int(Preferences.oscOutPort),
            "oscFeedbackEnabled": Preferences.oscFeedbackEnabled,
            "apiPort": Int(httpPort),
            "hasDocument": model != nil,
            "isReady": model?.isReady ?? false,
            "filePath": model?.info?.url.path ?? skp?.fileInfo.url.path ?? "",
            "versionLabel": model?.info?.versionLabel ?? skp?.fileInfo.versionLabel ?? "",
            "statusText": model?.statusText ?? L("Aucun fichier ouvert", "No file open"),
            "dimensionsMetres": [size.x, size.y, size.z],
            "boundsMin": skp.map { [$0.boundsMin.x, $0.boundsMin.y, $0.boundsMin.z] } ?? [0, 0, 0],
            "boundsMax": skp.map { [$0.boundsMax.x, $0.boundsMax.y, $0.boundsMax.z] } ?? [0, 0, 0],
            "stats": [
                "faces": skp?.stats.faces ?? 0,
                "edges": skp?.stats.edges ?? 0,
                "instances": skp?.stats.instances ?? 0,
                "materials": skp?.materials.count ?? 0,
            ],
            "camera": buildCameraDictionary(model: model),
            "rendering": buildRenderingDictionary(model: model),
            "videoProjectors": (model?.videoProjectors ?? []).enumerated().map { (idx, p) in
                let surfaceDist = model?.actualSurfaceDistance(for: p)
                let evalDist = surfaceDist ?? p.throwDistance
                return [
                    "index": idx,
                    "name": p.name,
                    "specID": p.specID,
                    "model": p.spec.displayName,
                    "lumens": p.spec.lumens,
                    "effectiveLumens": p.effectiveLumens,
                    "isEnabled": p.isEnabled,
                    "position": [p.position.x, p.position.y, p.position.z],
                    "target": [p.target.x, p.target.y, p.target.z],
                    "rollDegrees": p.rollDegrees,
                    "throwRatio": p.throwRatio,
                    "throwDistance": p.throwDistance,
                    "lensShiftH": p.lensShiftH,
                    "lensShiftV": p.lensShiftV,
                    "surfaceDistance": surfaceDist ?? NSNull(),
                    "projectedWidth": p.projectedWidth(atDistance: evalDist),
                    "projectedHeight": p.projectedHeight(atDistance: evalDist),
                    "projectedAreaM2": p.projectedArea(atDistance: evalDist),
                    "projectedDiagonalM": p.projectedDiagonal(atDistance: evalDist),
                    "pixelPitchMM": p.pixelPitchMM(atDistance: evalDist),
                    "pixelsPerMeter": p.pixelsPerMeter(atDistance: evalDist),
                    "beamAngleDegrees": p.beamAngleDegrees,
                    "illuminanceLux": p.illuminanceLux(atDistance: evalDist),
                    "luminanceNits": p.surfaceLuminanceNits(atDistance: evalDist),
                    "lensTransmission": p.lensTransmission,
                    "intensity": p.intensity,
                    "reverbIntensity": p.reverbIntensity,
                    "pattern": p.pattern.rawValue,
                    "showsFrustum": p.showsFrustum,
                    "isStageLight": p.isStageLight,
                    "lightColor": [p.lightColor.x, p.lightColor.y, p.lightColor.z],
                    "whiteChannel": p.whiteChannel,
                    "edgeSoftness": p.edgeSoftness,
                    "shutters": [p.shutterLeft, p.shutterRight, p.shutterTop, p.shutterBottom],
                    "blend": [p.blendLeft, p.blendRight, p.blendTop, p.blendBottom, p.blendGamma],
                    "dmxUniverse": p.dmxUniverse,
                    "dmxChannel": p.dmxChannel,
                    "dmxMode": p.dmxMode,
                    "oflFixtureID": p.oflFixtureID ?? NSNull(),
                    "oflModeName": p.oflModeName ?? NSNull(),
                    "isSelected": model?.selectedVideoProjectorIndices.contains(idx) ?? false,
                ] as [String: Any]
            },
            "selectedScene": model?.selectedScene ?? NSNull(),
            "scenes": (skp?.scenes ?? []).enumerated().map { idx, sc in
                [
                    "index": idx,
                    "name": sc.name,
                    "hasCamera": sc.camera != nil,
                    "selected": model?.selectedScene == idx,
                ] as [String: Any]
            },
            "layers": (skp?.layers ?? []).enumerated().map { idx, layer in
                [
                    "index": idx,
                    "name": layer.name,
                    "visible": (model?.layerVisible.indices.contains(idx) == true) ? model!.layerVisible[idx] : layer.isVisible,
                ] as [String: Any]
            },
            "layerGroups": (skp?.layerGroups ?? []).filter { !$0.isSingleLayer }.map { group in
                [
                    "id": group.id,
                    "name": group.name,
                    "layerIndices": group.layerIndices,
                    "visibleCount": model?.visibleCount(in: group) ?? group.layerIndices.count,
                    "totalCount": group.layerIndices.count,
                ] as [String: Any]
            },
        ]
    }

    func buildHelpDictionary() -> [String: Any] {
        [
            "app": "SimpleSKP",
            "oscInPort": Int(oscInPort),
            "oscOutPort": Int(Preferences.oscOutPort),
            "apiPort": Int(httpPort),
            "bonjourServices": ["_oscjson._tcp.", "_osc._udp."],
            "httpEndpoints": [
                "GET /?HOST_INFO (OSCQuery host info for OSCScore)",
                "GET / (OSCQuery full parameter namespace for OSCScore)",
                "GET /v1/state",
                "GET /v1/help",
                "GET /v1/camera",
                "POST /v1/camera {\"position\":[x,y,z],\"target\":[tx,ty,tz],\"yaw\":0,\"pitch\":-15,\"distance\":25,\"fov\":35,\"focalLengthMM\":38,\"exposure\":-0.62,\"perspective\":true,\"action\":\"reset|zoom_extents|level|eye_height|center\"}",
                "POST /v1/open {\"path\":\"/path/to/model.skp\"}",
                "POST /v1/scene {\"index\":0, \"name\":\"Scene 1\", \"action\":\"next|prev\"}",
                "POST /v1/layers {\"all\":true, \"solo\":0, \"index\":1, \"visible\":false}",
                "POST /v1/rendering {\"style\":\"textured|clay|xray|wireframe\",\"edges\":true,\"grid\":false,\"shadows\":true,\"shadowQuality\":\"high|low\",\"ssao\":0.7,\"lightingMode\":\"sun|point\",\"sunAzimuth\":-135,\"sunElevation\":45,\"lightPosition\":[x,y,z],\"lightIntensity\":1.0,\"backdropStyle\":\"architecturalSky|studioDark|warmPaper|customColor\",\"backdropColor\":[r,g,b],\"photometricSimulation\":true,\"photometricReferenceLux\":250,\"coverageHeatmap\":false,\"projectorsFrustumOnly\":false,\"syphonOutputEnabled\":false,\"syphonOutputResolution\":\"1080p\"}",
                "POST /v1/projector {\"action\":\"add|remove|select|look_through|aim_down|mirror|duplicate_symmetric|compatible_lenses\",\"index\":0,\"name\":\"VP 1\",\"specID\":\"optoma-zu920st\",\"position\":[x,y,z],\"target\":[tx,ty,tz],\"throwRatio\":0.7,\"lensShiftH\":0,\"lensShiftV\":0,\"rollDegrees\":0,\"intensity\":1.0,\"lightColor\":[r,g,b],\"whiteChannel\":0,\"shutters\":[l,r,t,b],\"blend\":[l,r,t,b,gamma],\"dmxUniverse\":0,\"dmxChannel\":1}",
                "POST /v1/millumin {\"action\":\"import|cue|next|prev\",\"path\":\"/path/to/show.millumin\",\"index\":0}",
                "POST /v1/section {\"enabled\":true,\"axis\":\"x|y|z\",\"position\":6.0,\"inverted\":false}",
                "POST /v1/bookmark {\"action\":\"add|select|remove\",\"name\":\"FOH\",\"index\":0,\"slow\":false}",
                "GET/POST /v1/techsheet {\"format\":\"markdown|csv\",\"path\":\"/optional/output.md\"}",
                "POST /v1/project/save {\"path\":\"/path/to/project.sskp\"}",
                "GET /v1/snapshot.png",
                "GET/POST /v1/pdf {\"path\":\"/optional/output.pdf\",\"width\":1190,\"height\":842}",
                "GET/POST /v1/profile {\"enabled\":true,\"reset\":false}",
            ],
            "oscAddresses": oscQueryParameters().map { "\($0.path) [\($0.typeTag)] — \($0.description)" },
        ]
    }
}
