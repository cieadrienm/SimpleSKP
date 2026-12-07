import AppKit
import SceneKit
import simd
import XCTest
@testable import SimpleSKPCore
@testable import SimpleSKPViewport

@MainActor
final class DualShockTests: XCTestCase {

    // MARK: - 1. Signal Shaper (Deadzone, Radial Direction, Cubic Curve, Triggers & Gravity)

    func testStickCircularDeadzoneAndDirectionPreservation() {
        // Inside 0.09 radial deadzone -> strictly zero
        XCTAssertEqual(DualShockSignalShaper.shapeStick(x: 0.05, y: -0.05), .zero)
        XCTAssertEqual(DualShockSignalShaper.shapeStick(x: 0.089, y: 0.0), .zero)

        // Diagonal deflection preserves exact 2D unit direction (no axial cross-shaped snapping)
        let raw = SIMD2<Float>(0.42, -0.63)
        let shaped = DualShockSignalShaper.shapeStick(x: raw.x, y: raw.y)
        XCTAssertGreaterThan(simd_length(shaped), 0.05)
        let rawDir = simd_normalize(raw)
        let shapedDir = simd_normalize(shaped)
        XCTAssertEqual(shapedDir.x, rawDir.x, accuracy: 1e-5)
        XCTAssertEqual(shapedDir.y, rawDir.y, accuracy: 1e-5)

        // Full deflection reaches unit magnitude
        let full = DualShockSignalShaper.shapeStick(x: 0.0, y: 1.0)
        XCTAssertEqual(full.x, 0.0, accuracy: 1e-6)
        XCTAssertEqual(full.y, 1.0, accuracy: 1e-5)
    }

    func testTriggerShapingAndGravityAngles() {
        XCTAssertEqual(DualShockSignalShaper.shapeTrigger(0.01), 0.0, accuracy: 1e-6)
        let mid = DualShockSignalShaper.shapeTrigger(0.5)
        XCTAssertGreaterThan(mid, 0.15)
        XCTAssertLessThan(mid, 0.5)
        XCTAssertEqual(DualShockSignalShaper.shapeTrigger(1.0), 1.0, accuracy: 1e-5)

        // Flat horizontal controller at rest: gravity = (0, 0, -1) -> (0°, 0°)
        let flat = DualShockSignalShaper.gravityAnglesDegrees(SIMD3<Float>(0, 0, -1))
        XCTAssertEqual(flat.x, 0, accuracy: 1e-4)
        XCTAssertEqual(flat.y, 0, accuracy: 1e-4)

        // Tilted right and pitched: finite, gimbal-lock-free angles
        let tilted = DualShockSignalShaper.gravityAnglesDegrees(simd_normalize(SIMD3<Float>(0.5, 0.3, -0.8)))
        XCTAssertTrue(tilted.x.isFinite && tilted.y.isFinite)
        XCTAssertGreaterThan(tilted.x, 20.0)
        XCTAssertGreaterThan(tilted.y, 15.0)
    }

    // MARK: - 2. Hybrid Mode Switcher (R3 & Share Tap vs Hold Clutch)

    func testModeSwitcherR3AndHybridShareTapVsHold() {
        var switcher = DualShockModeSwitcher(defaultCameraLayer: .cameraOrbit)
        XCTAssertEqual(switcher.activeLayer, .cameraOrbit)

        // R3 toggles ORB <-> 6D and remembers preferredCameraLayer
        XCTAssertEqual(switcher.toggleCameraModeR3(), .cameraFly)
        XCTAssertEqual(switcher.preferredCameraLayer, .cameraFly)

        // Short tap (< 260 ms) on Share locks into .scenicSculpt
        XCTAssertEqual(switcher.handleSharePressed(at: 10.00), .scenicSculpt)
        XCTAssertEqual(switcher.handleShareReleased(at: 10.12), .scenicSculpt)

        // Short tap again exits .scenicSculpt back to preferredCameraLayer (.cameraFly)
        XCTAssertEqual(switcher.handleSharePressed(at: 11.00), .scenicSculpt)
        XCTAssertEqual(switcher.handleShareReleased(at: 11.10), .cameraFly)

        // Long hold (>= 260 ms) acts as momentary clutch: enters .scenicSculpt on press, returns to .cameraFly on release
        XCTAssertEqual(switcher.handleSharePressed(at: 12.00), .scenicSculpt)
        XCTAssertEqual(switcher.handleShareReleased(at: 12.40), .cameraFly)

        // Clicking R3 while locked in .scenicSculpt also returns to preferredCameraLayer
        _ = switcher.handleSharePressed(at: 13.00)
        _ = switcher.handleShareReleased(at: 13.05)
        XCTAssertEqual(switcher.activeLayer, .scenicSculpt)
        XCTAssertEqual(switcher.toggleCameraModeR3(), .cameraFly)
    }

