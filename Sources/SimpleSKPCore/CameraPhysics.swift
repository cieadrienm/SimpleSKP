// CameraPhysics.swift — Primitives physiques caméra strictement C² et décodage pur SpaceMouse (cie Adrien M)
// Dépendances : Foundation, simd uniquement (aucun import AppKit ni SwiftUI, règle G31).

import Foundation
import simd

/// Convention de navigation pour les contrôleurs 6 axes SpaceNavigator / SpaceMouse.
public enum SpaceMouseMode: String, CaseIterable, Sendable {
    /// Orbite sphérique et travelling radial logarithmique doux autour du point visé (défaut recommandé).
    case orbit = "orbit"
    /// Survol libre 6 axes dans la scène (horizon maintenu droit, roulis découplé).
    case cameraFly = "fly"
}

/// Déflexion 6 axes normalisée `[-1, +1]`, filtrée par zone morte et courbe cubique de précision.
/// Exprimée en intentions caméra locales (`right`, `forward`, `up`, `pitch`, `roll`, `yaw`), directement
/// applicables aux vecteurs `right`, `forward` et `worldUp = (0, 0, 1)` du repère Z-up de SimpleSKP.
public struct SpaceMouseAxes: Equatable, Sendable {
    /// Translation latérale caméra (`+` = glisser à droite, `-` = glisser à gauche).
    public var right: Float = 0
    /// Translation longitudinale caméra (`+` = pousser vers l'avant / s'approcher, `-` = tirer vers soi / reculer).
    public var forward: Float = 0
    /// Translation verticale monde (`+` = tirer le capuchon vers le haut / monter, `-` = appuyer / descendre).
    public var up: Float = 0
    /// Tangage (`+` = basculer le capuchon vers l'arrière / lever le regard, `-` = piquer).
    public var pitch: Float = 0
    /// Roulis (`+` = incliner à droite, `-` = incliner à gauche).
    public var roll: Float = 0
    /// Lacet autour de l'axe vertical de la roue (`+` = sens anti-horaire / tourner à gauche, `-` = sens horaire / tourner à droite).
    public var yaw: Float = 0

    public init(
        right: Float = 0,
        forward: Float = 0,
        up: Float = 0,
        pitch: Float = 0,
        roll: Float = 0,
        yaw: Float = 0
    ) {
        self.right = right
        self.forward = forward
        self.up = up
        self.pitch = pitch
        self.roll = roll
        self.yaw = yaw
    }

    public static let zero = SpaceMouseAxes()

    public var isZero: Bool {
        abs(right) < 1e-5
            && abs(forward) < 1e-5
            && abs(up) < 1e-5
            && abs(pitch) < 1e-5
            && abs(roll) < 1e-5
            && abs(yaw) < 1e-5
    }
}

/// Décodeur pur et testable unitairement pour les rapports HID USB/Bluetooth SpaceNavigator & SpaceMouse.
public struct SpaceMouseReportDecoder: Sendable {
    public static let logitechVendorID: Int = 0x046D
    public static let connexionVendorID: Int = 0x256F

    /// Product IDs 3Dconnexion historiques sous Vendor ID Logitech (`0x046D`), dont SpaceNavigator `0xC626` et `0xC628`.
    public static let logitech3DMouseProductIDs: Set<Int> = [
        0xC603, 0xC605, 0xC606,
        0xC621, 0xC623, 0xC625, 0xC626, 0xC627, 0xC628, 0xC629, 0xC62B,
        0xC640,
    ]

    /// Pleine échelle nominale des capteurs optiques SpaceNavigator / SpaceMouse (`±350`).
    public static let nominalFullScale: Float = 350.0
    /// Zone morte centrale de translation (`~28/350`) filtrant le poids de la main posée.
    public static let deadzone: Float = 0.08
    /// Zone morte centrale de rotation (`~45/350`) filtrant l'inclinaison involontaire lors d'une poussée horizontale.
    public static let rotationDeadzone: Float = 0.13

    public var rawTx: Int16 = 0
    public var rawTy: Int16 = 0
    public var rawTz: Int16 = 0
    public var rawRx: Int16 = 0
    public var rawRy: Int16 = 0
    public var rawRz: Int16 = 0
    public var buttonMask: UInt32 = 0

    public init() {}

    public mutating func reset() {
        rawTx = 0
        rawTy = 0
        rawTz = 0
        rawRx = 0
        rawRy = 0
        rawRz = 0
        buttonMask = 0
    }

