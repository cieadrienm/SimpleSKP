import AppKit
import simd
import XCTest
@testable import SimpleSKP
@testable import SimpleSKPCore
@testable import SimpleSKPViewport

@MainActor
final class DualShockDocumentTests: XCTestCase {

    func testMainMenuContainsPS4ControllerSubmenu() {
        let menu = MainMenu.build(delegate: AppDelegate())
        let viewMenu = try! XCTUnwrap(menu.items.first { $0.title == L("Présentation", "View") }?.submenu)
        let ps4Item = viewMenu.items.first { $0.title == L("Manette PS4", "PS4 Controller") }
        XCTAssertNotNil(ps4Item?.submenu)
        XCTAssertGreaterThanOrEqual(ps4Item?.submenu?.items.count ?? 0, 10)
    }

    func testScenicSculptProjectorAndStageLightControls() {
        let model = DocumentModel()
        model.setModel(SyntheticModel.cube())

        let vp = VideoProjector(
            name: "VP Face",
            specID: ProjectorSpec.panasonicPTRQ32K_ETD75LE30.id,
            position: SIMD3<Float>(0, -8, 4),
            target: SIMD3<Float>(0, 0, 1.5),
            intensity: 1.0
        )
        let spot = VideoProjector(
            name: "Découpe 1",
            specID: ProjectorSpec.showtecPerformerProfileMini.id,
            position: SIMD3<Float>(-2, -4, 5),
            target: SIMD3<Float>(-2, 0, 0),
            intensity: 0.8
        )
        model.videoProjectors = [vp, spot]
        model.selectVideoProjector(0)

        // 1. PS4·SCÈNE: Left stick (X, Y), R2 (+Z), and Right stick (Lens Shift H/V on VP)
        let pos0 = model.videoProjectors[0].position
        let tgt0 = model.videoProjectors[0].target
        model.handleDualShockSculptInput(
            analog: DualShockAnalogState(
                leftStick: SIMD2<Float>(0.6, 0.5),
                rightStick: SIMD2<Float>(0.5, -0.4),
                rightTrigger: 0.8
            ),
            layer: .scenicSculpt,
            speedGear: .normal
        )
        XCTAssertTrue(model.hasActiveDualShockSculpt)
        for _ in 0..<25 { model.stepDualShockSculpt(dt: 1.0 / 60.0) }

        let movedVP = model.videoProjectors[0]
        XCTAssertGreaterThan(movedVP.position.x, pos0.x)
        XCTAssertGreaterThan(movedVP.position.y, pos0.y)
        XCTAssertGreaterThan(movedVP.position.z, pos0.z)
        // Group translation keeps position->target vector identical when only lensShift changed
        let deltaPos = movedVP.position - pos0
        let deltaTgt = movedVP.target - tgt0
        XCTAssertEqual(simd_distance(deltaPos, deltaTgt), 0, accuracy: 1e-4)
        XCTAssertGreaterThan(movedVP.lensShiftH, 0.01)
        XCTAssertLessThan(movedVP.lensShiftV, -0.01)

        // Stop sculpt input -> converges to 0 % CPU idle
        model.handleDualShockSculptInput(analog: .zero, layer: .scenicSculpt, speedGear: .normal)
        for _ in 0..<240 { model.stepDualShockSculpt(dt: 1.0 / 60.0) }
        XCTAssertFalse(model.hasActiveDualShockSculpt)

        // 2. D-Pad Right selects stage light (#1), where Right Stick sculpts Pan/Tilt instead of Lens Shift
        model.handleDualShockAction(.dpadRightTap, layer: .scenicSculpt)
        XCTAssertEqual(model.selectedVideoProjectorIndex, 1)
        let pan0 = model.videoProjectors[1].panDegrees
        let tilt0 = model.videoProjectors[1].tiltDegrees
        model.handleDualShockSculptInput(
            analog: DualShockAnalogState(rightStick: SIMD2<Float>(0.7, 0.5)),
            layer: .scenicSculpt,
            speedGear: .normal
        )
        for _ in 0..<20 { model.stepDualShockSculpt(dt: 1.0 / 60.0) }
        XCTAssertGreaterThan(model.videoProjectors[1].panDegrees, pan0 + 1.0)
        XCTAssertGreaterThan(model.videoProjectors[1].tiltDegrees, tilt0 + 1.0)
        model.stopDualShockSculpting()

        // 3. Touchpad 1-finger fine Pan/Tilt, 2-finger Master intensity, and touchpad click mute/restore
        let panBeforeTouch = model.videoProjectors[1].panDegrees
        model.handleDualShockTouchpadOneFinger(delta: SIMD2<Float>(0.10, 0.05), layer: .cameraOrbit, speedGear: .normal)
        for _ in 0..<40 { model.stepDualShockSculpt(dt: 1.0 / 60.0) }
        XCTAssertGreaterThan(model.videoProjectors[1].panDegrees, panBeforeTouch + 1.0)

        let intBefore = model.videoProjectors[1].intensity
        model.handleDualShockTouchpadTwoFingerY(deltaY: 0.25, layer: .cameraOrbit, speedGear: .normal)
        XCTAssertGreaterThan(model.videoProjectors[1].intensity, intBefore + 0.2)

        // Mute only active projectors via touchpad click, then restore exact active set
        model.videoProjectors[0].isEnabled = true
        model.videoProjectors[1].isEnabled = false
        model.handleDualShockAction(.touchpadClick, layer: .cameraOrbit)
        XCTAssertFalse(model.videoProjectors[0].isEnabled)
        XCTAssertFalse(model.videoProjectors[1].isEnabled)
        model.handleDualShockAction(.touchpadClick, layer: .cameraOrbit)
        XCTAssertTrue(model.videoProjectors[0].isEnabled)
        XCTAssertFalse(model.videoProjectors[1].isEnabled)

        // 4. Scenic Sculpt face buttons: ✕ (90° douche), △ (Mirror X=0), □ (On/Off), ○ (Look Through VP)
        model.selectVideoProjector(0)
        model.videoProjectors[0].position = SIMD3<Float>(-3.5, -2.0, 6.0)
        model.handleDualShockAction(.buttonSouthCross, layer: .scenicSculpt)
        XCTAssertEqual(model.videoProjectors[0].target.x, -3.5, accuracy: 1e-4)
        XCTAssertEqual(model.videoProjectors[0].target.y, -2.0, accuracy: 1e-4)

        model.handleDualShockAction(.buttonNorthTriangle, layer: .scenicSculpt)
        XCTAssertEqual(model.videoProjectors[0].position.x, 3.5, accuracy: 1e-4)

        model.handleDualShockAction(.buttonWestSquare, layer: .scenicSculpt)
        XCTAssertFalse(model.videoProjectors[0].isEnabled)
        model.handleDualShockAction(.buttonWestSquare, layer: .scenicSculpt)
        XCTAssertTrue(model.videoProjectors[0].isEnabled)
    }
}