    // MARK: - 3. Capacitive Touchpad Tracker (Zero Jump on Touch/Lift & 2-Finger 90 ms Guard)

    func testTouchpadOneFingerZeroJumpAndTwoFingerGuard() {
        var tracker = DualShockTouchpadTracker()

        // Initial touch far from (0, 0) must anchor silently without any jump
        let down = tracker.update(primaryX: -0.65, primaryY: 0.45, secondaryX: 0, secondaryY: 0, timestamp: 1.00)
        XCTAssertEqual(down, .none)
        XCTAssertTrue(tracker.isTouching)

        // Smooth 1-finger slide emits exact delta
        let slide = tracker.update(primaryX: -0.55, primaryY: 0.40, secondaryX: 0, secondaryY: 0, timestamp: 1.016)
        guard case .oneFingerDelta(let d1) = slide else {
            return XCTFail("Expected 1-finger delta")
        }
        XCTAssertEqual(d1.x, 0.10, accuracy: 1e-5)
        XCTAssertEqual(d1.y, -0.05, accuracy: 1e-5)

        // Lifting finger sends (0, 0) from GCControllerDirectionPad -> must emit .none (zero jump!)
        let lift = tracker.update(primaryX: 0, primaryY: 0, secondaryX: 0, secondaryY: 0, timestamp: 1.032)
        XCTAssertEqual(lift, .none)
        XCTAssertFalse(tracker.isTouching)

        // 2-finger vertical fader + 90 ms post-release guard
        _ = tracker.update(primaryX: -0.3, primaryY: 0.1, secondaryX: 0.3, secondaryY: 0.1, timestamp: 2.00)
        let twoSlide = tracker.update(primaryX: -0.3, primaryY: 0.25, secondaryX: 0.3, secondaryY: 0.25, timestamp: 2.02)
        guard case .twoFingerDeltaY(let dy) = twoSlide else {
            return XCTFail("Expected 2-finger vertical delta")
        }
        XCTAssertEqual(dy, 0.15, accuracy: 1e-5)

        // Lifting second finger first while first finger moves slightly within 90 ms -> suppressed!
        let guarded = tracker.update(primaryX: -0.25, primaryY: 0.28, secondaryX: 0, secondaryY: 0, timestamp: 2.06)
        XCTAssertEqual(guarded, .none)

        // After 90 ms guard expires, 1-finger tracking resumes cleanly
        let resumed = tracker.update(primaryX: -0.20, primaryY: 0.28, secondaryX: 0, secondaryY: 0, timestamp: 2.15)
        guard case .oneFingerDelta(let dResumed) = resumed else {
            return XCTFail("Expected resumed 1-finger delta after 90 ms guard")
        }
        XCTAssertEqual(dResumed.x, 0.05, accuracy: 1e-5)
    }

    // MARK: - 4. CameraRig Z-Up Layers (`ORB`, `6D`, `SCÈNE` Lock, `Croix ↑/↓` Optical Focal & 0 % Idle)

