import AppKit
import QuartzCore
import SceneKit
import SimpleSKPCore

// Feel of the navigation (D6 / D12 / D20).
/// Orbit (left drag, two fingers): degrees of turn per point.
let orbitDegreesPerPoint: Float = 0.4
/// Look around (right drag, free fly): degrees per point of mouse motion.
let lookDegreesPerPoint: Float = 0.15

/// Trajectoire caméra complète d'Hermite quintique à jerk minimal ($C^2$) en espace modèle Z-up.
private struct QuinticHermiteGlide {
    let from: CameraRig.Pose
    let to: CameraRig.Pose
    let toScale: Double
    let posX: QuinticHermiteScalar
    let posY: QuinticHermiteScalar
    let posZ: QuinticHermiteScalar
    let yaw: QuinticHermiteScalar
    let pitch: QuinticHermiteScalar
    let distance: QuinticHermiteScalar
    let logScale: QuinticHermiteScalar
    var elapsed: Float = 0
    let duration: Float

    init(
        from: CameraRig.Pose,
        to: CameraRig.Pose,
        fromScale: Double,
        toScale: Double,
        linearVelocity: SIMD3<Float>,
        linearAcceleration: SIMD3<Float>,
        angularVelocity: SIMD2<Float>,
        angularAcceleration: SIMD2<Float>,
        distanceVelocity: Float,
        distanceAcceleration: Float,
        scaleLogVelocity: Float,
        scaleLogAcceleration: Float,
        duration: Float
    ) {
        let T = max(duration, 1e-4)
        var dyaw = remainder(to.yaw - from.yaw, 2 * .pi)
        if !dyaw.isFinite { dyaw = 0 }
        let safeFromScale = Float(max(fromScale, 1e-4))
        let safeToScale = Float(max(toScale, 1e-4))

        self.from = from
        self.to = to
        self.toScale = toScale
        self.duration = T
        self.posX = QuinticHermiteScalar(from: from.position.x, to: to.position.x, v0: linearVelocity.x, a0: linearAcceleration.x, duration: T)
        self.posY = QuinticHermiteScalar(from: from.position.y, to: to.position.y, v0: linearVelocity.y, a0: linearAcceleration.y, duration: T)
        self.posZ = QuinticHermiteScalar(from: from.position.z, to: to.position.z, v0: linearVelocity.z, a0: linearAcceleration.z, duration: T)
        self.yaw = QuinticHermiteScalar(from: from.yaw, to: from.yaw + dyaw, v0: angularVelocity.x, a0: angularAcceleration.x, duration: T)
        self.pitch = QuinticHermiteScalar(from: from.pitch, to: to.pitch, v0: angularVelocity.y, a0: angularAcceleration.y, duration: T)
        self.distance = QuinticHermiteScalar(from: from.distance, to: to.distance, v0: distanceVelocity, a0: distanceAcceleration, duration: T)
        self.logScale = QuinticHermiteScalar(from: log(safeFromScale), to: log(safeToScale), v0: scaleLogVelocity, a0: scaleLogAcceleration, duration: T)
    }

    func sample(at time: Float) -> (
        pose: CameraRig.Pose,
        scale: Double,
        linearVelocity: SIMD3<Float>,
        linearAcceleration: SIMD3<Float>,
        angularVelocity: SIMD2<Float>,
        angularAcceleration: SIMD2<Float>,
        distanceVelocity: Float,
        distanceAcceleration: Float,
        scaleLogVelocity: Float,
        scaleLogAcceleration: Float
    ) {
        if time >= duration {
            return (to, toScale, .zero, .zero, .zero, .zero, 0, 0, 0, 0)
        }
        let sx = posX.evaluate(elapsed: time)
        let sy = posY.evaluate(elapsed: time)
        let sz = posZ.evaluate(elapsed: time)
        let syaw = yaw.evaluate(elapsed: time)
        let spitch = pitch.evaluate(elapsed: time)
        let sdist = distance.evaluate(elapsed: time)
        let sscale = logScale.evaluate(elapsed: time)

        let p = CameraRig.Pose(
            position: SIMD3<Float>(sx.value, sy.value, sz.value),
            yaw: syaw.value,
            pitch: spitch.value,
            distance: max(1e-3, sdist.value)
        )
        return (
            pose: p,
            scale: Double(exp(sscale.value)),
            linearVelocity: SIMD3<Float>(sx.velocity, sy.velocity, sz.velocity),
            linearAcceleration: SIMD3<Float>(sx.acceleration, sy.acceleration, sz.acceleration),
            angularVelocity: SIMD2<Float>(syaw.velocity, spitch.velocity),
            angularAcceleration: SIMD2<Float>(syaw.acceleration, spitch.acceleration),
            distanceVelocity: sdist.velocity,
            distanceAcceleration: sdist.acceleration,
            scaleLogVelocity: sscale.velocity,
            scaleLogAcceleration: sscale.acceleration
        )
    }
}

/// The one camera of a viewport (D6 / D12 / D20): an eye in model space (metres, Z up), a yaw around Z, a pitch, and
/// the distance to the orbit target straight ahead. No roll: the horizon stays level. Every change is written to the
/// SceneKit node (parented under the model root); a 60–120 Hz ProMotion timer runs only while `isMoving` is true (`0 %` CPU idle).
@MainActor
public final class CameraRig {
    nonisolated public static let defaultGlideDuration: Float = 0.35
    nonisolated public static let slowGlideDuration: Float = 3.5

    private static let orbitCoastServoOmega: Float = 18.8
    private static let panCoastServoOmega: Float = 16.0
    private static let zoomDragOmega: Float = 14.5
    private static let zoomFastDragOmega: Float = 19.5
    private static let coastSettleEpsilon: Float = 4e-3
    private static let servoSettleEpsilon: Float = 1.2e-3

    public struct Pose: Equatable, Sendable {
        public var position = SIMD3<Float>(0, 0, 0)
        public var yaw: Float = 0
        public var pitch: Float = 0
        public var distance: Float = 1

        public init(
            position: SIMD3<Float> = SIMD3<Float>(0, 0, 0),
            yaw: Float = 0,
            pitch: Float = 0,
            distance: Float = 1
        ) {
            self.position = position
            self.yaw = yaw
            self.pitch = pitch
            self.distance = distance
        }

        public var forward: SIMD3<Float> { SIMD3(cos(pitch) * cos(yaw), cos(pitch) * sin(yaw), sin(pitch)) }
        public var right: SIMD3<Float> { SIMD3(sin(yaw), -cos(yaw), 0) }
        public var up: SIMD3<Float> { simd_cross(right, forward) }
        public var target: SIMD3<Float> { position + forward * distance }
        /// Camera axes in model space (SceneKit cameras look down their −Z).
        public var basis: simd_float3x3 { simd_float3x3(right, up, -forward) }
    }

