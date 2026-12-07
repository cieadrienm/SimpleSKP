// DualShockState.swift — Modèle pur, mise en forme C² et suivi pavé tactile PS4/PS5 (cie Adrien M)
// Dépendances : uniquement Foundation et simd (compatible avec SimpleSKPCore sans AppKit/SwiftUI — G31).

import Foundation
import simd

/// Couche ergonomique active de la manette PS4 DualShock 4 / PS5 DualSense, reflétée par la barre LED RGB.
public enum DualShockControlLayer: String, CaseIterable, Identifiable, Sendable {
    /// Caméra en orbite douce autour du sujet (LED Ambre doux).
    case cameraOrbit = "orbit"
    /// Caméra en survol libre 6 axes type drone/cinéma (LED Cyan doux).
    case cameraFly = "fly"
    /// Caméra verrouillée : les sticks et gâchettes sculptent les vidéoprojecteurs / projecteurs lumière (LED Violet doux).
    case scenicSculpt = "sculpt"

    public var id: String { rawValue }

    public var badgeLabel: String {
        switch self {
        case .cameraOrbit:
            return "PS4·ORB"
        case .cameraFly:
            return "PS4·6D"
        case .scenicSculpt:
            return L("PS4·SCÈNE", "PS4·STAGE")
        }
    }

    public var displayName: String {
        switch self {
        case .cameraOrbit:
            return L("Orbite Spotlight DJI autour du sujet (ORB)", "DJI Spotlight Orbit Around Target (ORB)")
        case .cameraFly:
            return L("Vol Drone DJI Mode 2 (6D)", "DJI Mode 2 Drone Flight (6D)")
        case .scenicSculpt:
            return L("Sculpture scénique VP / Lumière (SCÈNE)", "Stage Sculpting VP / Light (STAGE)")
        }
    }

    public var shortTitle: String {
        switch self {
        case .cameraOrbit:
            return L("Orbite DJI", "DJI Orbit")
        case .cameraFly:
            return L("Drone 6D", "Drone 6D")
        case .scenicSculpt:
            return L("Sculpture Scène", "Stage Sculpt")
        }
    }

    public var ledDescription: String {
        switch self {
        case .cameraOrbit:
            return L("Ambre doux", "Soft Amber")
        case .cameraFly:
            return L("Cyan doux", "Soft Cyan")
        case .scenicSculpt:
            return L("Violet doux", "Soft Violet")
        }
    }
}

/// Sélecteur d'allure type drone DJI (`Cine` / `Normal` / `Sport`) d'un clic sur le stick gauche (`L3`).
public enum DualShockSpeedGear: Int, CaseIterable, Identifiable, Sendable {
    /// Mode `Cine` DJI (`×0.32`) : mouvement ultra-lent de précision.
    case velvet = 0
    /// Mode `Normal` DJI (`×1.00`) : allure nominale très douce par défaut.
    case normal = 1
    /// Mode `Sport` DJI (`×3.20`) : allure rapide de repérage (équivalent `⇧ Maj`).
    case fast = 2

    public static let cine: DualShockSpeedGear = .velvet
    public static let sport: DualShockSpeedGear = .fast

    public var id: Int { rawValue }

    public var multiplier: Float {
        switch self {
        case .velvet: return 0.32
        case .normal: return 1.00
        case .fast: return 3.20
        }
    }

    public var lightGain: Float {
        switch self {
        case .velvet: return 0.65
        case .normal: return 1.00
        case .fast: return 1.45
        }
    }

    public var next: DualShockSpeedGear {
        switch self {
        case .velvet: return .normal
        case .normal: return .fast
        case .fast: return .velvet
        }
    }

    public var displayName: String {
        switch self {
        case .velvet:
            return L("Cine ×0,32 (précision)", "Cine ×0.32 (precision)")
        case .normal:
            return L("Normal ×1,0", "Normal ×1.0")
        case .fast:
            return L("Sport ×3,2 (repérage)", "Sport ×3.2 (scouting)")
        }
    }

    public var shortLabel: String {
        switch self {
        case .velvet: return "CINE"
        case .normal: return "NORM"
        case .fast: return "SPORT"
        }
    }
}