    func testCameraRigOrbitFlyScenicLockAndFOV() {
        let view = ViewportView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        view.present(ViewportScene(model: SyntheticModel.cube()))
        let dt: Float = 1.0 / 60.0

        // 1. Layer ORB (DJI Spotlight): rightStick.x orbits around target, rightStick.y zooms in, R2 cranes eye + target up along +Z
        let p0 = view.rig.pose
        let t0 = p0.target
        view.applyDualShockInput(
            analog: DualShockAnalogState(rightStick: SIMD2<Float>(0.8, 0.7), rightTrigger: 0.6),
            layer: .cameraOrbit,
            speedGear: .normal
        )
        XCTAssertTrue(view.rig.isMoving)
        for _ in 0..<30 { view.rig.step(dt: dt) }
        XCTAssertNotEqual(view.rig.pose.yaw, p0.yaw)
        XCTAssertLessThan(view.rig.pose.distance, p0.distance)
        XCTAssertGreaterThan(view.rig.pose.target.z, t0.z, "R2 in ORB cranes target +Z smoothly")

        // Settle to 0 % CPU idle
        view.resetDualShockInput()
        for _ in 0..<240 { view.rig.step(dt: dt) }
        XCTAssertFalse(view.rig.isMoving, "CameraRig must settle to 0 % CPU idle once sticks return to zero")

        // 2. Layer 6D (DJI Mode 2): leftStick.y climbs +Z, leftStick.x > 0 turns yaw right (dYaw < 0),
        // rightStick.y moves horizontally forward (never diving Z even when pitched!), and R2 tilts gimbal up
        let pFly0 = view.rig.pose
        view.applyDualShockInput(
            analog: DualShockAnalogState(
                leftStick: SIMD2<Float>(0.8, 0.0),
                rightStick: SIMD2<Float>(0.0, 1.0),
                rightTrigger: 0.5
            ),
            layer: .cameraFly,
            speedGear: .sport
        )
        for _ in 0..<25 { view.rig.step(dt: dt) }
        XCTAssertGreaterThan(simd_distance(view.rig.pose.position, pFly0.position), 0.05)
        XCTAssertEqual(view.rig.pose.position.z, pFly0.position.z, accuracy: 1e-5, "DJI Mode 2 forward stick must stay strictly level along Z")
        XCTAssertLessThan(view.rig.pose.yaw, pFly0.yaw, "Pushing left stick right turns drone yaw right (dYaw < 0 in Z-up)")
        XCTAssertGreaterThan(view.rig.pose.pitch, pFly0.pitch, "R2 gimbal dial tilts camera pitch upward")

        view.resetDualShockInput()
        for _ in 0..<240 { view.rig.step(dt: dt) }
        XCTAssertFalse(view.rig.isMoving)

        // 3. Layer SCÈNE: camera sticks & triggers are 100 % locked, while transversal D-Pad ↑ adjusts optical FOV
        let lockedPose = view.rig.pose
        let fov0 = view.fieldOfView
        view.applyDualShockInput(
            analog: DualShockAnalogState(
                leftStick: SIMD2<Float>(1.0, 1.0),
                rightStick: SIMD2<Float>(-1.0, 1.0),
                leftTrigger: 1.0,
                rightTrigger: 0.0,
                dpad: SIMD2<Float>(0, 1.0)
            ),
            layer: .scenicSculpt,
            speedGear: .normal
        )
        for _ in 0..<25 { view.rig.step(dt: dt) }
        XCTAssertEqual(simd_distance(view.rig.pose.position, lockedPose.position), 0, accuracy: 1e-6)
        XCTAssertEqual(view.rig.pose.yaw, lockedPose.yaw, accuracy: 1e-6)
        XCTAssertEqual(view.rig.pose.pitch, lockedPose.pitch, accuracy: 1e-6)
        XCTAssertLessThan(view.fieldOfView, fov0, "Transversal D-Pad ↑ zooms into longer optical focal length (narrower FOV)")

        view.resetDualShockInput()
        for _ in 0..<240 { view.rig.step(dt: dt) }
        XCTAssertFalse(view.rig.isMoving)
    }

    func testCancelPendingShareHoldAndSecondaryOnlyTouchpad() {
        // Focus loss while holding Share must cleanly exit momentary .scenicSculpt
        var switcher = DualShockModeSwitcher(defaultCameraLayer: .cameraOrbit)
        XCTAssertEqual(switcher.handleSharePressed(at: 5.0), .scenicSculpt)
        switcher.cancelPendingShareHold()
        XCTAssertEqual(switcher.activeLayer, .cameraOrbit)

        // Touchpad with only secondary finger active must still track 1-finger delta smoothly
        var tracker = DualShockTouchpadTracker()
        XCTAssertEqual(tracker.update(primaryX: 0, primaryY: 0, secondaryX: 0.20, secondaryY: -0.10, timestamp: 1.0), .none)
        let delta = tracker.update(primaryX: 0, primaryY: 0, secondaryX: 0.35, secondaryY: 0.05, timestamp: 1.02)
        guard case .oneFingerDelta(let d) = delta else {
            return XCTFail("Expected 1-finger delta when only secondary finger touches")
        }
        XCTAssertEqual(d.x, 0.15, accuracy: 1e-5)
        XCTAssertEqual(d.y, 0.15, accuracy: 1e-5)
    }
}