    /// Movement keys by physical position (`keyCode`): ZQSD on AZERTY is WASD on QWERTY.
    static let forwardKeys: Set<UInt16> = [13, 126], backKeys: Set<UInt16> = [1, 125]
    static let leftKeys: Set<UInt16> = [0, 123], rightKeys: Set<UInt16> = [2, 124]
    static let upKeys: Set<UInt16> = [49, 14], downKeys: Set<UInt16> = [8]
    static let moveKeys = forwardKeys.union(backKeys).union(leftKeys).union(rightKeys).union(upKeys).union(downKeys)

    let node: SCNNode
    var onChange: () -> Void = {}
    private var batchDepth = 0
    private var hasPendingWrite = false
    public var pose = Pose() {
        didSet {
            if batchDepth > 0 {
                hasPendingWrite = true
            } else {
                write()
            }
        }
    }
    /// Orbit centre of the current drag or inertia (model space); nil = the target.
    public var pivot: SIMD3<Float>?

    public var keys: Set<UInt16> = [] {
        didSet {
            if !keys.isDisjoint(with: Self.moveKeys) {
                interruptGlidePreservingMomentum()
            }
            startTicking()
        }
    }
    public var fast = false
    /// When `true` (2D CAD plan), orbit is restricted to in-plane rotation around Z (`pitch = -π/2`) and keyboard arrows pan in the 2D plane.
    public var is2DMode = false
    /// Enabled automatically when `ViewportView` is hosted in a live `NSWindow` so keyboard movement ramps smoothly in $C^2$.
    /// Kept `false` by default on unhosted test views so synthetic `step(dt: 1.0)` & instant `keyUp` assertions remain deterministic.
    public var usesSmoothKeyboardServo = false

    /// Metres per second of the movement keys: from the model's size, times what the wheel chose while looking.
    public var baseSpeed: Float = 1
    public var speedScale: Float = 1
    public var speed: Float { baseSpeed * speedScale * (fast ? 4 : 1) }

    // MARK: - SpaceNavigator / SpaceMouse State (Z-up)

    public private(set) var spaceMouseAxes: SpaceMouseAxes = .zero
    public var spaceMouseFast: Bool = false
    public var spaceMouseOrbitOverride: Bool = false
    public var spaceMouseMode: SpaceMouseMode = .orbit

    /// Azimut autour de `+Z` autour de `target` (`~0.52 rad/s`, `× 3.4` avec `⇧ Maj`).
    public var spaceMouseOrbitAzimuthSpeed: Float = 0.52
    /// Élévation verticale autour de `target` (`~0.42 rad/s`, `× 3.4` avec `⇧ Maj`).
    public var spaceMouseOrbitElevationSpeed: Float = 0.42
    /// Zoom radial logarithmique $C^2$ (`~0.28 /s`, `× 3.5` avec `⇧ Maj`), piloté par `forward` et `-yaw`.
    public var spaceMouseOrbitZoomRate: Float = 0.28
    /// Vitesse angulaire en mode Survol libre `6D` (`~0.42 rad/s`, `× 2.8` avec `⇧ Maj`).
    public var spaceMouseAngularSpeed: Float = 0.42

    public var effectiveSpaceMouseMode: SpaceMouseMode {
        guard spaceMouseOrbitOverride else { return spaceMouseMode }
        return spaceMouseMode == .orbit ? .cameraFly : .orbit
    }

    // MARK: - DualShock 4 / DualSense State (Z-up)

    public private(set) var dualShockAnalog: DualShockAnalogState = .zero
    public var dualShockLayer: DualShockControlLayer = .cameraOrbit
    public var dualShockSpeedGear: DualShockSpeedGear = .normal

    /// Azimut horizontal autour de `+Z` en mode `PS4·ORB` (`~0.85 rad/s` en allure normale).
    public var dualShockOrbitAzimuthSpeed: Float = 0.85
    /// Élévation verticale autour de `target` en mode `PS4·ORB` (`~0.68 rad/s` en allure normale).
    public var dualShockOrbitElevationSpeed: Float = 0.68
    /// Zoom radial logarithmique vers `target` en mode `PS4·ORB` (`~0.65 /s` en allure normale).
    public var dualShockOrbitZoomRate: Float = 0.65
    /// Vitesse angulaire tête `(yaw, pitch)` en mode `PS4·6D` (`~1.05 rad/s` en allure normale).
    public var dualShockAngularSpeed: Float = 1.05
    /// Vitesse logarithmique de focale optique `Croix ↑/↓` (`~0.55 /s` en allure normale).
    public var dualShockFOVLogRate: Float = 0.55
    /// Gain du gyroscope maintenu sur embrayage `PS` (`rad/s` caméra par `rad/s` manette).
    public var dualShockGyroSensitivity: Float = 0.48

    // MARK: - $C^2$ Channels & Servos

    private var pendingOrbitSpin = SIMD2<Float>.zero
    private var lastOrbitTime: TimeInterval?
    private var orbitCoastServo = C2VelocityServo<SIMD2<Float>>()

    private var pendingPanVelocity = SIMD3<Float>.zero
    private var lastPanTime: TimeInterval?
    private var panCoastServo = C2VelocityServo<SIMD3<Float>>()

    private var zoomChannel = C2PointerChannel<Float>(omega: CameraRig.zoomDragOmega)
    private var zoomInertiaPoint: CGPoint = .zero
    var onZoomInertiaStep: ((Float, CGPoint) -> Void)?
    var onFOVLogStep: ((Float) -> Void)?

    private var fineTouchOrbitChannel = C2PointerChannel<SIMD2<Float>>(omega: 18.0)

    private var keyboardServo = C2VelocityServo<SIMD3<Float>>()
    private var spaceMouseLinearServo = C2VelocityServo<SIMD3<Float>>()
    private var spaceMouseAngularServo = C2VelocityServo<SIMD2<Float>>()
    private var spaceMouseOrbitServo = C2VelocityServo<SIMD2<Float>>()
    private var spaceMouseZoomServo = C2VelocityServo<Float>()

    private var dualShockLinearServo = C2VelocityServo<SIMD3<Float>>()
    private var dualShockAngularServo = C2VelocityServo<SIMD2<Float>>()
    private var dualShockOrbitServo = C2VelocityServo<SIMD2<Float>>()
    private var dualShockZoomServo = C2VelocityServo<Float>()
    private var dualShockFOVServo = C2VelocityServo<Float>()

    private var glideState: QuinticHermiteGlide?
    private var timer: Timer?
    private var lastTick: CFTimeInterval = 0

    // Instantaneous kinematic telemetry (exposed for $C^2$ continuity verification & smooth glide handoffs)
    public private(set) var lastLinearVelocity: SIMD3<Float> = .zero
    public private(set) var lastLinearAcceleration: SIMD3<Float> = .zero
    public private(set) var lastAngularVelocity: SIMD2<Float> = .zero
    public private(set) var lastAngularAcceleration: SIMD2<Float> = .zero