/// État analogique continu filtré (zone morte circulaire + courbe cubique de précision) émis par la manette.
public struct DualShockAnalogState: Equatable, Sendable {
    /// Stick gauche `(x: gauche/droite, y: bas/haut)` dans `[-1, +1]`.
    public var leftStick: SIMD2<Float> = .zero
    /// Stick droit `(x: gauche/droite, y: bas/haut)` dans `[-1, +1]`.
    public var rightStick: SIMD2<Float> = .zero
    /// Gâchette analogique `L2` dans `[0, 1]`.
    public var leftTrigger: Float = 0
    /// Gâchette analogique `R2` dans `[0, 1]`.
    public var rightTrigger: Float = 0
    /// Croix directionnelle maintenue `(x: gauche/droite, y: bas/haut)` dans `[-1, +1]`.
    public var dpad: SIMD2<Float> = .zero
    /// Vitesse angulaire gyroscope `(pitch, yaw, roll)` en rad/s — non nulle uniquement tant que l'embrayage `PS` est maintenu.
    public var gyroRate: SIMD3<Float> = .zero
    /// Inclinaison relative `(rollDeg, pitchDeg)` en degrés depuis l'instant où `PS` a été enfoncé (`0°` à l'appui, zéro saut).
    public var gyroTiltDeltaDeg: SIMD2<Float> = .zero
    /// Vrai tant que le bouton `PS` d'embrayage gyroscope est maintenu.
    public var isGyroClutchHeld: Bool = false

    public init(
        leftStick: SIMD2<Float> = .zero,
        rightStick: SIMD2<Float> = .zero,
        leftTrigger: Float = 0,
        rightTrigger: Float = 0,
        dpad: SIMD2<Float> = .zero,
        gyroRate: SIMD3<Float> = .zero,
        gyroTiltDeltaDeg: SIMD2<Float> = .zero,
        isGyroClutchHeld: Bool = false
    ) {
        self.leftStick = leftStick
        self.rightStick = rightStick
        self.leftTrigger = leftTrigger
        self.rightTrigger = rightTrigger
        self.dpad = dpad
        self.gyroRate = gyroRate
        self.gyroTiltDeltaDeg = gyroTiltDeltaDeg
        self.isGyroClutchHeld = isGyroClutchHeld
    }

    public static let zero = DualShockAnalogState()

    public var isZero: Bool {
        simd_length_squared(leftStick) < 1e-8
            && simd_length_squared(rightStick) < 1e-8
            && leftTrigger < 1e-4
            && rightTrigger < 1e-4
            && simd_length_squared(dpad) < 1e-8
            && (!isGyroClutchHeld || (simd_length_squared(gyroRate) < 1e-6 && simd_length_squared(gyroTiltDeltaDeg) < 1e-4))
    }
}

/// Actions discrètes déclenchées sur front montant des boutons de la DualShock 4 / DualSense.
public enum DualShockAction: Equatable, Sendable {
    /// `L1` : Scène SketchUp ou cue Millumin précédent.
    case previousPresetOrScene
    /// `R1` : Scène SketchUp ou cue Millumin suivant.
    case nextPresetOrScene
    /// `✕` (Croix) : Action Sud (Caméra : réinitialiser la vue `Z` ; Sculpture : viser à la verticale douche 90°).
    case buttonSouthCross
    /// `○` (Rond) : Action Est (Caméra : cadrer tout `⇧Z` ; Sculpture : regarder depuis le VP sélectionné).
    case buttonEastCircle
    /// `□` (Carré) : Action Ouest (Caméra : cycle du style de rendu ; Sculpture : activer/couper le VP sélectionné).
    case buttonWestSquare
    /// `△` (Triangle) : Action Nord (Caméra : afficher/masquer les frustums 3D ; Sculpture : symétrie Jardin ↔ Cour).
    case buttonNorthTriangle
    /// Clic physique du pavé tactile central : afficher/masquer les mires / projecteurs actifs.
    case touchpadClick
    /// `Options` (bouton menu droit) : afficher/masquer l'aide manette (HUD).
    case toggleHUDHelp
    /// `D-Pad Gauche` (front montant discret) : projecteur précédent.
    case dpadLeftTap
    /// `D-Pad Droite` (front montant discret) : projecteur suivant.
    case dpadRightTap
    /// `D-Pad Haut` (front montant discret).
    case dpadUpTap
    /// `D-Pad Bas` (front montant discret).
    case dpadDownTap
}

