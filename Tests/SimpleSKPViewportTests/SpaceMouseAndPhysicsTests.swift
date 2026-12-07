import AppKit
import SceneKit
import simd
import XCTest
@testable import SimpleSKPCore
@testable import SimpleSKPViewport

@MainActor
final class SpaceMouseAndPhysicsTests: XCTestCase {

    // MARK: - 1. SpaceMouse HID Report Decoder

    func testDecodeSplit6ByteTranslationAndRotationReports() {
        var decoder = SpaceMouseReportDecoder()

        // Report 1 with leading reportID byte: tx = +175, ty = -175, tz = -175
        let txBytes: [UInt8] = [0x01, 0xAF, 0x00, 0x51, 0xFF, 0x51, 0xFF]
        let evt1 = decoder.decode(reportID: 1, bytes: txBytes)
        XCTAssertNotNil(evt1)
        XCTAssertTrue(decoder.hasRawDeflection)

        // Report 2 without leading reportID byte: rx = +200, ry = +150 (-> roll < 0), rz = -220 (-> yaw > 0)
        let rxBytes: [UInt8] = [0xC8, 0x00, 0x96, 0x00, 0x24, 0xFF]
        let evt2 = decoder.decode(reportID: 2, bytes: rxBytes)
        XCTAssertNotNil(evt2)

        let axes = decoder.normalizedAxes
        // 175 / 350 = 0.5 -> rescaled = (0.5 - 0.08)/0.92 = 0.45652 -> 0.08*m + 0.92*m^3 = 0.124055
        XCTAssertEqual(axes.right, 0.124055, accuracy: 1e-4)
        XCTAssertEqual(axes.forward, 0.124055, accuracy: 1e-4)
        XCTAssertEqual(axes.up, 0.124055, accuracy: 1e-4)
        XCTAssertGreaterThan(axes.pitch, 0.10)
        XCTAssertLessThan(axes.roll, -0.04)
        XCTAssertGreaterThan(axes.yaw, 0.15) // rz < 0 (CCW) -> yaw > 0
    }

    func testDecodeUnified12ByteReport1() {
        var decoder = SpaceMouseReportDecoder()
        // 13 bytes (reportID 1 + 6 Int16 LE):
        // tx = -350 (left), ty = +350 (pull back), tz = +350 (push down),
        // rx = -350 (pitch down), ry = -350 (roll right -> roll = +1), rz = +350 (CW twist -> yaw = -1)
        let packet: [UInt8] = [
            0x01,
            0xA2, 0xFE, // tx = -350
            0x5E, 0x01, // ty = +350
            0x5E, 0x01, // tz = +350
            0xA2, 0xFE, // rx = -350
            0xA2, 0xFE, // ry = -350
            0x5E, 0x01, // rz = +350
        ]

        let event = decoder.decode(reportID: 1, bytes: packet)
        guard case .motion(let axes) = event else {
            return XCTFail("Expected .motion event from 12-byte Report 1")
        }
        XCTAssertEqual(axes.right, -1.0, accuracy: 1e-4)
        XCTAssertEqual(axes.forward, -1.0, accuracy: 1e-4)
        XCTAssertEqual(axes.up, -1.0, accuracy: 1e-4)
        XCTAssertEqual(axes.pitch, -1.0, accuracy: 1e-4)
        XCTAssertEqual(axes.roll, 1.0, accuracy: 1e-4)
        XCTAssertEqual(axes.yaw, -1.0, accuracy: 1e-4)
        XCTAssertTrue(decoder.isEmulatingSystemMouseButton) // rawTz = +350 > 190
    }