    /// Vrai dès qu'un axe dépasse le bruit optique de repos (`±2/350` = `0,57 %`).
    public var hasRawDeflection: Bool {
        abs(Int32(rawTx)) > 2
            || abs(Int32(rawTy)) > 2
            || abs(Int32(rawTz)) > 2
            || abs(Int32(rawRx)) > 2
            || abs(Int32(rawRy)) > 2
            || abs(Int32(rawRz)) > 2
    }

    /// Seuil de verrouillage curseur anti-PowerMate (`±18/350` ≈ `5,1 %`) : suffisamment haut pour ignorer la dérive
    /// mécanique au repos d'un SpaceNavigator (`±3..±15`), tout en restant `2,4×` sous le seuil (`12,5 %` ≈ `44/350`)
    /// à partir duquel `IOHIDEventService` synthétise des mouvements de pointeur/molette PowerMate.
    public static let cursorLockRawThreshold: Int32 = 18

    /// Vrai uniquement lorsque la déflexion dépasse la dérive de repos et approche la zone PowerMate macOS.
    public var needsCursorLock: Bool {
        abs(Int32(rawTx)) > Self.cursorLockRawThreshold
            || abs(Int32(rawTy)) > Self.cursorLockRawThreshold
            || abs(Int32(rawTz)) > Self.cursorLockRawThreshold
            || abs(Int32(rawRx)) > Self.cursorLockRawThreshold
            || abs(Int32(rawRy)) > Self.cursorLockRawThreshold
            || abs(Int32(rawRz)) > Self.cursorLockRawThreshold
    }

    /// Vrai lorsqu'un bouton physique est pressé ou que le capuchon est enfoncé près de `z > 0.75` (`rawTz > 190`),
    /// zone où `IOHIDEventService` synthétise un clic gauche souris (`buttonState |= 1`).
    public var isEmulatingSystemMouseButton: Bool {
        buttonMask != 0 || rawTz > 190
    }

    public enum Event: Equatable, Sendable {
        case motion(SpaceMouseAxes)
        case buttons(pressedMask: UInt32, currentMask: UInt32)
    }

    /// Décode un rapport HID (`Report 1` 6 octets translation ou 12 octets 6D, `Report 2` 6 octets rotation, `Report 3` boutons),
    /// avec ou sans octet d'en-tête `reportID` en tête de buffer.
    public mutating func decode(reportID: UInt32, bytes: [UInt8]) -> Event? {
        guard !bytes.isEmpty else { return nil }

        let effectiveID: UInt32
        let payload: ArraySlice<UInt8>
        if reportID != 0 {
            effectiveID = reportID
            if UInt32(bytes[0]) == reportID, (bytes.count == 7 || bytes.count == 13 || reportID == 3) {
                payload = bytes.dropFirst()
            } else {
                payload = bytes[...]
            }
        } else if (bytes.count == 7 || bytes.count == 13), (bytes[0] == 1 || bytes[0] == 2) {
            effectiveID = UInt32(bytes[0])
            payload = bytes.dropFirst()
        } else if bytes.count >= 2, bytes[0] == 3 {
            effectiveID = 3
            payload = bytes.dropFirst()
        } else {
            effectiveID = 1
            payload = bytes[...]
        }

        switch effectiveID {
        case 1:
            if payload.count >= 12 {
                rawTx = Self.readInt16LE(payload, offset: 0)
                rawTy = Self.readInt16LE(payload, offset: 2)
                rawTz = Self.readInt16LE(payload, offset: 4)
                rawRx = Self.readInt16LE(payload, offset: 6)
                rawRy = Self.readInt16LE(payload, offset: 8)
                rawRz = Self.readInt16LE(payload, offset: 10)
                return .motion(normalizedAxes)
            } else if payload.count >= 6 {
                rawTx = Self.readInt16LE(payload, offset: 0)
                rawTy = Self.readInt16LE(payload, offset: 2)
                rawTz = Self.readInt16LE(payload, offset: 4)
                return .motion(normalizedAxes)
            }
            return nil

        case 2:
            guard payload.count >= 6 else { return nil }
            rawRx = Self.readInt16LE(payload, offset: 0)
            rawRy = Self.readInt16LE(payload, offset: 2)
            rawRz = Self.readInt16LE(payload, offset: 4)
            return .motion(normalizedAxes)

        case 3:
            guard !payload.isEmpty else { return nil }
            var mask: UInt32 = 0
            let count = min(payload.count, 4)
            for i in 0..<count {
                mask |= UInt32(payload[payload.startIndex + i]) << (i * 8)
            }
            let newlyPressed = mask & ~buttonMask
            buttonMask = mask
            return .buttons(pressedMask: newlyPressed, currentMask: mask)

        default:
            return nil
        }
    }