/// Mise en forme mathématique sans ressaut pour sticks analogiques, gâchettes et bascule `Share` (tap vs maintien).
public enum DualShockSignalShaper {
    public static let stickDeadzone: Float = 0.09
    public static let triggerDeadzone: Float = 0.025
    public static let shareHoldThresholdSeconds: Double = 0.26

    /// Zone morte radiale circulaire + courbe cubique douce `0.08 * m + 0.92 * m³` préservant exactement la direction 2D.
    public static func shapeStick(x: Float, y: Float, deadzone: Float = stickDeadzone) -> SIMD2<Float> {
        let raw = SIMD2<Float>(
            min(max(x, -1.0), 1.0),
            min(max(y, -1.0), 1.0)
        )
        let mag = min(simd_length(raw), 1.0)
        guard mag > deadzone else { return .zero }
        let dir = raw / mag
        let rescaled = min(max((mag - deadzone) / max(1.0 - deadzone, 1e-4), 0.0), 1.0)
        let curved = 0.08 * rescaled + 0.92 * rescaled * rescaled * rescaled
        return dir * curved
    }

    /// Mise en forme douce d'une gâchette analogique `L2` / `R2` (`0..1`).
    public static func shapeTrigger(_ raw: Float, deadzone: Float = triggerDeadzone) -> Float {
        let clamped = min(max(raw, 0.0), 1.0)
        guard clamped > deadzone else { return 0 }
        let rescaled = (clamped - deadzone) / max(1.0 - deadzone, 1e-4)
        return 0.15 * rescaled + 0.85 * rescaled * rescaled
    }

    /// Extrait `(rollDeg, pitchDeg)` sans blocage de cardan à partir du vecteur gravité `GCMotion`.
    public static func gravityAnglesDegrees(_ g: SIMD3<Float>) -> SIMD2<Float> {
        let rollDenom = max(0.20, hypot(g.y, g.z))
        let rollDeg = atan2(g.x, rollDenom) * (180.0 / .pi)
        let pitchDeg = atan2(g.y, max(0.20, -g.z)) * (180.0 / .pi)
        return SIMD2<Float>(rollDeg, pitchDeg)
    }
}

/// Machine à états hybride « Tap court = bascule verrouillée / Maintien = embrayage momentané » pour le bouton `Share`.
public struct DualShockModeSwitcher: Sendable {
    public private(set) var activeLayer: DualShockControlLayer
    public private(set) var preferredCameraLayer: DualShockControlLayer
    private var sharePressStartTime: Double? = nil
    private var layerBeforeSharePress: DualShockControlLayer = .cameraOrbit

    public init(defaultCameraLayer: DualShockControlLayer = .cameraOrbit) {
        let cam: DualShockControlLayer = (defaultCameraLayer == .cameraFly) ? .cameraFly : .cameraOrbit
        self.activeLayer = cam
        self.preferredCameraLayer = cam
        self.layerBeforeSharePress = cam
    }

    public mutating func setLayer(_ layer: DualShockControlLayer) {
        activeLayer = layer
        if layer == .cameraOrbit || layer == .cameraFly {
            preferredCameraLayer = layer
        }
    }

    /// Clic `R3` : bascule entre Orbite (`ORB`) et Vol libre (`6D`), ou ressort du mode Sculpture vers la caméra.
    public mutating func toggleCameraModeR3() -> DualShockControlLayer {
        switch activeLayer {
        case .cameraOrbit:
            activeLayer = .cameraFly
            preferredCameraLayer = .cameraFly
        case .cameraFly:
            activeLayer = .cameraOrbit
            preferredCameraLayer = .cameraOrbit
        case .scenicSculpt:
            activeLayer = preferredCameraLayer
        }
        return activeLayer
    }