    func testButtonReportRisingEdgeAndPowerMateDetection() {
        var decoder = SpaceMouseReportDecoder()

        // Press left button (bit 0)
        let first = decoder.decode(reportID: 3, bytes: [0x03, 0x01, 0x00])
        XCTAssertEqual(first, .buttons(pressedMask: 0x01, currentMask: 0x01))
        XCTAssertTrue(decoder.isEmulatingSystemMouseButton)

        // Holding left button while pressing right button (bit 1): only bit 1 is newly pressed
        let second = decoder.decode(reportID: 3, bytes: [0x03, 0x03, 0x00])
        XCTAssertEqual(second, .buttons(pressedMask: 0x02, currentMask: 0x03))

        // Release all buttons
        let release = decoder.decode(reportID: 3, bytes: [0x03, 0x00, 0x00])
        XCTAssertEqual(release, .buttons(pressedMask: 0x00, currentMask: 0x00))
        XCTAssertFalse(decoder.isEmulatingSystemMouseButton)
    }

    func testRawDeflectionTriggersInsideDeadzoneForInstantCursorLock() {
        var decoder = SpaceMouseReportDecoder()
        // tx = +10 (~2.8 % of 350): resting optical drift — hasRawDeflection is true, but cursor must NOT lock!
        _ = decoder.decode(reportID: 1, bytes: [0x01, 0x0A, 0x00, 0x00, 0x00, 0x00, 0x00])
        XCTAssertTrue(decoder.hasRawDeflection, "Low-level deflection detects |raw| > 2")
        XCTAssertFalse(decoder.needsCursorLock, "Small resting optical drift (10/350) must never freeze the system mouse cursor")
        XCTAssertTrue(decoder.normalizedAxes.isZero, "Camera deadzone must filter micro-tremors")

        // tx = +24 (~6.8 % of 350): deliberate push inside 8 % camera deadzone yet 2× before PowerMate's 12.5 % (44/350)
        _ = decoder.decode(reportID: 1, bytes: [0x01, 0x18, 0x00, 0x00, 0x00, 0x00, 0x00])
        XCTAssertTrue(decoder.needsCursorLock, "PowerMate cursor lock must engage once |raw| > 18 (~5.1 %)")
        XCTAssertTrue(decoder.normalizedAxes.isZero, "Still inside 8 % camera deadzone")
    }

    // MARK: - 2. Strictly C²-Continuous Physics Primitives

    func testC2PointerChannelDisplacementConservationAndZeroJump() {
        var channel = C2PointerChannel<Float>(omega: 45.0)
        channel.addImpulse(1.25, dragOmega: 45.0, time: 1.0)

        // Immediately after impulse, velocity and acceleration remain strictly 0 (C² continuity)
        XCTAssertEqual(channel.velocity, 0, accuracy: 1e-6)
        XCTAssertEqual(channel.acceleration, 0, accuracy: 1e-6)

        var accumulated: Float = 0
        var prevVel = channel.velocity
        let dt: Float = 1.0 / 120.0
        for step in 0..<240 {
            let delta = channel.step(dt: dt, settleEpsilon: 1e-5)
            accumulated += delta
            if step == 0 {
                // First 120 Hz sample has finite, bounded velocity buildup (no Dirac jump)
                XCTAssertLessThan(abs(channel.velocity - prevVel), 5.0)
            }
            prevVel = channel.velocity
        }
        while channel.isActive(epsilon: 1e-5) {
            accumulated += channel.step(dt: dt, settleEpsilon: 1e-5)
        }
        XCTAssertEqual(accumulated, 1.25, accuracy: 1e-3)
        XCTAssertFalse(channel.isActive(epsilon: 1e-5))

        // Also verify C² continuity of velocity & acceleration across releaseMotion coast rescale
        var coastChannel = C2PointerChannel<Float>(omega: 45.0)
        coastChannel.addImpulse(1.25, dragOmega: 45.0, time: 2.0)
        for _ in 0..<5 { _ = coastChannel.step(dt: dt, settleEpsilon: 1e-5) }
        let velBeforeCoast = coastChannel.velocity
        let accBeforeCoast = coastChannel.acceleration
        coastChannel.releaseMotion(coastOmega: 12.0, time: 2.04)
        XCTAssertEqual(coastChannel.velocity, velBeforeCoast, accuracy: 1e-4)
        XCTAssertEqual(coastChannel.acceleration, accBeforeCoast, accuracy: 1e-2)
    }