    public init(node: SCNNode) { self.node = node }

    deinit {
        timer?.invalidate()
        displayLink?.invalidate()
    }

    /// The destination pose when a glide animation is in progress, otherwise the current `pose`.
    public var targetPose: Pose { glideState?.to ?? pose }

    /// The destination orthographic scale when a glide animation is in progress, otherwise the camera's current `orthographicScale`.
    public var targetOrthographicScale: Double { glideState?.toScale ?? (node.camera?.orthographicScale ?? 1) }

    public var hasActiveMotion: Bool { isMoving }

    public var isMoving: Bool {
        let sm = spaceMouseTargets
        let ds = dualShockTargets
        let kbHeld = !keys.isDisjoint(with: Self.moveKeys)
        let kbMoving = usesSmoothKeyboardServo
            ? keyboardServo.isActive(target: keyboardTargetVelocity, epsilon: Self.servoSettleEpsilon)
            : kbHeld
        return glideState != nil
            || orbitCoastServo.isActive(target: .zero, epsilon: Self.coastSettleEpsilon)
            || panCoastServo.isActive(target: .zero, epsilon: Self.coastSettleEpsilon)
            || zoomChannel.isActive(epsilon: 5e-4)
            || fineTouchOrbitChannel.isActive(epsilon: 5e-5)
            || kbMoving
            || spaceMouseLinearServo.isActive(target: sm.linear, epsilon: Self.servoSettleEpsilon)
            || spaceMouseAngularServo.isActive(target: sm.look, epsilon: Self.servoSettleEpsilon)
            || spaceMouseOrbitServo.isActive(target: sm.orbit, epsilon: Self.servoSettleEpsilon)
            || spaceMouseZoomServo.isActive(target: sm.zoomLogRate, epsilon: Self.servoSettleEpsilon)
            || dualShockLinearServo.isActive(target: ds.linear, epsilon: Self.servoSettleEpsilon)
            || dualShockAngularServo.isActive(target: ds.look, epsilon: Self.servoSettleEpsilon)
            || dualShockOrbitServo.isActive(target: ds.orbit, epsilon: Self.servoSettleEpsilon)
            || dualShockZoomServo.isActive(target: ds.zoomLogRate, epsilon: Self.servoSettleEpsilon)
            || dualShockFOVServo.isActive(target: ds.fovLogRate, epsilon: Self.servoSettleEpsilon)
    }

    /// Model diagonal / 32 per second (4× slower than the initial diagonal / 8), kept within 0.125–12.5 m/s.
    public func setSpeed(diagonal: Float) { baseSpeed = max(0.125, min(12.5, diagonal / 32)) }

    // MARK: - SpaceMouse & DualShock Input

    public func updateSpaceMouse(axes: SpaceMouseAxes, fast isFast: Bool = false, orbitOverride: Bool = false) {
        if !axes.isZero {
            interruptGlidePreservingMomentum()
        }
        spaceMouseAxes = axes
        spaceMouseFast = isFast
        spaceMouseOrbitOverride = orbitOverride
        startTicking()
    }

    public func updateDualShock(
        analog: DualShockAnalogState,
        layer: DualShockControlLayer,
        speedGear: DualShockSpeedGear
    ) {
        let hasCameraInput = (layer != .scenicSculpt && (
            simd_length_squared(analog.leftStick) > 1e-8
            || simd_length_squared(analog.rightStick) > 1e-8
            || analog.leftTrigger > 1e-4
            || analog.rightTrigger > 1e-4
            || (analog.isGyroClutchHeld && simd_length_squared(analog.gyroRate) > 1e-6)
        )) || abs(analog.dpad.y) > 1e-4

        if hasCameraInput {
            interruptGlidePreservingMomentum()
        }
        dualShockAnalog = analog
        dualShockLayer = layer
        dualShockSpeedGear = speedGear
        startTicking()
    }

    /// Injects a fine angular impulse `(dYaw, dPitch)` in radians into a 3rd-order $C^2$ channel (e.g. PS4 touchpad 1-finger fallback).
    public func enqueueFineOrbit(yaw: Float, pitch: Float) {
        let imp = SIMD2<Float>(yaw, pitch)
        guard simd_length_squared(imp) > 1e-12 else { return }
        interruptGlidePreservingMomentum()
        fineTouchOrbitChannel.addImpulse(imp, dragOmega: 18.0, time: nil)
        startTicking()
    }

    /// Converts an active Quintic Hermite glide into smooth servo momentum so user takeover never jolts.
    public func interruptGlidePreservingMomentum() {
        guard let g = glideState else { return }
        let s = g.sample(at: g.elapsed)
        glideState = nil
        spaceMouseLinearServo.inject(
            velocity: s.linearVelocity,
            acceleration: s.linearAcceleration,
            omega: 3.8
        )
        spaceMouseAngularServo.inject(
            velocity: s.angularVelocity,
            acceleration: s.angularAcceleration,
            omega: 4.2
        )
    }

    private var currentVisibleHeight: Float {
        if let cam = node.camera, cam.usesOrthographicProjection {
            return max(0.02, Float(cam.orthographicScale) * 2.0)
        }
        let fovDeg = Float(node.camera?.fieldOfView ?? 35.0)
        let tanHalf = tan(fovDeg * .pi / 360.0)
        return max(0.02, 2.0 * pose.distance * tanHalf)
    }

    private var keyboardTargetVelocity: SIMD3<Float> {
        let held = keys
        guard !held.isDisjoint(with: Self.moveKeys) else { return .zero }
        func axis(_ plus: Set<UInt16>, _ minus: Set<UInt16>) -> Float {
            (held.isDisjoint(with: plus) ? 0 : 1) - (held.isDisjoint(with: minus) ? 0 : 1)
        }
        let forwardAxis = is2DMode ? pose.up : pose.forward
        let verticalAxis = is2DMode ? SIMD3<Float>.zero : SIMD3<Float>(0, 0, 1)
        let move = forwardAxis * axis(Self.forwardKeys, Self.backKeys)
            + pose.right * axis(Self.rightKeys, Self.leftKeys)
            + verticalAxis * axis(Self.upKeys, Self.downKeys)
        guard simd_length_squared(move) > 1e-6 else { return .zero }
        return simd_normalize(move) * speed
    }