    /// Convertit le repère capteur matériel main droite Z-bas (`+X` droite, `+Y` vers l'opérateur, `+Z` vers la table)
    /// en commandes caméra normalisées avec zone morte et courbe cubique de précision.
    public var normalizedAxes: SpaceMouseAxes {
        SpaceMouseAxes(
            right: Self.shapeAxis(Int32(rawTx), deadzone: Self.deadzone),
            forward: Self.shapeAxis(-Int32(rawTy), deadzone: Self.deadzone),
            up: Self.shapeAxis(-Int32(rawTz), deadzone: Self.deadzone),
            pitch: Self.shapeAxis(Int32(rawRx), deadzone: Self.rotationDeadzone),
            roll: Self.shapeAxis(-Int32(rawRy), deadzone: Self.rotationDeadzone),
            yaw: Self.shapeAxis(-Int32(rawRz), deadzone: Self.rotationDeadzone)
        )
    }

    public static func shapeAxis(_ raw: Int16, deadzone: Float = SpaceMouseReportDecoder.deadzone) -> Float {
        shapeAxis(Int32(raw), deadzone: deadzone)
    }

    public static func shapeAxis(_ raw: Int32, deadzone: Float = SpaceMouseReportDecoder.deadzone) -> Float {
        let norm = min(max(Float(raw) / nominalFullScale, -1.0), 1.0)
        let mag = abs(norm)
        guard mag > deadzone else { return 0 }
        let rescaled = min(max((mag - deadzone) / max(1.0 - deadzone, 1e-4), 0.0), 1.0)
        let curved = 0.08 * rescaled + 0.92 * rescaled * rescaled * rescaled
        return norm >= 0 ? curved : -curved
    }

    private static func readInt16LE(_ slice: ArraySlice<UInt8>, offset: Int) -> Int16 {
        let base = slice.startIndex + offset
        let lo = UInt16(slice[base])
        let hi = UInt16(slice[base + 1]) << 8
        return Int16(bitPattern: lo | hi)
    }
}

/// Espace vectoriel requis par les canaux caméra amortis de façon critique en continuité C².
public protocol C2Vector: Equatable, Sendable {
    static var zero: Self { get }
    static func + (lhs: Self, rhs: Self) -> Self
    static func - (lhs: Self, rhs: Self) -> Self
    func scaled(by scalar: Float) -> Self
    var normSquared: Float { get }
    func dot(_ other: Self) -> Float
}

extension Float: C2Vector {
    public func scaled(by scalar: Float) -> Float { self * scalar }
    public var normSquared: Float { self * self }
    public func dot(_ other: Float) -> Float { self * other }
}

extension SIMD2: C2Vector where Scalar == Float {
    public func scaled(by scalar: Float) -> SIMD2<Float> { self * scalar }
    public var normSquared: Float { simd_length_squared(self) }
    public func dot(_ other: SIMD2<Float>) -> Float { simd_dot(self, other) }
}

extension SIMD3: C2Vector where Scalar == Float {
    public func scaled(by scalar: Float) -> SIMD3<Float> { self * scalar }
    public var normSquared: Float { simd_length_squared(self) }
    public func dot(_ other: SIMD3<Float>) -> Float { simd_dot(self, other) }
}

/// Cascade critique d'ordre 3 `(D + ω)^3 q = ω^3 q_raw` sous forme de réservoirs incrémentaux `(r1, r2, r3)`.
///
/// Idéal pour la souris, le trackpad et la molette crantée :
/// - **Continuité C² stricte** même sur des impulsions discontinues (`addImpulse` ajoute `delta` à `r1` sans sauter
///   la vitesse `v = ω * r3` ni l'accélération `a = ω² * (r2 - r3)`).
/// - **Zéro rebond** (pôle triple réel `-ω`) et conservation analytique exacte du déplacement quel que soit `dt`.
/// - **Ré-échelonnement invariant C²** entre suivi sous le doigt (`dragOmega`) et longue inertie fluide au relâchement (`coastOmega`).
public struct C2PointerChannel<V: C2Vector>: Sendable {
    public private(set) var r1: V = .zero
    public private(set) var r2: V = .zero
    public private(set) var r3: V = .zero
    public private(set) var omega: Float
    public private(set) var lastInputTime: TimeInterval? = nil

    public init(omega: Float = 12.0) {
        self.omega = max(omega, 0.5)
    }

    public var velocity: V {
        r3.scaled(by: omega)
    }

    public var acceleration: V {
        (r2 - r3).scaled(by: omega * omega)
    }

    public var remaining: V {
        r1 + r2 + r3
    }