    func testC2VelocityServoSmoothAccelerationAcrossTargetAndOmegaChanges() {
        var servo = C2VelocityServo<SIMD3<Float>>()
        let dt: Float = 1.0 / 120.0
        let target = SIMD3<Float>(2.0, -1.0, 0.5)

        _ = servo.step(target: target, omega: 14.0, dt: dt)
        // Velocity begins smoothly from 0 without instantaneous step
        XCTAssertLessThan(simd_length(servo.velocity), 0.1)

        for _ in 0..<60 {
            _ = servo.step(target: target, omega: 14.0, dt: dt)
        }
        let velocityBeforeRelease = servo.velocity
        let accelBeforeRelease = servo.acceleration

        // Abruptly drop target to 0 with softer release omega: velocity must not jump
        _ = servo.step(target: .zero, omega: 9.5, dt: dt)
        XCTAssertLessThan(simd_distance(servo.velocity, velocityBeforeRelease), 0.25)
        XCTAssertTrue(accelBeforeRelease.x.isFinite && servo.acceleration.x.isFinite)

        for _ in 0..<240 {
            _ = servo.step(target: .zero, omega: 9.5, dt: dt)
        }
        XCTAssertFalse(servo.isActive(target: .zero))
        XCTAssertEqual(simd_length(servo.velocity), 0, accuracy: 1e-5)
    }

    func testQuinticHermiteScalarBoundaryConditionsAndMidFlightHandoff() {
        let curve = QuinticHermiteScalar(from: 2.0, to: 12.0, v0: 0.0, a0: 0.0, duration: 0.8)
        let s0 = curve.evaluate(elapsed: 0.0)
        XCTAssertEqual(s0.value, 2.0, accuracy: 1e-5)
        XCTAssertEqual(s0.velocity, 0.0, accuracy: 1e-5)
        XCTAssertEqual(s0.acceleration, 0.0, accuracy: 1e-5)

        // Mid-flight re-target at t = 0.3 s preserves exact position, velocity, and acceleration
        let mid = curve.evaluate(elapsed: 0.3)
        let retargeted = QuinticHermiteScalar(
            from: mid.value,
            to: -4.0,
            v0: mid.velocity,
            a0: mid.acceleration,
            duration: 0.6
        )
        let r0 = retargeted.evaluate(elapsed: 0.0)
        XCTAssertEqual(r0.value, mid.value, accuracy: 1e-4)
        XCTAssertEqual(r0.velocity, mid.velocity, accuracy: 1e-4)
        XCTAssertEqual(r0.acceleration, mid.acceleration, accuracy: 1e-3)

        let end = retargeted.evaluate(elapsed: 0.6)
        XCTAssertEqual(end.value, -4.0, accuracy: 1e-5)
        XCTAssertEqual(end.velocity, 0.0, accuracy: 1e-5)
        XCTAssertEqual(end.acceleration, 0.0, accuracy: 1e-5)
    }

    // MARK: - 3. Z-Up ViewportView & CameraRig SpaceNavigator Modes (ORB & 6D)

    private func makeCubeViewport() -> ViewportView {
        let view = ViewportView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        view.present(ViewportScene(model: SyntheticModel.cube()))
        return view
    }

    func testSpaceMouseDefaultOrbitPreservesTargetAndOrbitsInZUp() {
        let view = makeCubeViewport()
        let rig = view.rig
        rig.spaceMouseMode = .orbit
        let initialTarget = rig.pose.target
        let initialDistance = rig.pose.distance
        let initialYaw = rig.pose.yaw
        let initialZ = rig.pose.position.z

        // Push cap right + pull cap up in default ORB mode
        let axes = SpaceMouseAxes(right: 0.8, forward: 0, up: 0.6, pitch: 0, roll: 0, yaw: 0)
        view.applySpaceMouseInput(axes: axes, shift: false, option: false)
        XCTAssertTrue(rig.isMoving)

        for _ in 0..<30 {
            rig.step(dt: 1.0 / 60.0)
        }

        XCTAssertEqual(simd_distance(rig.pose.target, initialTarget), 0, accuracy: 1e-3)
        XCTAssertEqual(rig.pose.distance, initialDistance, accuracy: 1e-3)
        XCTAssertGreaterThan(rig.pose.yaw, initialYaw)
        XCTAssertGreaterThan(rig.pose.position.z, initialZ)

        // Release cap and verify smooth C² coasting back to rest (0 % CPU at rest)
        view.resetSpaceMouseInput()
        for _ in 0..<240 {
            rig.step(dt: 1.0 / 60.0)
        }
        XCTAssertFalse(rig.isMoving)
        XCTAssertEqual(simd_distance(rig.pose.target, initialTarget), 0, accuracy: 1e-3)
    }