    private var spaceMouseTargets: (
        linear: SIMD3<Float>,
        look: SIMD2<Float>,
        orbit: SIMD2<Float>,
        zoomLogRate: Float
    ) {
        guard !spaceMouseAxes.isZero else {
            return (.zero, .zero, .zero, 0)
        }
        let isFast = fast || spaceMouseFast
        let orbitMult: Float = speedScale * (isFast ? 3.4 : 1.0)
        let zoomMult: Float = speedScale * (isFast ? 3.5 : 1.0)

        if is2DMode {
            switch effectiveSpaceMouseMode {
            case .orbit:
                let panSpeed = max(currentVisibleHeight * 0.45, 0.1) * (isFast ? 3.0 : 1.0)
                let lin = (pose.right * spaceMouseAxes.right + pose.up * spaceMouseAxes.up) * panSpeed
                let dollyInput = min(max(spaceMouseAxes.forward - spaceMouseAxes.yaw, -1.0), 1.0)
                let zoomRate = -dollyInput * spaceMouseOrbitZoomRate * zoomMult
                return (lin, .zero, .zero, zoomRate)

            case .cameraFly:
                let panSpeed = max(currentVisibleHeight * 0.45, 0.1) * (isFast ? 3.0 : 1.0)
                let lin = (pose.right * spaceMouseAxes.right + pose.up * spaceMouseAxes.forward) * panSpeed
                let angMult: Float = isFast ? 2.8 : 1.0
                let orb = SIMD2<Float>(-spaceMouseAxes.yaw * spaceMouseAngularSpeed * angMult, 0)
                let zoomRate = -spaceMouseAxes.up * spaceMouseOrbitZoomRate * zoomMult
                return (lin, .zero, orb, zoomRate)
            }
        }

        switch effectiveSpaceMouseMode {
        case .orbit:
            // Mode Orbite autour de `target` (Z-up) :
            // - `axes.right > 0` -> la caméra glisse vers la droite autour de `target` (`dYaw > 0`)
            // - `axes.up > 0`    -> la caméra monte le long de `+Z` autour de `target` (`dPitch < 0`)
            // - `axes.forward` et `-axes.yaw` (sens horaire) -> même zoom radial logarithmique C²
            // - `axes.pitch` et `axes.roll` sont ignorés pour éviter tout tangage/roulis parasite.
            let orb = SIMD2<Float>(
                spaceMouseAxes.right * spaceMouseOrbitAzimuthSpeed * orbitMult,
                -spaceMouseAxes.up * spaceMouseOrbitElevationSpeed * orbitMult
            )
            let dollyInput = min(max(spaceMouseAxes.forward - spaceMouseAxes.yaw, -1.0), 1.0)
            let zoomRate = -dollyInput * spaceMouseOrbitZoomRate * zoomMult
            return (.zero, .zero, orb, zoomRate)

        case .cameraFly:
            let linSpeed = baseSpeed * 0.90 * speedScale * (isFast ? 3.4 : 1.0)
            let angMult: Float = isFast ? 2.8 : 1.0
            let lin = (pose.right * spaceMouseAxes.right
                + pose.forward * spaceMouseAxes.forward
                + SIMD3<Float>(0, 0, 1) * spaceMouseAxes.up) * linSpeed
            // Atténuation douce du tangage involontaire pendant une poussée de translation
            let transMag = min(1.0, hypot(spaceMouseAxes.right, hypot(spaceMouseAxes.forward, spaceMouseAxes.up)))
            let pitchAtten = 1.0 - 0.60 * transMag * (1.0 - abs(spaceMouseAxes.pitch))
            let ang = SIMD2<Float>(
                spaceMouseAxes.yaw * spaceMouseAngularSpeed * angMult,
                spaceMouseAxes.pitch * pitchAtten * spaceMouseAngularSpeed * angMult
            )
            return (lin, ang, .zero, 0)
        }
    }

    private var dualShockTargets: (
        linear: SIMD3<Float>,
        look: SIMD2<Float>,
        orbit: SIMD2<Float>,
        zoomLogRate: Float,
        fovLogRate: Float
    ) {
        let a = dualShockAnalog
        let gearMult = dualShockSpeedGear.multiplier * (fast ? 2.0 : 1.0)
        let fovGearGain: Float = (dualShockSpeedGear == .velvet) ? 0.45 : ((dualShockSpeedGear == .fast) ? 1.75 : 1.0)
        // Croix ↑ (`dpad.y > 0`) = téléobjectif (focale mm plus longue -> FOV plus serré -> logRate < 0)
        // Croix ↓ (`dpad.y < 0`) = grand-angle (focale mm plus courte -> FOV plus large -> logRate > 0)
        let fovRate = -a.dpad.y * dualShockFOVLogRate * fovGearGain

        // En mode Sculpture scénique (`PS4·SCÈNE`), la caméra est verrouillée : seule la focale transversale `Croix ↑/↓` reste active.
        guard dualShockLayer != .scenicSculpt else {
            return (.zero, .zero, .zero, 0, fovRate)
        }
        guard !a.isZero else {
            return (.zero, .zero, .zero, 0, 0)
        }

        let triggerNet = a.rightTrigger - a.leftTrigger
        let gyroTurnRight: Float = a.isGyroClutchHeld ? -(a.gyroRate.z + 0.35 * a.gyroRate.y) : 0
        let gyroTiltUp: Float = a.isGyroClutchHeld ? a.gyroRate.x : 0

        if is2DMode {
            let panSpeed = max(currentVisibleHeight * 0.55, 0.12) * gearMult
            switch dualShockLayer {
            case .cameraOrbit, .cameraFly:
                let orbYaw = (dualShockLayer == .cameraOrbit)
                    ? a.leftStick.x * dualShockOrbitAzimuthSpeed * gearMult
                    : -a.leftStick.x * dualShockAngularSpeed * gearMult
                let orb = SIMD2<Float>(orbYaw, 0)
                let lin = (pose.right * a.rightStick.x + pose.up * a.rightStick.y) * panSpeed
                let zoomRate = -(a.leftStick.y + triggerNet * 0.65) * dualShockOrbitZoomRate * gearMult
                return (lin, .zero, orb, zoomRate, fovRate)

            case .scenicSculpt:
                return (.zero, .zero, .zero, 0, fovRate)
            }
        }

        switch dualShockLayer {
        case .cameraOrbit:
            // Couche 1 (`PS4·ORB` — Orbite Sujet « DJI Spotlight / Point of Interest » en Z-up) :
            // - Stick droit X  : orbite azimutale autour de `target` (+Z)
            // - Stick droit Y  : approche / recul logarithmique vers `target`
            // - Stick gauche Y : élévation verticale autour de `target` (amortie au zénith/nadir)
            // - Stick gauche X : léger décalage latéral horizontal du point cible (`pose.right`)
            // - L2 / R2        : nacelle verticale pure le long de `+Z` (œil + cible ensemble)
            // - PS + Gyro      : visée orbitale portée subtile
            let orbMult = speedScale * gearMult
            let orb = SIMD2<Float>(
                (a.rightStick.x * dualShockOrbitAzimuthSpeed + gyroTurnRight * dualShockGyroSensitivity * 0.65) * orbMult,
                (-a.leftStick.y * dualShockOrbitElevationSpeed - gyroTiltUp * dualShockGyroSensitivity * 0.65) * orbMult
            )
            let zoomRate = -a.rightStick.y * dualShockOrbitZoomRate * orbMult
            let lateralPanSpeed = max(currentVisibleHeight * 0.28, baseSpeed * 0.45) * orbMult
            let craneSpeed = baseSpeed * 0.85 * orbMult
            let lin = pose.right * (a.leftStick.x * lateralPanSpeed)
                + SIMD3<Float>(0, 0, 1) * (triggerNet * craneSpeed)
            return (lin, .zero, orb, zoomRate, fovRate)

        case .cameraFly:
            // Couche 2 (`PS4·6D` — Vol Drone DJI Mini 4 Pro « Mode 2 » en Z-up) :
            // - Stick gauche (X, Y) : lacet `yaw` (`X`) + gaz/altitude verticale pure `+Z` (`Y`)
            // - Stick droit (X, Y)  : translation horizontale `(droite, avant horizontal)` dans le plan `(X, Y)` sans jamais piquer
            // - L2 / R2             : molette nacelle `pitch` (`L2` incline vers le sol, `R2` relève vers le grill)
            // - PS + Gyro           : visée caméra portée subtile
            let linSpeed = baseSpeed * 1.15 * speedScale * gearMult
            let angMult: Float = (dualShockSpeedGear == .velvet) ? 0.38 : ((dualShockSpeedGear == .fast) ? 2.20 : 1.0)
            let horizForward = SIMD3<Float>(cos(pose.yaw), sin(pose.yaw), 0)
            let lin = (pose.right * a.rightStick.x
                + horizForward * a.rightStick.y
                + SIMD3<Float>(0, 0, 1) * a.leftStick.y) * linSpeed
            let look = SIMD2<Float>(
                (-a.leftStick.x * dualShockAngularSpeed - gyroTurnRight * dualShockGyroSensitivity) * angMult,
                (triggerNet * dualShockAngularSpeed + gyroTiltUp * dualShockGyroSensitivity) * angMult
            )
            return (lin, look, .zero, 0, fovRate)

        case .scenicSculpt:
            return (.zero, .zero, .zero, 0, fovRate)
        }
    }