    public func isActive(epsilon: Float = 1e-4) -> Bool {
        let eps2 = epsilon * epsilon
        return r1.normSquared > eps2 || r2.normSquared > eps2 || r3.normSquared > eps2
    }

    public mutating func reset(omega: Float? = nil) {
        r1 = .zero
        r2 = .zero
        r3 = .zero
        lastInputTime = nil
        if let omega {
            self.omega = max(omega, 0.5)
        }
    }

    /// Rattrape en douceur une inertie en cours lorsque l'utilisateur repose le doigt (conserve `v` et `a`).
    public mutating func catchMotion(dragOmega: Float) {
        rescaleOmega(to: dragOmega, preserveR1: false, preventReversal: false)
        lastInputTime = nil
    }

    /// Injecte un incrément pointeur/molette/trackpad dans `r1` sans discontinuité de position, vitesse ou accélération.
    public mutating func addImpulse(_ delta: V, dragOmega: Float, time: TimeInterval? = nil) {
        if abs(dragOmega - omega) > 1e-3 {
            rescaleOmega(to: dragOmega, preserveR1: true, preventReversal: false)
        }
        r1 = r1 + delta
        if let time {
            lastInputTime = time
        }
    }

    /// Bascule du suivi actif vers la glisse inertielle au relâchement du doigt ou du clic.
    public mutating func releaseMotion(coastOmega: Float, time: TimeInterval?) {
        defer { lastInputTime = nil }
        guard isActive(epsilon: 1e-5) else { return }
        let targetCoast = max(coastOmega, 0.5)
        guard targetCoast < omega else { return }

        if let time, let last = lastInputTime {
            let pause = Float(max(0.0, time - last))
            let t = min(max((pause - 0.025) / 0.070, 0.0), 1.0)
            let s = t * t * (3.0 - 2.0 * t)
            let blendedOmega = targetCoast + (omega - targetCoast) * s
            rescaleOmega(to: blendedOmega, preserveR1: true, preventReversal: true)
        } else {
            rescaleOmega(to: targetCoast, preserveR1: true, preventReversal: true)
        }
    }

    /// Intégration analytique exacte sur `dt`, retournant `Δq = ∫₀^dt ω r3(τ) dτ`.
    public mutating func step(dt: Float, settleEpsilon: Float = 1e-4) -> V {
        guard dt > 0, isActive(epsilon: settleEpsilon * 0.25) else {
            if !isActive(epsilon: settleEpsilon * 0.25) {
                let tail = r1 + r2 + r3
                r1 = .zero
                r2 = .zero
                r3 = .zero
                return tail
            }
            return .zero
        }
        let u = omega * dt
        let e = exp(-u)
        let prevSum = r1 + r2 + r3

        let nextR1 = r1.scaled(by: e)
        let nextR2 = (r2 + r1.scaled(by: u)).scaled(by: e)
        let nextR3 = (r3 + r2.scaled(by: u) + r1.scaled(by: 0.5 * u * u)).scaled(by: e)

        r1 = nextR1
        r2 = nextR2
        r3 = nextR3

        if !isActive(epsilon: settleEpsilon) {
            r1 = .zero
            r2 = .zero
            r3 = .zero
            return prevSum
        }
        return prevSum - (nextR1 + nextR2 + nextR3)
    }

    private mutating func rescaleOmega(to requestedOmega: Float, preserveR1: Bool, preventReversal: Bool) {
        let oldW = max(omega, 0.5)
        var newW = max(requestedOmega, 0.5)

        if preventReversal, newW < oldW {
            let r3Norm2 = r3.normSquared
            if r3Norm2 > 1e-10 {
                let alpha = r2.dot(r3) / r3Norm2
                if alpha <= 0.0 {
                    newW = oldW
                } else if alpha < 1.0 {
                    let maxSafeRho = 1.0 / (1.0 - alpha)
                    let minSafeW = oldW / maxSafeRho
                    newW = max(newW, minSafeW)
                }
            }
        }

        let rho = oldW / newW
        let newR3 = r3.scaled(by: rho)
        let newR2 = newR3 + (r2 - r3).scaled(by: rho * rho)
        let newR1 = preserveR1 ? r1.scaled(by: rho) : .zero

        r1 = newR1
        r2 = newR2
        r3 = newR3
        omega = newW
    }
}