    func testSpaceMouseOrbitForwardPushAndWheelTwistBothZoomRadially() {
        // 1. Forward push (axes.forward > 0) zooms in radially
        let viewPush = makeCubeViewport()
        viewPush.rig.spaceMouseMode = .orbit
        let startDistance = viewPush.rig.pose.distance
        let startTarget = viewPush.rig.pose.target
        viewPush.applySpaceMouseInput(
            axes: SpaceMouseAxes(right: 0, forward: 0.75, up: 0, pitch: 0, roll: 0, yaw: 0),
            shift: false,
            option: false
        )
        for _ in 0..<30 { viewPush.rig.step(dt: 1.0 / 60.0) }
        XCTAssertLessThan(viewPush.rig.pose.distance, startDistance)
        XCTAssertEqual(simd_distance(viewPush.rig.pose.target, startTarget), 0, accuracy: 1e-3)

        // 2. Clockwise wheel twist (rz > 0 -> axes.yaw < 0) produces identical zoom-in
        let viewTwist = makeCubeViewport()
        viewTwist.rig.spaceMouseMode = .orbit
        viewTwist.applySpaceMouseInput(
            axes: SpaceMouseAxes(right: 0, forward: 0, up: 0, pitch: 0, roll: 0, yaw: -0.75),
            shift: false,
            option: false
        )
        for _ in 0..<30 { viewTwist.rig.step(dt: 1.0 / 60.0) }
        XCTAssertEqual(viewTwist.rig.pose.distance, viewPush.rig.pose.distance, accuracy: 1e-4)
        XCTAssertEqual(simd_distance(viewTwist.rig.pose.target, startTarget), 0, accuracy: 1e-3)
    }

    func testSpaceMouseOrbitIgnoresPitchAndRollAxes() {
        let view = makeCubeViewport()
        view.rig.spaceMouseMode = .orbit
        let before = view.rig.pose
        view.applySpaceMouseInput(
            axes: SpaceMouseAxes(right: 0, forward: 0, up: 0, pitch: 0.9, roll: -0.9, yaw: 0),
            shift: false,
            option: false
        )
        XCTAssertFalse(view.rig.isMoving, "Parasitic cap tilt/roll must be ignored in ORB mode")
        view.rig.step(dt: 1.0 / 60.0)
        XCTAssertEqual(view.rig.pose, before)
    }

    func testSpaceMouseOrbitZoomsOrthographicScaleInParallelAnd2DCAD() {
        let view = makeCubeViewport()
        view.rig.spaceMouseMode = .orbit
        view.isPerspective = false
        let startOrtho = view.orthographicScale
        view.applySpaceMouseInput(
            axes: SpaceMouseAxes(right: 0, forward: 0.8, up: 0, pitch: 0, roll: 0, yaw: 0),
            shift: false,
            option: false
        )
        for _ in 0..<30 { view.rig.step(dt: 1.0 / 60.0) }
        XCTAssertLessThan(view.orthographicScale, startOrtho)

        // 2D CAD planar mode: right/up pan in XY while pitch stays locked to -π/2
        view.resetSpaceMouseInput()
        for _ in 0..<240 { view.rig.step(dt: 1.0 / 60.0) }
        view.look(.top, animated: false)
        view.rig.is2DMode = true
        let startPos = view.rig.pose.position
        view.applySpaceMouseInput(
            axes: SpaceMouseAxes(right: 0.7, forward: 0.5, up: 0.6, pitch: 0.8, roll: 0.8, yaw: 0),
            shift: false,
            option: false
        )
        for _ in 0..<30 { view.rig.step(dt: 1.0 / 60.0) }
        XCTAssertEqual(view.rig.pose.pitch, -.pi / 2, accuracy: 1e-5)
        XCTAssertNotEqual(view.rig.pose.position.x, startPos.x)
        XCTAssertNotEqual(view.rig.pose.position.y, startPos.y)
    }