    // MARK: - Moves

    /// Rigid turn around `pivot` (or the target): the pivot keeps its place on screen. Pitch stops at ±89°, or at the
    /// current pitch when a standard view or file camera put it beyond (straight down).
    public func orbit(yaw: Float, pitch: Float, time: TimeInterval? = nil) {
        let centre = pivot ?? pose.target
        let effectivePitch: Float = is2DMode ? 0 : pitch
        var next = pose
        next.yaw += yaw
        next.pitch = is2DMode ? (-.pi / 2) : clampedPitch(pose.pitch + effectivePitch)
        next.position = centre + next.basis * pose.basis.transpose * (pose.position - centre)
        pose = next
        guard let time else { return }
        // Synthetic events share one timestamp: count them a frame apart. Coalesced events closer than 1/120 s cannot fling.
        let dt = Float(lastOrbitTime.map { time - $0 } ?? 0)
        let instSpin = SIMD2(yaw, effectivePitch) / (dt > 0 ? max(dt, 1 / 120) : 1 / 60)
        pendingOrbitSpin = simd_length_squared(pendingOrbitSpin) > 1e-6
            ? (pendingOrbitSpin * 0.35 + instSpin * 0.65)
            : instSpin
        lastOrbitTime = time
    }

    /// End of an orbit drag or gesture: launches a $C^2$ zero-jerk deceleration coast if the hand was still moving.
    public func release(time: TimeInterval) {
        if let last = lastOrbitTime, time - last < 0.05, simd_length_squared(pendingOrbitSpin) > 1e-6 {
            orbitCoastServo.inject(velocity: pendingOrbitSpin, acceleration: .zero, omega: Self.orbitCoastServoOmega)
            pendingOrbitSpin = .zero
            startTicking()
        } else {
            pendingOrbitSpin = .zero
            orbitCoastServo.reset()
        }
        lastOrbitTime = nil
    }

    /// Records a model-space pan displacement (`delta`) so releasing a drag or gesture coasts smoothly in $C^2$.
    public func recordPan(delta: SIMD3<Float>, time: TimeInterval?) {
        guard let time else {
            pendingPanVelocity = .zero
            lastPanTime = nil
            return
        }
        let dt = Float(lastPanTime.map { time - $0 } ?? 0)
        let instVelocity = delta / (dt > 0 ? max(dt, 1 / 120) : 1 / 60)
        pendingPanVelocity = simd_length(pendingPanVelocity) > 1e-4
            ? (pendingPanVelocity * 0.45 + instVelocity * 0.55)
            : instVelocity
        lastPanTime = time
    }

    /// End of a pan drag or gesture: launches a $C^2$ zero-jerk translation coast if the hand was still moving.
    public func releasePan(time: TimeInterval) {
        if let last = lastPanTime, time - last < 0.05, simd_length_squared(pendingPanVelocity) > 1e-6 {
            panCoastServo.inject(velocity: pendingPanVelocity, acceleration: .zero, omega: Self.panCoastServoOmega)
            pendingPanVelocity = .zero
            startTicking()
        } else {
            pendingPanVelocity = .zero
            panCoastServo.reset()
        }
        lastPanTime = nil
    }

    /// Accumulates a multiplicative zoom ratio into the 3rd-order $C^2$ logarithmic zoom reservoir (`C2PointerChannel`).
    public func addZoomInertia(ratio: Float, at point: CGPoint) {
        enqueueZoom(ratio: ratio, at: point, fast: fast, time: nil)
    }

    /// Injects a multiplicative zoom impulse into the 3rd-order $C^2$ logarithmic zoom reservoir (`(r1, r2, r3)`).
    public func enqueueZoom(ratio: Float, at point: CGPoint, fast isFast: Bool = false, time: TimeInterval? = nil) {
        guard ratio.isFinite, ratio > 0.05, ratio < 20.0 else { return }
        interruptGlidePreservingMomentum()
        zoomInertiaPoint = point
        let w = isFast ? Self.zoomFastDragOmega : Self.zoomDragOmega
        zoomChannel.addImpulse(log(ratio), dragOmega: w, time: time)
        startTicking()
    }

    public func look(yaw: Float, pitch: Float) {
        pose.yaw += yaw
        pose.pitch = clampedPitch(pose.pitch + pitch)
    }

    private func clampedPitch(_ pitch: Float) -> Float {
        let limit = max(89 * .pi / 180, abs(pose.pitch))
        return min(max(pitch, -limit), limit)
    }