/// Asservissement de vitesse critique d'ordre 2 `(D + ω)^2 v = ω^2 v_cmd` pour commandes continues
/// (clavier `ZQSD`/flèches, inerties de relâchement et SpaceNavigator / SpaceMouse 6 axes).
///
/// Garantit une **continuité C² sur la position** (l'accélération démarre et revient progressivement à `0`
/// sans à-coup à l'appui, au relâchement ou lors de l'appui sur `⇧ Maj`).
public struct C2VelocityServo<V: C2Vector>: Sendable {
    public private(set) var v1: V = .zero
    public private(set) var velocity: V = .zero
    public private(set) var lastOmega: Float = 4.5

    public init() {}

    public var acceleration: V {
        (v1 - velocity).scaled(by: lastOmega)
    }

    public func isActive(target: V, epsilon: Float = 1e-4) -> Bool {
        let eps2 = epsilon * epsilon
        return target.normSquared > eps2 || velocity.normSquared > eps2 || v1.normSquared > eps2
    }

    public mutating func reset() {
        v1 = .zero
        velocity = .zero
    }

    /// Injecte un état `(velocity, acceleration)` instantané (ex. lors d'un relâchement ou de l'interruption d'une transition).
    public mutating func inject(velocity vel: V, acceleration acc: V, omega: Float) {
        let w = max(omega, 0.5)
        if lastOmega != w {
            lastOmega = w
        }
        velocity = vel
        v1 = vel + acc.scaled(by: 1.0 / w)
    }

    /// Avance `(v1, velocity)` vers `target` sur `dt` à la pulsation `omega` et retourne `Δq = ∫₀^dt v(τ) dτ`.
    public mutating func step(target: V, omega: Float, dt: Float, settleEpsilon: Float = 1e-4) -> V {
        let w = max(omega, 0.5)
        if abs(w - lastOmega) > 1e-4 {
            let currentAcc = (v1 - velocity).scaled(by: lastOmega)
            v1 = velocity + currentAcc.scaled(by: 1.0 / w)
            lastOmega = w
        }
        guard dt > 0 else { return .zero }

        let d1 = v1 - target
        let d2 = velocity - target
        let u = w * dt
        let e = exp(-u)

        let nextV1 = target + d1.scaled(by: e)
        let nextV = target + (d2 + d1.scaled(by: u)).scaled(by: e)

        let c2 = (1.0 - e) / w
        let c1 = (1.0 - e * (1.0 + u)) / w
        let deltaQ = target.scaled(by: dt) + d2.scaled(by: c2) + d1.scaled(by: c1)

        v1 = nextV1
        velocity = nextV

        if target.normSquared <= settleEpsilon * settleEpsilon,
           velocity.normSquared <= settleEpsilon * settleEpsilon,
           v1.normSquared <= settleEpsilon * settleEpsilon {
            v1 = .zero
            velocity = .zero
        }
        return deltaQ
    }
}

/// Trajectoire scalaire d'Hermite quintique à jerk minimal raccordant `(x0, v0, a0)` à `(x1, 0, 0)` sur `duration`.
public struct QuinticHermiteScalar: Sendable {
    public let c0: Float
    public let c1: Float
    public let c2: Float
    public let c3: Float
    public let c4: Float
    public let c5: Float
    public let duration: Float

    public init(from x0: Float, to x1: Float, v0: Float = 0, a0: Float = 0, duration: Float) {
        let T = max(duration, 1e-4)
        let dx = x1 - x0
        let k1 = T * v0
        let k2 = 0.5 * T * T * a0
        self.duration = T
        self.c0 = x0
        self.c1 = k1
        self.c2 = k2
        self.c3 = 10.0 * dx - 6.0 * k1 - 3.0 * k2
        self.c4 = -15.0 * dx + 8.0 * k1 + 3.0 * k2
        self.c5 = 6.0 * dx - 3.0 * k1 - k2
    }

    public func evaluate(elapsed: Float) -> (value: Float, velocity: Float, acceleration: Float) {
        if elapsed >= duration {
            let endVal = c0 + c1 + c2 + c3 + c4 + c5
            return (endVal, 0, 0)
        }
        let tau = max(0.0, min(1.0, elapsed / duration))
        let tau2 = tau * tau
        let tau3 = tau2 * tau
        let tau4 = tau3 * tau
        let tau5 = tau4 * tau

        let val = c0 + c1 * tau + c2 * tau2 + c3 * tau3 + c4 * tau4 + c5 * tau5
        let invT = 1.0 / duration
        let vel = (c1 + 2.0 * c2 * tau + 3.0 * c3 * tau2 + 4.0 * c4 * tau3 + 5.0 * c5 * tau4) * invT
        let acc = (2.0 * c2 + 6.0 * c3 * tau + 12.0 * c4 * tau2 + 20.0 * c5 * tau3) * (invT * invT)
        return (val, vel, acc)
    }
}