    public mutating func handleSharePressed(at now: Double) -> DualShockControlLayer {
        guard sharePressStartTime == nil else { return activeLayer }
        sharePressStartTime = now
        layerBeforeSharePress = activeLayer
        if activeLayer != .scenicSculpt {
            activeLayer = .scenicSculpt
        }
        return activeLayer
    }

    public mutating func handleShareReleased(at now: Double) -> DualShockControlLayer {
        guard let start = sharePressStartTime else { return activeLayer }
        sharePressStartTime = nil
        let heldDuration = max(0.0, now - start)

        if heldDuration >= DualShockSignalShaper.shareHoldThresholdSeconds {
            // Maintien long (>= 260 ms) : embrayage momentané -> retour automatique à la caméra au relâchement
            activeLayer = preferredCameraLayer
        } else {
            // Tap court (< 260 ms) : bascule franche Caméra <-> Sculpture
            if layerBeforeSharePress == .scenicSculpt {
                activeLayer = preferredCameraLayer
            } else {
                activeLayer = .scenicSculpt
            }
        }
        return activeLayer
    }

    /// Cancels an in-progress `Share` press (e.g. on focus loss) so subsequent presses do not desync.
    public mutating func cancelPendingShareHold() {
        guard sharePressStartTime != nil else { return }
        sharePressStartTime = nil
        activeLayer = layerBeforeSharePress
    }
}

/// Suivi capacitif 1 doigt et 2 doigts sans saut à la pose ni au levé sur le pavé tactile DualShock 4 / DualSense.
/// (`GCControllerDirectionPad` renvoie `(0, 0)` lorsqu'aucun doigt ne touche la surface.)
public struct DualShockTouchpadTracker: Sendable {
    private struct FingerSlot: Sendable {
        var isTouching: Bool = false
        var lastPoint: SIMD2<Float> = .zero

        mutating func update(x: Float, y: Float) -> SIMD2<Float> {
            // Apple GameController ramène exactement à (0, 0) au relâchement du doigt
            if abs(x) < 1e-6 && abs(y) < 1e-6 {
                isTouching = false
                lastPoint = .zero
                return .zero
            }
            let current = SIMD2<Float>(x, y)
            if !isTouching {
                isTouching = true
                lastPoint = current
                return .zero
            }
            let rawDelta = current - lastPoint
            lastPoint = current
            // Garde anti-téléportation si l'utilisateur change brusquement de doigt
            if simd_length(rawDelta) > 0.35 {
                return .zero
            }
            return rawDelta
        }

        mutating func reset() {
            isTouching = false
            lastPoint = .zero
        }
    }

    public enum TouchEvent: Equatable, Sendable {
        case none
        case oneFingerDelta(SIMD2<Float>)
        case twoFingerDeltaY(Float)
    }

    private var primary = FingerSlot()
    private var secondary = FingerSlot()
    private var lastTwoFingerTime: Double = -10.0

    public init() {}

    public var isTouching: Bool {
        primary.isTouching || secondary.isTouching
    }

    public mutating func reset() {
        primary.reset()
        secondary.reset()
        lastTwoFingerTime = -10.0
    }

    public mutating func update(
        primaryX: Float,
        primaryY: Float,
        secondaryX: Float,
        secondaryY: Float,
        timestamp: Double
    ) -> TouchEvent {
        let d1 = primary.update(x: primaryX, y: primaryY)
        let d2 = secondary.update(x: secondaryX, y: secondaryY)

        if primary.isTouching && secondary.isTouching {
            lastTwoFingerTime = timestamp
            let avgDY = 0.5 * (d1.y + d2.y)
            return abs(avgDY) > 1e-5 ? .twoFingerDeltaY(avgDY) : .none
        }

        // Garde de 90 ms après un geste à 2 doigts pour éviter un saut 1 doigt en levant les doigts l'un après l'autre
        if timestamp - lastTwoFingerTime < 0.09 {
            return .none
        }

        if primary.isTouching, simd_length_squared(d1) > 1e-10 {
            return .oneFingerDelta(d1)
        }
        if secondary.isTouching, simd_length_squared(d2) > 1e-10 {
            return .oneFingerDelta(d2)
        }
        return .none
    }
}