    private static func smoothRamp(_ x: Float, zeroAt a: Float, oneAt b: Float) -> Float {
        let span = b - a
        guard abs(span) > 1e-6 else { return x >= b ? 1.0 : 0.0 }
        let t = min(max((x - a) / span, 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    /// Animates to `target` using a $C^2$ minimum-jerk Quintic Hermite trajectory, inheriting any active velocity & acceleration.
    public func glide(to target: Pose, orthographicScale: Double? = nil, duration: Float = 0.35) {
        let currentScale = node.camera?.orthographicScale ?? 1
        let destScale = orthographicScale ?? currentScale
        if duration <= 1e-4 {
            set(target, orthographicScale: orthographicScale)
            return
        }
        let initKin = currentKinematicsSnapshot()
        resetInteractiveChannels()
        glideState = QuinticHermiteGlide(
            from: pose,
            to: target,
            fromScale: currentScale,
            toScale: destScale,
            linearVelocity: initKin.linearVelocity,
            linearAcceleration: initKin.linearAcceleration,
            angularVelocity: initKin.angularVelocity,
            angularAcceleration: initKin.angularAcceleration,
            distanceVelocity: initKin.distanceVelocity,
            distanceAcceleration: initKin.distanceAcceleration,
            scaleLogVelocity: initKin.scaleLogVelocity,
            scaleLogAcceleration: initKin.scaleLogAcceleration,
            duration: duration
        )
        startTicking()
    }

    public func set(_ target: Pose, orthographicScale: Double? = nil) {
        stop()
        if let orthographicScale {
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0
            node.camera?.orthographicScale = orthographicScale
            SCNTransaction.commit()
        }
        pose = target
    }

    /// Interruption: glide and inertia stop where they are; held keys keep moving.
    public func stop() {
        glideState = nil
        resetInteractiveChannels()
        lastLinearVelocity = .zero
        lastLinearAcceleration = .zero
        lastAngularVelocity = .zero
        lastAngularAcceleration = .zero
    }

    /// Stops active camera glides and pointer coasting without resetting held keyboard velocity (`keyboardServo`).
    public func stopGlideAndPointerCoast() {
        glideState = nil
        pendingOrbitSpin = .zero
        lastOrbitTime = nil
        orbitCoastServo.reset()
        pendingPanVelocity = .zero
        lastPanTime = nil
        panCoastServo.reset()
        zoomChannel.reset(omega: Self.zoomDragOmega)
        fineTouchOrbitChannel.reset(omega: 18.0)
    }

    private func resetInteractiveChannels() {
        pendingOrbitSpin = .zero
        lastOrbitTime = nil
        orbitCoastServo.reset()
        pendingPanVelocity = .zero
        lastPanTime = nil
        panCoastServo.reset()
        zoomChannel.reset(omega: Self.zoomDragOmega)
        fineTouchOrbitChannel.reset(omega: 18.0)
        keyboardServo.reset()
        spaceMouseLinearServo.reset()
        spaceMouseAngularServo.reset()
        spaceMouseOrbitServo.reset()
        spaceMouseZoomServo.reset()
        dualShockLinearServo.reset()
        dualShockAngularServo.reset()
        dualShockOrbitServo.reset()
        dualShockZoomServo.reset()
        dualShockFOVServo.reset()
    }

    private func currentKinematicsSnapshot() -> (
        linearVelocity: SIMD3<Float>,
        linearAcceleration: SIMD3<Float>,
        angularVelocity: SIMD2<Float>,
        angularAcceleration: SIMD2<Float>,
        distanceVelocity: Float,
        distanceAcceleration: Float,
        scaleLogVelocity: Float,
        scaleLogAcceleration: Float
    ) {
        if let g = glideState {
            let s = g.sample(at: g.elapsed)
            return (
                s.linearVelocity,
                s.linearAcceleration,
                s.angularVelocity,
                s.angularAcceleration,
                s.distanceVelocity,
                s.distanceAcceleration,
                s.scaleLogVelocity,
                s.scaleLogAcceleration
            )
        }

        let orbVel = orbitCoastServo.velocity + spaceMouseOrbitServo.velocity + dualShockOrbitServo.velocity + fineTouchOrbitChannel.velocity
        let orbAcc = orbitCoastServo.acceleration + spaceMouseOrbitServo.acceleration + dualShockOrbitServo.acceleration + fineTouchOrbitChannel.acceleration
        let d = pose.distance
        let cosP = cos(pose.pitch)
        let orbTanVel = pose.right * (d * cosP * orbVel.x) - pose.up * (d * orbVel.y)
        let orbTanAcc = pose.right * (d * cosP * orbAcc.x) - pose.up * (d * orbAcc.y)

        let zLogVel = zoomChannel.velocity + spaceMouseZoomServo.velocity + dualShockZoomServo.velocity
        let zLogAcc = zoomChannel.acceleration + spaceMouseZoomServo.acceleration + dualShockZoomServo.acceleration
        let isOrtho = node.camera?.usesOrthographicProjection == true
        let distVel: Float = isOrtho ? 0 : (d * zLogVel)
        let distAcc: Float = isOrtho ? 0 : (d * zLogAcc)
        let zoomAxialVel = -pose.forward * distVel
        let zoomAxialAcc = -pose.forward * distAcc

        let kbVel = usesSmoothKeyboardServo ? keyboardServo.velocity : keyboardTargetVelocity
        let kbAcc = usesSmoothKeyboardServo ? keyboardServo.acceleration : .zero

        let linVel = kbVel + spaceMouseLinearServo.velocity + dualShockLinearServo.velocity + panCoastServo.velocity + orbTanVel + zoomAxialVel
        let linAcc = kbAcc + spaceMouseLinearServo.acceleration + dualShockLinearServo.acceleration + panCoastServo.acceleration + orbTanAcc + zoomAxialAcc
        let angVel = spaceMouseAngularServo.velocity + dualShockAngularServo.velocity + orbVel
        let angAcc = spaceMouseAngularServo.acceleration + dualShockAngularServo.acceleration + orbAcc

        return (linVel, linAcc, angVel, angAcc, distVel, distAcc, isOrtho ? zLogVel : 0, isOrtho ? zLogAcc : 0)
    }

    // MARK: - Conversions

    /// Yaw and pitch looking along `forward` with the screen's `up`: the yaw comes from the screen's right, so a plan view
    /// tilted past vertical (forward slightly south, up north) keeps its up with a pitch beyond ±90° instead of turning 180°.
    public static func orientation(forward: SIMD3<Float>, up: SIMD3<Float>) -> (yaw: Float, pitch: Float) {
        let f = simd_normalize(forward)
        var r = simd_cross(f, up)
        r.z = 0 // a roll is dropped
        if simd_length(r) < 1e-4 { r = SIMD3(f.y, -f.x, 0) } // up along forward (a broken camera): right from forward alone
        let yaw = simd_length(r) < 1e-6 ? 0 : atan2(r.x, -r.y)
        return (yaw, atan2(f.z, f.x * cos(yaw) + f.y * sin(yaw)))
    }

    /// The file's camera, roll dropped (D6).
    public static func pose(_ camera: SKPModel.Camera) -> Pose {
        let (yaw, pitch) = orientation(forward: camera.target - camera.position, up: camera.up)
        return Pose(position: camera.position, yaw: yaw, pitch: pitch, distance: max(simd_distance(camera.target, camera.position), 1e-3))
    }

    // MARK: - Simulation Step (`60–120 Hz` ProMotion)

    /// One frame of $C^2$ glide, coasting, SpaceNavigator and held keys (called by the timer; by the tests directly).
    public func step(dt: Float) {
        guard dt > 0 else { return }
        let t0 = CACurrentMediaTime()
        defer { FrameProfiler.shared.recordDuration(seconds: CACurrentMediaTime() - t0, for: "rig.step") }

        beginBatch()
        defer { _ = endBatch() }

        if var g = glideState {
            g.elapsed += dt
            let s = g.sample(at: g.elapsed)
            lastLinearVelocity = s.linearVelocity
            lastLinearAcceleration = s.linearAcceleration
            lastAngularVelocity = s.angularVelocity
            lastAngularAcceleration = s.angularAcceleration
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0
            node.camera?.orthographicScale = s.scale
            SCNTransaction.commit()
            glideState = g.elapsed < g.duration ? g : nil
            pose = s.pose
            return
        }

        // 1. Pointer orbit & pan $C^2$ deceleration coasts
        if orbitCoastServo.isActive(target: .zero, epsilon: Self.coastSettleEpsilon) {
            let delta = orbitCoastServo.step(
                target: .zero,
                omega: Self.orbitCoastServoOmega,
                dt: dt,
                settleEpsilon: Self.coastSettleEpsilon
            )
            if simd_length_squared(delta) > 1e-12 {
                orbit(yaw: delta.x, pitch: delta.y)
            }
        }

        if panCoastServo.isActive(target: .zero, epsilon: Self.coastSettleEpsilon) {
            let deltaPan = panCoastServo.step(
                target: .zero,
                omega: Self.panCoastServoOmega,
                dt: dt,
                settleEpsilon: Self.coastSettleEpsilon
            )
            if simd_length_squared(deltaPan) > 1e-12 {
                pose.position += deltaPan
            }
        }

        // 2. 3rd-order $C^2$ wheel/step zoom reservoir around cursor point & fine touchpad orbit
        if zoomChannel.isActive(epsilon: 5e-4) {
            let deltaLog = zoomChannel.step(dt: dt, settleEpsilon: 5e-4)
            if abs(deltaLog) > 1e-7 {
                onZoomInertiaStep?(exp(deltaLog), zoomInertiaPoint)
            }
        }
        if fineTouchOrbitChannel.isActive(epsilon: 5e-5) {
            let fineDelta = fineTouchOrbitChannel.step(dt: dt, settleEpsilon: 5e-5)
            if simd_length_squared(fineDelta) > 1e-12 {
                if dualShockLayer == .cameraFly && !is2DMode {
                    look(yaw: fineDelta.x, pitch: fineDelta.y)
                } else {
                    orbit(yaw: fineDelta.x, pitch: fineDelta.y)
                }
            }
        }

        // 3. SpaceNavigator / SpaceMouse & PS4 DualShock / DualSense $C^2$ 2nd-order velocity servos
        let sm = spaceMouseTargets
        let ds = dualShockTargets
        let isFast = fast || spaceMouseFast

        let smLinOmega: Float = simd_length_squared(sm.linear) > 1e-6 ? (isFast ? 5.6 : 2.7) : 2.8
        let smDeltaLin = spaceMouseLinearServo.step(
            target: sm.linear,
            omega: smLinOmega,
            dt: dt,
            settleEpsilon: Self.servoSettleEpsilon
        )

        let smAngOmega: Float = simd_length_squared(sm.look) > 1e-6 ? (isFast ? 5.6 : 2.8) : 2.5
        let smDeltaLook = spaceMouseAngularServo.step(
            target: sm.look,
            omega: smAngOmega,
            dt: dt,
            settleEpsilon: Self.servoSettleEpsilon
        )

        let smOrbOmega: Float = simd_length_squared(sm.orbit) > 1e-6 ? (isFast ? 5.6 : 2.7) : 2.3
        let smDeltaOrbit = spaceMouseOrbitServo.step(
            target: sm.orbit,
            omega: smOrbOmega,
            dt: dt,
            settleEpsilon: Self.servoSettleEpsilon
        )

        let smZoomOmega: Float = abs(sm.zoomLogRate) > 1e-6 ? (isFast ? 5.4 : 2.4) : 2.0
        let smDeltaZoomLog = spaceMouseZoomServo.step(
            target: sm.zoomLogRate,
            omega: smZoomOmega,
            dt: dt,
            settleEpsilon: Self.servoSettleEpsilon
        )

        let dsActiveOmega: Float = (dualShockSpeedGear == .velvet) ? 3.8 : ((dualShockSpeedGear == .fast) ? 7.2 : 5.4)
        let dsReleaseOmega: Float = 4.4

        let dsDeltaLin = dualShockLinearServo.step(
            target: ds.linear,
            omega: simd_length_squared(ds.linear) > 1e-6 ? dsActiveOmega : dsReleaseOmega,
            dt: dt,
            settleEpsilon: Self.servoSettleEpsilon
        )
        let dsDeltaLook = dualShockAngularServo.step(
            target: ds.look,
            omega: simd_length_squared(ds.look) > 1e-6 ? dsActiveOmega : dsReleaseOmega,
            dt: dt,
            settleEpsilon: Self.servoSettleEpsilon
        )
        let dsDeltaOrbit = dualShockOrbitServo.step(
            target: ds.orbit,
            omega: simd_length_squared(ds.orbit) > 1e-6 ? dsActiveOmega : dsReleaseOmega,
            dt: dt,
            settleEpsilon: Self.servoSettleEpsilon
        )
        let dsDeltaZoomLog = dualShockZoomServo.step(
            target: ds.zoomLogRate,
            omega: abs(ds.zoomLogRate) > 1e-6 ? dsActiveOmega : dsReleaseOmega,
            dt: dt,
            settleEpsilon: Self.servoSettleEpsilon
        )
        let dsDeltaFOVLog = dualShockFOVServo.step(
            target: ds.fovLogRate,
            omega: abs(ds.fovLogRate) > 1e-6 ? 5.6 : 4.6,
            dt: dt,
            settleEpsilon: Self.servoSettleEpsilon
        )

        let combinedOrbit = smDeltaOrbit + dsDeltaOrbit
        let combinedZoomLog = smDeltaZoomLog + dsDeltaZoomLog
        let combinedLook = smDeltaLook + dsDeltaLook
        let combinedLin = smDeltaLin + dsDeltaLin

        let hasOrbitOrZoom = simd_length_squared(combinedOrbit) > 1e-12 || abs(combinedZoomLog) > 1e-8
        if hasOrbitOrZoom {
            var next = pose
            let centre = pose.target
            let isOrtho = node.camera?.usesOrthographicProjection == true

            if is2DMode {
                next.yaw += combinedOrbit.x
                next.pitch = -.pi / 2
                next.position = centre - next.forward * next.distance
            } else {
                next.yaw += combinedOrbit.x
                if abs(combinedOrbit.y) > 1e-9 {
                    let cushion: Float
                    if combinedOrbit.y < 0 {
                        cushion = Self.smoothRamp(next.pitch, zeroAt: -88.0 * .pi / 180.0, oneAt: -74.0 * .pi / 180.0)
                    } else {
                        cushion = Self.smoothRamp(next.pitch, zeroAt: 88.0 * .pi / 180.0, oneAt: 74.0 * .pi / 180.0)
                    }
                    next.pitch = clampedPitch(next.pitch + combinedOrbit.y * cushion)
                }
                if !isOrtho, abs(combinedZoomLog) > 1e-9 {
                    let minDist: Float = 0.05
                    let maxDist: Float = max(baseSpeed * 32.0 * 25.0, 500.0)
                    let zoomCushion: Float
                    if combinedZoomLog < 0 {
                        zoomCushion = Self.smoothRamp(next.distance, zeroAt: minDist, oneAt: minDist * 3.0)
                    } else {
                        zoomCushion = Self.smoothRamp(next.distance, zeroAt: maxDist, oneAt: maxDist * 0.75)
                    }
                    next.distance = min(max(next.distance * exp(combinedZoomLog * zoomCushion), minDist), maxDist)
                }
                next.position = centre - next.forward * next.distance
            }

            if isOrtho, abs(combinedZoomLog) > 1e-9, let cam = node.camera {
                let newScale = min(max(cam.orthographicScale * Double(exp(combinedZoomLog)), 0.01), 10_000.0)
                SCNTransaction.begin()
                SCNTransaction.animationDuration = 0
                cam.orthographicScale = newScale
                SCNTransaction.commit()
            }

            pose = next
        }

        if simd_length_squared(combinedLook) > 1e-12 {
            var next = pose
            next.yaw += combinedLook.x
            if !is2DMode {
                next.pitch = clampedPitch(next.pitch + combinedLook.y)
            }
            pose = next
        }

        if simd_length_squared(combinedLin) > 1e-12 {
            pose.position += combinedLin
        }

        if abs(dsDeltaFOVLog) > 1e-8 {
            onFOVLogStep?(dsDeltaFOVLog)
        }

        // 4. Keyboard movement (`ZQSD`/arrows/space/E/C)
        let kbTarget = keyboardTargetVelocity
        if usesSmoothKeyboardServo {
            if keyboardServo.isActive(target: kbTarget, epsilon: Self.servoSettleEpsilon) {
                let kbOmega: Float = simd_length_squared(kbTarget) > 1e-6 ? (fast ? 7.2 : 4.6) : 4.2
                let kbDelta = keyboardServo.step(
                    target: kbTarget,
                    omega: kbOmega,
                    dt: dt,
                    settleEpsilon: Self.servoSettleEpsilon
                )
                if simd_length_squared(kbDelta) > 1e-12 {
                    pose.position += kbDelta
                }
            }
        } else if simd_length_squared(kbTarget) > 1e-8 {
            pose.position += kbTarget * dt
        }

        let snap = currentKinematicsSnapshot()
        lastLinearVelocity = snap.linearVelocity
        lastLinearAcceleration = snap.linearAcceleration
        lastAngularVelocity = snap.angularVelocity
        lastAngularAcceleration = snap.angularAcceleration
    }

    private var displayLink: CADisplayLink?
    private var displayLinkProxy: DisplayLinkProxy?
    /// Optional host view used to create a VSync-synchronized `CADisplayLink` (60–120 Hz ProMotion) when hosted in a window.
    weak var displayLinkHostView: NSView?

    private final class DisplayLinkProxy: NSObject {
        weak var rig: CameraRig?
        init(rig: CameraRig) { self.rig = rig }
        @objc func handleDisplayLink(_ link: CADisplayLink) {
            MainActor.assumeIsolated {
                guard let rig else {
                    link.invalidate()
                    return
                }
                rig.tick()
            }
        }
    }

    private func startTicking() {
        guard timer == nil, displayLink == nil, isMoving else { return }
        lastTick = CACurrentMediaTime()
        if let hostView = displayLinkHostView, hostView.window != nil {
            let proxy = DisplayLinkProxy(rig: self)
            let link = hostView.displayLink(target: proxy, selector: #selector(DisplayLinkProxy.handleDisplayLink(_:)))
            let screenFPS = Float(max(60, hostView.window?.screen?.maximumFramesPerSecond ?? 60))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: max(60, screenFPS), preferred: max(60, screenFPS))
            link.add(to: .main, forMode: .common)
            self.displayLinkProxy = proxy
            self.displayLink = link
            return
        }
        let screenFPS = displayLinkHostView?.window?.screen?.maximumFramesPerSecond
            ?? NSScreen.screens.map(\.maximumFramesPerSecond).max()
            ?? 60
        let fps = Double(max(60, screenFPS))
        let timer = Timer(timeInterval: 1.0 / fps, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated { self.tick() }
        }
        RunLoop.main.add(timer, forMode: .common) // keeps running during drags and menu tracking
        self.timer = timer
    }

    private func stopTicking() {
        timer?.invalidate()
        timer = nil
        displayLink?.invalidate()
        displayLink = nil
        displayLinkProxy = nil
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let rawDt = now - lastTick
        if rawDt > 0, rawDt < 0.5 {
            FrameProfiler.shared.recordDuration(seconds: rawDt, for: "dl.tick")
        }
        step(dt: Float(min(max(rawDt, 1.0 / 240.0), 0.08)))
        lastTick = now
        if !isMoving {
            stopTicking()
        }
    }

    func beginBatch() {
        batchDepth += 1
    }

    @discardableResult
    func endBatch() -> Bool {
        batchDepth = max(0, batchDepth - 1)
        if batchDepth == 0, hasPendingWrite {
            hasPendingWrite = false
            write()
            return true
        }
        return false
    }

    private func write() {
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0
        node.simdPosition = pose.position
        node.simdOrientation = simd_quatf(pose.basis)
        SCNTransaction.commit()
        onChange()
    }
}