    func testSpaceMouse6DFreeFlyTranslatesAndRotatesWithShiftBoost() {
        let viewNormal = makeCubeViewport()
        let viewFast = makeCubeViewport()
        let flyAxes = SpaceMouseAxes(right: 0.4, forward: 0.7, up: 0.5, pitch: 0.3, roll: 0.9, yaw: 0.4)

        // Momentary ⌥ override from .orbit -> 6D fly
        viewNormal.rig.spaceMouseMode = .orbit
        viewNormal.applySpaceMouseInput(axes: flyAxes, shift: false, option: true)

        // Permanent 6D mode with ⇧ Shift boost
        viewFast.rig.spaceMouseMode = .cameraFly
        viewFast.applySpaceMouseInput(axes: flyAxes, shift: true, option: false)

        let startNormal = viewNormal.rig.pose
        for _ in 0..<60 {
            viewNormal.rig.step(dt: 1.0 / 60.0)
            viewFast.rig.step(dt: 1.0 / 60.0)
        }

        let movedNormal = simd_distance(viewNormal.rig.pose.position, startNormal.position)
        let movedFast = simd_distance(viewFast.rig.pose.position, startNormal.position)
        XCTAssertGreaterThan(movedNormal, 0.02)
        XCTAssertGreaterThan(movedFast, movedNormal * 2.5, "⇧ Shift must boost 6D translation speed")
        XCTAssertGreaterThan(viewNormal.rig.pose.yaw, startNormal.yaw)
        XCTAssertGreaterThan(viewNormal.rig.pose.pitch, startNormal.pitch)
    }

    func testViewportSpaceMouseButtonsAndInputRelease() {
        let view = makeCubeViewport()

        var leftCount = 0
        var rightCount = 0
        view.onSpaceMouseLeftButton = { leftCount += 1 }
        view.onSpaceMouseRightButton = { rightCount += 1 }

        view.handleSpaceMouseLeftButton()
        view.handleSpaceMouseRightButton()
        XCTAssertEqual(leftCount, 1)
        XCTAssertEqual(rightCount, 1)

        view.applySpaceMouseInput(
            axes: SpaceMouseAxes(right: 0.6, forward: 0, up: 0, pitch: 0, roll: 0, yaw: 0),
            shift: false,
            option: false
        )
        XCTAssertTrue(view.rig.isMoving)
        view.releaseInput()
        for _ in 0..<240 { view.rig.step(dt: 1.0 / 60.0) }
        XCTAssertFalse(view.rig.isMoving)
    }

    func testStopGlideAndPointerCoastPreservesKeyboardMotion() {
        let view = makeCubeViewport()
        let rig = view.rig
        // Start a glide and a keyboard movement simultaneously
        rig.glide(to: CameraRig.Pose(position: SIMD3(10, -10, 10), yaw: 0.5, pitch: -0.3, distance: 15), duration: 1.0)
        rig.keys.insert(13) // W / Z forward
        rig.step(dt: 1.0 / 60.0)
        let posBefore = rig.pose.position
        rig.stopGlideAndPointerCoast()
        XCTAssertTrue(rig.isMoving, "Stopping glide/pointer coast must preserve active keyboard travel")
        for _ in 0..<15 { rig.step(dt: 1.0 / 60.0) }
        XCTAssertGreaterThan(simd_distance(rig.pose.position, posBefore), 0.01)
        rig.keys.removeAll()
    }
}
