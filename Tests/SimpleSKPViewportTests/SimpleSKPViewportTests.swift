import XCTest
import SceneKit
@testable import SimpleSKPViewport
import SimpleSKPCore
import SimpleSKPVideoBridge

/// Hand-built models: the Core reader is not needed to test the scene.
enum SyntheticModel {
    /// Unit cube (0…1 m) as 12 triangles with flat normals, plus its 12 edges as point pairs.
    static func cubeMesh(material: Int?, layer: Int) -> (SKPModel.Mesh, SKPModel.EdgeSet) {
        let c = (0..<8).map { SIMD3<Float>(Float($0 & 1), Float($0 >> 1 & 1), Float($0 >> 2 & 1)) }
        // Each face: 4 corners, counter-clockwise from outside, and its normal.
        let faces: [([Int], SIMD3<Float>)] = [
            ([0, 2, 3, 1], SIMD3(0, 0, -1)), ([4, 5, 7, 6], SIMD3(0, 0, 1)),
            ([0, 1, 5, 4], SIMD3(0, -1, 0)), ([2, 6, 7, 3], SIMD3(0, 1, 0)),
            ([0, 4, 6, 2], SIMD3(-1, 0, 0)), ([1, 3, 7, 5], SIMD3(1, 0, 0)),
        ]
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], indices: [UInt32] = []
        for (corners, normal) in faces {
            let base = UInt32(positions.count)
            positions += corners.map { c[$0] }
            normals += Array(repeating: normal, count: 4)
            indices += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
        let edgePairs = [(0, 1), (2, 3), (4, 5), (6, 7), (0, 2), (1, 3), (4, 6), (5, 7), (0, 4), (1, 5), (2, 6), (3, 7)]
        let mesh = SKPModel.Mesh(material: material, layer: layer, positions: positions, normals: normals, indices: indices)
        return (mesh, SKPModel.EdgeSet(layer: layer, positions: edgePairs.flatMap { [c[$0.0], c[$0.1]] }))
    }

    /// Root: the unit cube on Layer0 (material 0). Definition 0: an unpainted cube, instanced twice:
    /// at (2, 0, 0) on Layer0 painted with material 0, at (0, 2, 0) on the hidden "Cotes" layer.
    static func cube() -> SKPModel {
        let (mesh, edges) = cubeMesh(material: 0, layer: 0)
        let (defMesh, defEdges) = cubeMesh(material: nil, layer: 0)
        func translation(_ x: Float, _ y: Float) -> simd_float4x4 {
            var m = matrix_identity_float4x4
            m.columns.3 = SIMD4(x, y, 0, 1)
            return m
        }
        // Hostile root name: must not join the layer index.
        let root = SKPModel.Definition(name: "L1", meshes: [mesh], edges: [edges], children: [
            SKPModel.Instance(definition: 0, transform: translation(2, 0), layer: 0, isGroup: false, material: 0, name: "A"),
            SKPModel.Instance(definition: 0, transform: translation(0, 2), layer: 1, isGroup: false, name: "B"),
        ])
        let camera = SKPModel.Camera(position: SIMD3(5, -6, 4), target: SIMD3(0.5, 0.5, 0.5))
        return SKPModel(root: root, definitions: [SKPModel.Definition(name: "Box", meshes: [defMesh], edges: [defEdges])],
                        materials: [SKPModel.Material(name: "Red", color: SIMD4(0.8, 0.2, 0.2, 1))],
                        layers: [SKPModel.Layer(name: "Layer0", isVisible: true), SKPModel.Layer(name: "Cotes", isVisible: false)],
                        scenes: [SKPModel.Scene(name: "Scène 1", camera: camera)],
                        camera: nil, boundsMin: SIMD3(0, 0, 0), boundsMax: SIMD3(3, 3, 1),
                        fileInfo: SKPFileInfo(url: URL(fileURLWithPath: "/tmp/cube.skp"), fileSize: 0, version: nil, versionLabel: nil, thumbnailPNG: nil))
    }
}

@MainActor
final class SimpleSKPViewportTests: XCTestCase {
    func testStandardViews() {
        XCTAssertEqual(StandardView.allCases.count, 7)
    }

    // MARK: Scene

    func testZUpBecomesYUp() {
        let scene = ViewportScene(model: SyntheticModel.cube())
        XCTAssertEqual(scene.modelRoot.parent, scene.scene.rootNode)
        XCTAssertEqual(scene.modelRoot.simdEulerAngles.x, -.pi / 2, accuracy: 1e-5)
        let world = scene.modelRoot.simdConvertPosition(SIMD3(0, 0, 1), to: nil)
        XCTAssertEqual(simd_distance(world, SIMD3(0, 1, 0)), 0, accuracy: 1e-5)
    }

    // Merged structure: one node per layer set under modelRoot, holding one face geometry per material and the edges.
    private func faces(_ scene: ViewportScene, _ layers: [Int]) -> [SCNNode] {
        scene.layerSets[layers]?.node?.childNodes.filter { $0.geometry?.elements.first?.primitiveType == .triangles } ?? []
    }

    private func edges(_ scene: ViewportScene, _ layers: [Int]) -> [SCNNode] {
        scene.layerSets[layers]?.node?.childNodes.filter { $0.geometry?.elements.first?.primitiveType == .line } ?? []
    }

    private func triangles(_ nodes: [SCNNode]) -> Int { nodes.reduce(0) { $0 + $1.geometry!.elements[0].primitiveCount } }

    /// Brief (a): the root cube and A (Layer0) merge into the {0} set, B (Cotes) into {0, 1}; no triangle lost or doubled.
    func testMergedTriangleCountsPerLayerSet() {
        let scene = ViewportScene(model: SyntheticModel.cube())
        XCTAssertEqual(Set(scene.layerSets.keys), [[0], [0, 1]])
        XCTAssertNil(scene.layerSets[[0, 1]]!.node, "Cotes is hidden: B's set is not built yet")
        scene.setLayer(1, visible: true)
        XCTAssertEqual(faces(scene, [0]).count, 1, "root cube and A share the red material: one geometry")
        XCTAssertEqual(triangles(faces(scene, [0])), 24)
        XCTAssertEqual(triangles(faces(scene, [0, 1])), 12)
        XCTAssertEqual(triangles(edges(scene, [0])), 24) // segments
        XCTAssertEqual(triangles(edges(scene, [0, 1])), 12)
        let red = faces(scene, [0])[0].geometry!.firstMaterial!
        XCTAssertEqual(red.lightingModel, .physicallyBased)
        XCTAssertEqual(red.isDoubleSided, true)
        XCTAssertTrue(faces(scene, [0, 1])[0].geometry!.firstMaterial !== red, "unpainted B: the default material")
        // Positions are in model space: A's cube sits at x 2…3.
        let (lo, hi) = faces(scene, [0])[0].geometry!.boundingBox
        XCTAssertEqual(SIMD3<Float>(lo), SIMD3(0, 0, 0))
        XCTAssertEqual(SIMD3<Float>(hi), SIMD3(3, 1, 1))
        scene.setLayer(1, visible: false)
        scene.setLayer(1, visible: true)
        XCTAssertEqual(scene.layerSets[[0, 1]]!.node!.childNodes.count, 2, "built once")
    }

    /// A scene change applies its layers at once: B's set, shown only midway of a layer-by-layer change, is not built.
    func testSetLayersBuildsOnlyTheFinalState() {
        let scene = ViewportScene(model: SyntheticModel.cube())
        scene.setLayers([false, true])
        XCTAssertNil(scene.layerSets[[0, 1]]!.node, "Layer0 hidden: B's set stays unbuilt")
        XCTAssertTrue(scene.layerSets[[0]]!.node!.isHidden)
        scene.setLayers([true, true])
        XCTAssertFalse(scene.layerSets[[0]]!.node!.isHidden)
        XCTAssertFalse(scene.layerSets[[0, 1]]!.node!.isHidden)
    }

    /// Brief (b): hiding Cotes hides B's set only; hiding Layer0 hides everything (every path holds it).
    func testLayers() {
        let scene = ViewportScene(model: SyntheticModel.cube())
        scene.setLayer(1, visible: true)
        let (a, b) = (scene.layerSets[[0]]!.node!, scene.layerSets[[0, 1]]!.node!)
        XCTAssertFalse(a.isHidden || b.isHidden)
        scene.setLayer(1, visible: false)
        XCTAssertTrue(b.isHidden)
        XCTAssertFalse(a.isHidden)
        scene.setLayer(0, visible: false)
        XCTAssertTrue(a.isHidden && b.isHidden)
        scene.setLayer(1, visible: true)
        XCTAssertTrue(b.isHidden, "Layer0 still hidden")
        scene.setLayer(0, visible: true)
        XCTAssertFalse(a.isHidden || b.isHidden)
    }

    /// Brief (c): an instance on B nested in a group on A is hidden when either A or B is hidden.
    func testNestedLayersHideWhenEitherIsHidden() {
        var model = SyntheticModel.cube()
        model.layers = [SKPModel.Layer(name: "Layer0", isVisible: true), SKPModel.Layer(name: "A", isVisible: true),
                        SKPModel.Layer(name: "B", isVisible: true)]
        model.definitions.append(SKPModel.Definition(name: "G", children: [
            SKPModel.Instance(definition: 0, transform: matrix_identity_float4x4, layer: 2, isGroup: false),
        ]))
        model.root.children = [SKPModel.Instance(definition: 1, transform: matrix_identity_float4x4, layer: 1, isGroup: true)]
        let scene = ViewportScene(model: model)
        XCTAssertEqual(Set(scene.layerSets.keys), [[0], [0, 1, 2]])
        let nested = scene.layerSets[[0, 1, 2]]!.node!
        for hidden in [1, 2] {
            scene.setLayer(hidden, visible: false)
            XCTAssertTrue(nested.isHidden, "layer \(hidden) hidden")
            XCTAssertFalse(scene.layerSets[[0]]!.node!.isHidden)
            scene.setLayer(hidden, visible: true)
            XCTAssertFalse(nested.isHidden)
        }
    }

    func testEdgesToggleAndLayerDoNotFight() {
        let scene = ViewportScene(model: SyntheticModel.cube())
        scene.showsEdges = false
        XCTAssertTrue(edges(scene, [0])[0].isHidden)
        XCTAssertFalse(faces(scene, [0])[0].isHidden)
        scene.setLayer(1, visible: true)
        XCTAssertTrue(edges(scene, [0, 1])[0].isHidden, "a set built while edges are off joins the toggle")
        scene.setLayer(0, visible: false)
        scene.setLayer(0, visible: true)
        XCTAssertTrue(edges(scene, [0])[0].isHidden, "showing the layer must not bring the edges back")
        scene.showsEdges = true
        XCTAssertFalse(edges(scene, [0])[0].isHidden || edges(scene, [0, 1])[0].isHidden)
    }

    func testTransparency() {
        var model = SyntheticModel.cube()
        model.materials.append(SKPModel.Material(name: "Verre", color: SIMD4(0.6, 0.8, 1, 0.5), opacity: 0.5))
        model.root.meshes[0].material = 1
        let glass = faces(ViewportScene(model: model), [0]).map { $0.geometry!.firstMaterial! }.first { $0.transparency < 1 }!
        XCTAssertEqual(glass.transparency, 0.5, accuracy: 1e-6)
        XCTAssertEqual(glass.transparencyMode, .dualLayer)
        XCTAssertFalse(glass.writesToDepthBuffer, "edges behind glass stay visible")
    }

    func testPaintedHiddenInstanceIsPaintedWhenShown() {
        var model = SyntheticModel.cube()
        // Root → group C on Layer0, painted with material 0 → unpainted instance of the box on hidden Cotes.
        model.definitions.append(SKPModel.Definition(name: "C", children: [
            SKPModel.Instance(definition: 0, transform: matrix_identity_float4x4, layer: 1, isGroup: false),
        ]))
        model.root.children.append(SKPModel.Instance(definition: 1, transform: matrix_identity_float4x4, layer: 0, isGroup: true, material: 0))
        let scene = ViewportScene(model: model)
        scene.setLayer(1, visible: true)
        let materials = faces(scene, [0, 1]).map { $0.geometry!.firstMaterial! }
        XCTAssertEqual(materials.count, 2, "B unpainted, the box in C inherits C's material")
        XCTAssertTrue(materials.contains { $0 === faces(scene, [0])[0].geometry!.firstMaterial })
    }

    func testMaterialCache() throws {
        var model = SyntheticModel.cube()
        model.root.meshes[0].uvs = model.root.meshes[0].positions.map { SIMD2($0.x, $0.y) } // untextured material with UVs
        let scene = ViewportScene(model: model)
        XCTAssertEqual(faces(scene, [0]).count, 1, "an untextured material is one SCNMaterial whatever the UVs")
        XCTAssertEqual(faces(scene, [0])[0].geometry!.sources(for: .texcoord).count, 0, "untextured: no UVs kept")
    }

    /// A mirrored instance keeps outward normals and a winding that agrees with them (double-sided lighting relies on it).
    func testMirroredInstanceNormalsAndWinding() throws {
        var model = SyntheticModel.cube()
        model.root.meshes = []
        model.root.children[0].transform.columns.0 = SIMD4(-1, 0, 0, 0) // A mirrored in x: spans 1…2
        let geometry = faces(ViewportScene(model: model), [0])[0].geometry!
        func vectors(_ semantic: SCNGeometrySource.Semantic) -> [SIMD3<Float>] { // packed Float × 3
            let f = geometry.sources(for: semantic)[0].data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            return stride(from: 0, to: f.count, by: 3).map { SIMD3(f[$0], f[$0 + 1], f[$0 + 2]) }
        }
        let (positions, normals) = (vectors(.vertex), vectors(.normal))
        let indices = geometry.elements[0].data.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
        XCTAssertEqual(indices.count, 36)
        for t in stride(from: 0, to: indices.count, by: 3) {
            let (a, b, c) = (positions[Int(indices[t])], positions[Int(indices[t + 1])], positions[Int(indices[t + 2])])
            let n = normals[Int(indices[t])]
            XCTAssertGreaterThan(simd_dot(simd_cross(b - a, c - a), n), 0, "winding agrees with the normal")
            XCTAssertGreaterThan(simd_dot((a + b + c) / 3 - SIMD3(1.5, 0.5, 0.5), n), 0, "normal points outwards")
        }
    }

    /// Big groups are split into chunks under `chunkLimit` triangles, in spatial order.
    func testChunks() {
        var model = SyntheticModel.cube()
        model.root.children = (0..<6).map { i in
            var m = matrix_identity_float4x4
            m.columns.3 = SIMD4(Float(i % 2) * 10, Float(i / 2) * 10, 0, 1)
            return SKPModel.Instance(definition: 0, transform: m, layer: 0, isGroup: false, material: 0)
        }
        let limit = ViewportScene.chunkLimit
        ViewportScene.chunkLimit = 24
        defer { ViewportScene.chunkLimit = limit }
        let chunks = faces(ViewportScene(model: model), [0])
        XCTAssertEqual(chunks.count, 4, "7 cubes of 12 triangles, 2 per chunk")
        XCTAssertEqual(triangles(chunks), 84)
    }

    /// Brief (d): visible bounds leave out what is on a hidden layer, and take it in once the layer is shown.
    func testVisibleBoundsFollowLayers() {
        var model = SyntheticModel.cube()
        model.root.children[1].transform.columns.3 = SIMD4(0, 20, 0, 1) // B, on hidden Cotes, 20 m away
        let scene = ViewportScene(model: model)
        var bounds = scene.visibleBounds
        XCTAssertEqual(simd_distance(bounds.min, SIMD3(0, 0, 0)), 0, accuracy: 1e-5)
        XCTAssertEqual(simd_distance(bounds.max, SIMD3(3, 1, 1)), 0, accuracy: 1e-5, "root cube and A only")
        scene.setLayer(1, visible: true)
        bounds = scene.visibleBounds
        XCTAssertEqual(simd_distance(bounds.max, SIMD3(3, 21, 1)), 0, accuracy: 1e-5, "B joined")
        scene.setLayer(1, visible: false)
        XCTAssertEqual(simd_distance(scene.visibleBounds.max, SIMD3(3, 1, 1)), 0, accuracy: 1e-5, "B left again")
        scene.setLayer(0, visible: false)
        bounds = scene.visibleBounds
        XCTAssertEqual(bounds.max, model.boundsMax, "nothing shown: the model's bounds")
    }

    /// Edges alone on a layer set count in the bounds only while edges are shown.
    func testVisibleBoundsFollowEdges() {
        var model = SyntheticModel.cube()
        model.root.edges.append(SKPModel.EdgeSet(layer: 0, positions: [SIMD3(0, 0, 0), SIMD3(0, 0, 9)]))
        model.root.children[0].layer = 1 // only the root cube and its edges on Layer0
        model.layers[1].isVisible = false
        let scene = ViewportScene(model: model)
        XCTAssertEqual(scene.visibleBounds.max.z, 9, accuracy: 1e-5)
        scene.showsEdges = false
        XCTAssertEqual(scene.visibleBounds.max.z, 1, accuracy: 1e-5, "the edge-only height left with the edges")
        scene.showsEdges = true
        XCTAssertEqual(scene.visibleBounds.max.z, 9, accuracy: 1e-5)
    }

    func testBuildsOffMainThread() async {
        let model = SyntheticModel.cube()
        let count = await Task.detached { ViewportScene(model: model).layerSets[[0]]?.node?.childNodes.count }.value
        XCTAssertEqual(count, 2)
    }

    // MARK: View

    private func presentedView() -> (ViewportView, ViewportScene) {
        let view = ViewportView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let scene = ViewportScene(model: SyntheticModel.cube())
        view.present(scene)
        return (view, scene)
    }

    func testPresentFramesModel() {
        let (view, scene) = presentedView()
        XCTAssertTrue(view.pointOfView === view.cameraNode)
        XCTAssertTrue(view.cameraNode.parent === scene.modelRoot)
        XCTAssertFalse(view.rendersContinuously)
        XCTAssertTrue(view.isNode(scene.modelRoot.childNodes[0], insideFrustumOf: view.cameraNode))
        // Iso: camera above and in front-right of the centre, in model space.
        let p = view.cameraNode.simdPosition
        XCTAssertTrue(p.x > 1.5 && p.y < 1.5 && p.z > 0.5, "\(p)")
    }

    func testApplyCamera() {
        let (view, scene) = presentedView()
        let camera = scene.model.scenes[0].camera!
        view.apply(camera: camera, animated: false)
        XCTAssertEqual(simd_distance(view.cameraNode.simdPosition, camera.position), 0, accuracy: 1e-4)
        // Looks at the target: the target is straight ahead.
        let target = scene.modelRoot.simdConvertPosition(camera.target, to: nil)
        let ahead = simd_normalize(target - view.cameraNode.simdWorldPosition)
        XCTAssertEqual(simd_dot(ahead, view.cameraNode.simdWorldFront), 1, accuracy: 1e-4)
        // Model up (Z) stays up on screen: the camera's up has a positive world Y.
        XCTAssertGreaterThan(view.cameraNode.simdWorldUp.y, 0.5)

        view.apply(camera: SKPModel.Camera(position: camera.position, target: camera.target, isPerspective: false, orthoHeight: 8), animated: false)
        XCTAssertTrue(view.cameraNode.camera!.usesOrthographicProjection)
        XCTAssertEqual(view.cameraNode.camera!.orthographicScale, 4, accuracy: 1e-6)
        XCTAssertFalse(view.isPerspective)
    }

    func testZoomExtentsAndStandardViews() {
        let (view, scene) = presentedView()
        let centre = scene.model.center
        view.apply(camera: SKPModel.Camera(position: SIMD3(40, -1, 3), target: centre), animated: false)
        view.zoomExtents(animated: false)
        XCTAssertTrue(view.isNode(scene.modelRoot, insideFrustumOf: view.cameraNode))
        XCTAssertLessThan(simd_distance(view.cameraNode.simdPosition, centre), 20, "zoomed in from 40 m")

        view.look(.top, animated: false)
        let world = view.cameraNode.simdWorldPosition, worldCentre = scene.modelRoot.simdConvertPosition(centre, to: nil)
        XCTAssertGreaterThan(world.y, worldCentre.y + 1)
        XCTAssertEqual(world.x, worldCentre.x, accuracy: 1e-4)
        XCTAssertTrue(view.isNode(scene.modelRoot.childNodes[0], insideFrustumOf: view.cameraNode))

        view.look(.front, animated: false)
        let p = view.cameraNode.simdPosition
        XCTAssertLessThan(p.y, centre.y - 1)
        XCTAssertEqual(p.x, centre.x, accuracy: 1e-4)
        XCTAssertEqual(p.z, centre.z, accuracy: 1e-4)
    }

    func testPerspectiveToggleKeepsFraming() {
        let (view, _) = presentedView()
        let camera = view.cameraNode.camera!
        XCTAssertEqual(camera.fieldOfView, 35, "SketchUp's default FOV without a file camera")
        let eye = view.cameraNode.simdWorldPosition
        let depth = Double(simd_dot(view.target - eye, view.cameraNode.simdWorldFront))
        view.isPerspective = false
        XCTAssertTrue(camera.usesOrthographicProjection)
        XCTAssertEqual(camera.orthographicScale, depth * tan(35 * .pi / 360), accuracy: 1e-4)
        camera.orthographicScale /= 2 // zoomed in while parallel
        view.isPerspective = true
        XCTAssertFalse(camera.usesOrthographicProjection)
        let newDepth = Double(simd_dot(view.target - view.cameraNode.simdWorldPosition, view.cameraNode.simdWorldFront))
        XCTAssertEqual(newDepth, depth / 2, accuracy: 1e-3, "the camera moved in to keep the parallel framing")
        // Zoomed past the target: the parallel scale must stay positive.
        view.cameraNode.simdWorldPosition = view.target + view.cameraNode.simdWorldFront * 3
        view.isPerspective = false
        XCTAssertGreaterThan(camera.orthographicScale, 0)
    }

    func testOrbitTurnsAroundWorldUpTowardsTheRight() {
        let (view, _) = presentedView()
        let centre = view.target // framed on the visible bounds (hidden B left out)
        let before = view.cameraNode.simdWorldPosition, right = view.cameraNode.simdWorldRight
        view.orbit(dx: 50, dy: 0)
        let after = view.cameraNode.simdWorldPosition
        XCTAssertEqual(after.y, before.y, accuracy: 1e-3, "turntable keeps the height")
        XCTAssertEqual(simd_distance(after, centre), simd_distance(before, centre), accuracy: 1e-3)
        XCTAssertLessThan(simd_dot(after - before, right), -0.1, "model turns right = eye moves to its left")
        let ahead = simd_normalize(centre - after)
        XCTAssertEqual(simd_dot(ahead, view.cameraNode.simdWorldFront), 1, accuracy: 1e-3, "still looks at the target")
        // Dragging up shows the model from above: the eye goes down.
        view.orbit(dx: 0, dy: 30)
        XCTAssertLessThan(view.cameraNode.simdWorldPosition.y, after.y)
    }

    func testPanFollowsCursor() {
        let (view, _) = presentedView()
        let centre = view.target // framed on the visible bounds (hidden B left out)
        let before = view.cameraNode.simdWorldPosition, right = view.cameraNode.simdWorldRight
        // Perspective projection by hand (projectPoint needs a rendered frame).
        func screenX(_ p: SIMD3<Float>) -> Float {
            let local = view.cameraNode.simdConvertPosition(p, from: nil)
            return 400 + local.x / -local.z / Float(tan(view.cameraNode.camera!.fieldOfView * .pi / 360)) * 300
        }
        let projected = screenX(centre)
        view.pan(dx: 100, dy: 0)
        XCTAssertLessThan(simd_dot(view.cameraNode.simdWorldPosition - before, right), 0)
        XCTAssertEqual(screenX(centre) - projected, 100, accuracy: 15, "the centre follows the cursor ~1:1")
        // The orbit centre moved with the camera: orbiting now keeps the new distance to the target.
        let newTarget = centre + (view.cameraNode.simdWorldPosition - before)
        let d = simd_distance(view.cameraNode.simdWorldPosition, newTarget)
        view.orbit(dx: 40, dy: 0)
        XCTAssertEqual(simd_distance(view.cameraNode.simdWorldPosition, newTarget), d, accuracy: 1e-3)
    }

    func testZoomTowardsCursor() {
        let (view, scene) = presentedView()
        view.apply(camera: scene.model.scenes[0].camera!, animated: false) // the root cube is under the view centre
        // The step is 10 % of the depth under the cursor, so notches converge on the face and never cross it.
        for _ in 0..<60 { view.zoom(ratio: 0.9, at: CGPoint(x: 400, y: 300)) }
        let eye = scene.modelRoot.simdConvertPosition(view.cameraNode.simdWorldPosition, from: nil)
        XCTAssertFalse(simd_reduce_min(eye) > 0 && simd_reduce_max(eye) < 1, "eye entered the cube: \(eye)")
        XCTAssertLessThan(simd_distance(eye, SIMD3(0.5, 0.5, 0.5)), 1, "and still came close")
        // Towards the cursor: right of centre moves the eye right, above centre (AppKit y up) moves it up.
        view.apply(camera: scene.model.scenes[0].camera!, animated: false)
        var before = view.cameraNode.simdWorldPosition
        let right = view.cameraNode.simdWorldRight, up = view.cameraNode.simdWorldUp
        view.zoom(ratio: 0.9, at: CGPoint(x: 700, y: 300))
        XCTAssertGreaterThan(simd_dot(view.cameraNode.simdWorldPosition - before, right), 0)
        before = view.cameraNode.simdWorldPosition
        view.zoom(ratio: 0.9, at: CGPoint(x: 400, y: 550))
        XCTAssertGreaterThan(simd_dot(view.cameraNode.simdWorldPosition - before, up), 0)
        view.isPerspective = false
        let scale = view.cameraNode.camera!.orthographicScale
        view.zoom(ratio: 0.5, at: CGPoint(x: 400, y: 300))
        XCTAssertEqual(view.cameraNode.camera!.orthographicScale, scale * 0.5, accuracy: 1e-6)
    }

    func testParallelZoomKeepsThePointUnderTheCursor() {
        let (view, scene) = presentedView()
        view.isPerspective = false
        let camera = view.cameraNode.camera!
        // Orthographic projection by hand (projectPoint needs a rendered frame); AppKit y up.
        func screen(_ p: SIMD3<Float>) -> SIMD2<Float> {
            let local = view.cameraNode.simdConvertPosition(p, from: nil)
            return SIMD2(400, 300) + SIMD2(local.x, local.y) / Float(camera.orthographicScale) * 300
        }
        let corner = scene.modelRoot.simdConvertPosition(SIMD3(1, 0, 1), to: nil)
        let before = screen(corner)
        XCTAssertGreaterThan(simd_distance(before, SIMD2(400, 300)), 20, "off the view centre")
        let target = view.target
        view.zoom(ratio: 0.8, at: CGPoint(x: CGFloat(before.x), y: CGFloat(before.y)))
        XCTAssertEqual(simd_distance(screen(corner), before), 0, accuracy: 0.05, "stays under the cursor")
        XCTAssertGreaterThan(simd_distance(view.target, target), 1e-3, "the target moved with the camera")
    }

    func testEdgesDrawnAfterFacesWithDepthBias() {
        let scene = ViewportScene(model: SyntheticModel.cube())
        scene.setLayer(1, visible: true)
        let (edges, otherEdges) = (edges(scene, [0])[0], edges(scene, [0, 1])[0])
        XCTAssertEqual(edges.renderingOrder, 1)
        XCTAssertEqual(otherEdges.renderingOrder, 1)
        XCTAssertEqual(faces(scene, [0])[0].renderingOrder, 0)
        let material = edges.geometry!.firstMaterial!
        XCTAssertTrue(material === otherEdges.geometry!.firstMaterial, "one shared edge material")
        XCTAssertNotNil(material.shaderModifiers?[.geometry])
    }

    func testTextures() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("simpleskp-test-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let image = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in NSColor.orange.setFill(); rect.fill(); return true }
        try NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: url)

        var model = SyntheticModel.cube()
        model.materials.append(SKPModel.Material(name: "Bois", color: SIMD4(0.5, 0.4, 0.3, 1), textureURL: url, textureScale: SIMD2(2, 0.5)))
        let uvs = model.root.meshes[0].positions.map { SIMD2($0.x, $0.y) }
        model.root.meshes[0].material = 1
        model.root.meshes[0].uvs = uvs                // own textured material: UVs in repeats
        model.definitions[0].meshes[0].uvs = uvs      // nil material: UVs in metres, inherited by instance A
        model.root.children[0].material = 1
        let scene = ViewportScene(model: model)
        scene.setLayer(1, visible: true)
        let set0 = faces(scene, [0]).sorted { $0.geometry!.boundingBox.min.x < $1.geometry!.boundingBox.min.x } // root cube, then A

        func uv(_ m: SCNMaterial, _ p: SIMD2<Float>) -> SIMD2<Float> {
            let v = SCNVector3Make(CGFloat(p.x), CGFloat(p.y), 0), t = m.diffuse.contentsTransform
            return SIMD2(Float(v.x * t.m11 + v.y * t.m21 + t.m41), Float(v.x * t.m12 + v.y * t.m22 + t.m42))
        }
        XCTAssertEqual(set0.count, 2)
        XCTAssertEqual(set0[0].geometry!.sources(for: .texcoord).count, 1, "textured: UVs kept")
        let own = set0[0].geometry!.firstMaterial!
        XCTAssertTrue(own.diffuse.contents is NSImage)
        XCTAssertEqual(own.diffuse.wrapS, .repeat)
        XCTAssertEqual(uv(own, SIMD2(0.25, 0.25)), SIMD2(0.25, 0.75), "v flipped")
        let inherited = set0[1].geometry!.firstMaterial!
        XCTAssertTrue(inherited.diffuse.contents is NSImage)
        XCTAssertTrue(inherited !== own, "metre UVs need their own transform")
        XCTAssertEqual(uv(inherited, SIMD2(1, 0.25)), SIMD2(0.5, 0.5), "1/textureScale, then the flip")
        XCTAssertTrue(inherited.diffuse.contents as AnyObject === own.diffuse.contents as AnyObject, "one image for both variants")
        XCTAssertTrue(faces(scene, [0, 1])[0].geometry!.firstMaterial!.diffuse.contents is NSColor, "unpainted B stays white")
    }

    func testSnapshotIsNotUniform() throws {
        let (view, scene) = presentedView()
        view.apply(camera: scene.model.scenes[0].camera!, animated: false) // off-iso: the three visible faces differ
        let image = view.snapshot()
        if let path = ProcessInfo.processInfo.environment["VIEWPORT_SNAPSHOT"] { try image.tiffRepresentation?.write(to: URL(fileURLWithPath: path)) }
        XCTAssertEqual(image.size, view.bounds.size)
        let rep = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil).map(NSBitmapImageRep.init(cgImage:)))
        // The sky backdrop is a vertical gradient: uniform along a row. Model pixels are those that differ from the row's
        // left-most pixel (the cube is framed away from the edges).
        let data = try XCTUnwrap(rep.bitmapData)
        var colours = Set<UInt32>(), model = 0, total = 0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
            let row = data + y * rep.bytesPerRow
            for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                let p = row + x * rep.bitsPerPixel / 8
                colours.insert(UInt32(p[0]) << 16 | UInt32(p[1]) << 8 | UInt32(p[2]))
                if (0..<3).contains(where: { abs(Int(p[$0]) - Int(row[$0])) > 6 }) { model += 1 }
                total += 1
            }
        }
        XCTAssertGreaterThan(colours.count, 5)
        XCTAssertTrue((0.03...0.7).contains(Double(model) / Double(total)), "\(model) / \(total)")
    }

    /// Manual probe of the edge depth bias on a real venue: `SIMPLESKP_PROBE=file.skp SIMPLESKP_PROBE_OUT=dir swift test
    /// --filter testProbeSceneSnapshots` writes one PNG per file scene camera; skipped otherwise (needs SketchUp).
    func testProbeSceneSnapshots() throws {
        let env = ProcessInfo.processInfo.environment
        guard let file = env["SIMPLESKP_PROBE"], let out = env["SIMPLESKP_PROBE_OUT"] else { throw XCTSkip("probe only") }
        let model = try SKPReader.load(URL(fileURLWithPath: file))
        let view = ViewportView(frame: NSRect(x: 0, y: 0, width: 1400, height: 900))
        let scene = ViewportScene(model: model)
        view.present(scene)
        for (i, s) in model.scenes.enumerated() {
            guard let camera = s.camera else { continue }
            view.apply(camera: camera, animated: false)
            let png = NSBitmapImageRep(data: view.snapshot().tiffRepresentation!)!.representation(using: .png, properties: [:])!
            try png.write(to: URL(fileURLWithPath: out).appendingPathComponent("scene\(i)-\(s.name).png"))
        }
    }

    func testPlanar2DCADModelFramesTopViewAndHitsHorizontalPlane() {
        let edges = SKPModel.EdgeSet(
            layer: 0,
            positions: [
                SIMD3(-10, -5, 0), SIMD3(10, -5, 0),
                SIMD3(10, -5, 0), SIMD3(10, 5, 0),
                SIMD3(10, 5, 0), SIMD3(-10, 5, 0),
                SIMD3(-10, 5, 0), SIMD3(-10, -5, 0),
            ]
        )
        let root = SKPModel.Definition(name: "", meshes: [], edges: [edges], children: [])
        let model = SKPModel(
            root: root,
            definitions: [],
            materials: [],
            layers: [SKPModel.Layer(name: "0", isVisible: true)],
            scenes: [],
            camera: nil,
            boundsMin: SIMD3(-10, -5, 0),
            boundsMax: SIMD3(10, 5, 0),
            fileInfo: SKPFileInfo(url: URL(fileURLWithPath: "/tmp/plan.dwg"), fileSize: 512, version: "AC1032", versionLabel: "AutoCAD 2018", thumbnailPNG: nil)
        )
        XCTAssertTrue(model.isPlanar2D)

        let view = ViewportView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let scene = ViewportScene(model: model)
        view.present(scene)

        // Framed from .top: camera is directly above (0, 0, 0) in model space.
        let pos = view.cameraNode.simdPosition
        XCTAssertEqual(pos.x, 0, accuracy: 1e-4)
        XCTAssertEqual(pos.y, 0, accuracy: 1e-4)
        XCTAssertGreaterThan(pos.z, 5.0)

        // Even with 0 triangle faces, hitting the viewport centre intersects the Z=0 CAD plan plane.
        let hitPoint = view.hit(CGPoint(x: 400, y: 300))
        XCTAssertNotNil(hitPoint)
        if let hitPoint {
            XCTAssertEqual(hitPoint.x, 0, accuracy: 1e-3)
            XCTAssertEqual(hitPoint.y, 0, accuracy: 1e-3)
            XCTAssertEqual(hitPoint.z, 0, accuracy: 1e-3)
        }
    }

    func testLayerBoundsAndBrightnessPulse() throws {
        var model = SyntheticModel.cube()
        model.layers[1].isVisible = true
        let scene = ViewportScene(model: model)

        // Layer 0 has the root cube (0..1) and instance A (2..3, 0..1, 0..1)
        let bounds0 = try XCTUnwrap(scene.bounds(forLayers: [0]))
        XCTAssertEqual(bounds0.min, SIMD3(0, 0, 0))
        XCTAssertEqual(bounds0.max, SIMD3(3, 1, 1))

        // Layer 1 ("Cotes") has instance B at (0..1, 2..3, 0..1)
        let bounds1 = try XCTUnwrap(scene.bounds(forLayers: [1]))
        XCTAssertEqual(bounds1.min, SIMD3(0, 2, 0))
        XCTAssertEqual(bounds1.max, SIMD3(1, 3, 1))

        // Trigger brightness pulse on Layer 1
        let origEdgeMat = edges(scene, [0, 1])[0].geometry?.firstMaterial
        let origFaceMat = faces(scene, [0, 1])[0].geometry?.firstMaterial
        scene.pulseLayers([1])
        XCTAssertEqual(scene.activePulseLayers, [1])
        XCTAssertTrue(edges(scene, [0, 1])[0].geometry?.firstMaterial !== origEdgeMat, "pulsing edge uses highlight material")
        XCTAssertTrue(faces(scene, [0, 1])[0].geometry?.firstMaterial !== origFaceMat, "pulsing face uses highlight material with emission")

        // Cancelling or finishing the pulse restores the exact original materials
        scene.cancelLayerPulse()
        XCTAssertTrue(scene.activePulseLayers.isEmpty)
        XCTAssertTrue(edges(scene, [0, 1])[0].geometry?.firstMaterial === origEdgeMat)
        XCTAssertTrue(faces(scene, [0, 1])[0].geometry?.firstMaterial === origFaceMat)
    }

    @MainActor
    func testHoverHighlightAndPickLayerForFacesAnd2DEdges() throws {
        // 1. 2D pure-edge CAD plan with two layers: layer 1 at y = 0, layer 2 at y = 4
        let edge1 = SKPModel.EdgeSet(layer: 1, positions: [SIMD3(-5, 0, 0), SIMD3(5, 0, 0)])
        let edge2 = SKPModel.EdgeSet(layer: 2, positions: [SIMD3(-5, 4, 0), SIMD3(5, 4, 0)])
        let cadModel = SKPModel(
            root: SKPModel.Definition(name: "", meshes: [], edges: [edge1, edge2], children: []),
            definitions: [],
            materials: [],
            layers: [
                SKPModel.Layer(name: "0", isVisible: true),
                SKPModel.Layer(name: "MURS", isVisible: true),
                SKPModel.Layer(name: "COTES", isVisible: true),
            ],
            scenes: [],
            camera: nil,
            boundsMin: SIMD3(-5, -2, 0),
            boundsMax: SIMD3(5, 6, 0),
            fileInfo: SKPFileInfo(url: URL(fileURLWithPath: "/tmp/hover2d.dwg"), fileSize: 512, version: "AC1032", versionLabel: "AutoCAD 2018", thumbnailPNG: nil)
        )
        let view = ViewportView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let scene = ViewportScene(model: cadModel)
        view.present(scene)

        // Camera is framed from .top above (0, 2, 0). Let's project (0, 0, 0) and (0, 4, 0) to view points.
        let orthoScale = Float(view.cameraNode.camera!.orthographicScale)
        let yForLayer1 = CGFloat(300.0 + (-2.0 / orthoScale) * 300.0)
        let yForLayer2 = CGFloat(300.0 + (2.0 / orthoScale) * 300.0)

        XCTAssertEqual(view.pickLayer(at: CGPoint(x: 400, y: yForLayer1)), 1, "picks MURS edge at y = 0")
        XCTAssertEqual(view.pickLayer(at: CGPoint(x: 400, y: yForLayer2)), 2, "picks COTES edge at y = 4")
        XCTAssertNil(view.pickLayer(at: CGPoint(x: 400, y: 20)), "no edge far from lines")

        // Hover highlight changes material and restores cleanly when cleared or pulsed
        let origEdge1Mat = edges(scene, [1])[0].geometry?.firstMaterial
        scene.setHoveredLayers([1])
        XCTAssertEqual(scene.hoveredLayers, [1])
        XCTAssertTrue(edges(scene, [1])[0].geometry?.firstMaterial !== origEdge1Mat, "hovered edge gets soft highlight material")

        // Pulsing while hovered preserves original material when pulse finishes, then restores hover highlight
        scene.pulseLayers([1])
        scene.cancelLayerPulse()
        XCTAssertTrue(edges(scene, [1])[0].geometry?.firstMaterial !== origEdge1Mat, "hover highlight restored after pulse")

        scene.setHoveredLayers([])
        XCTAssertTrue(edges(scene, [1])[0].geometry?.firstMaterial === origEdge1Mat, "original material restored when hover cleared")
    }

    @MainActor
    func testVideoProjectorLiveSyphonAndNDIStreams() throws {
        // 1. Verify Codable round-trip for Syphon & NDI projector properties
        let ndiProj = VideoProjector(
            name: "VP 1 — ZU920ST",
            specID: ProjectorSpec.optomaZU920ST.id,
            position: SIMD3<Float>(0, -5, 2),
            target: SIMD3<Float>(0, 0, 2),
            pattern: .ndi,
            liveSourceID: "ndi:MACBOOK (Millumin)",
            liveSourceName: "MACBOOK (Millumin)"
        )
        let encoded = try JSONEncoder().encode(ndiProj)
        let decoded = try JSONDecoder().decode(VideoProjector.self, from: encoded)
        XCTAssertEqual(decoded.pattern, .ndi)
        XCTAssertEqual(decoded.liveSourceID, "ndi:MACBOOK (Millumin)")
        XCTAssertEqual(decoded.liveSourceName, "MACBOOK (Millumin)")

        // 2. If Syphon.framework is available on this machine, verify live zero-copy IOSurface -> colorAtlas + 4-quadrant bounce tints
        if LiveVideoSourceManager.isSyphonAvailable,
           let device = MTLCreateSystemDefaultDevice(),
           let server = SSKPVideoSyphonServer(name: "SimpleSKPTestServer", device: device, isPrivate: true),
           let desc = server.serverDescription {
            defer {
                LiveVideoSourceManager.shared.registerCustomSyphonServerDescription(nil, forIdentifier: "syphon:test-private")
                server.stop()
            }
            LiveVideoSourceManager.shared.registerCustomSyphonServerDescription(desc, forIdentifier: "syphon:test-private")

            let renderer = VideoProjectorRenderer(device: device)
            let syphonProj = VideoProjector(
                name: "VP Syphon",
                specID: ProjectorSpec.optomaZU920ST.id,
                position: SIMD3<Float>(0, -4, 1.5),
                target: SIMD3<Float>(0, 0, 1.5),
                pattern: .syphon,
                liveSourceID: "syphon:test-private",
                liveSourceName: "SimpleSKPTestServer"
            )
            // Initial update creates the SSKPVideoSyphonClient and starts the Mach port handshake
            renderer.update(activeProjectors: [syphonProj], faceChunks: [], zNear: 0.15, zFar: 50.0)

            // Pump the runloop briefly while publishing so Syphon's CFMessagePort delivers the IOSurface
            let deadline = Date(timeIntervalSinceNow: 0.5)
            var updated = Set<Int>()
            while Date() < deadline {
                _ = server.publishTestQuadrants(
                    withWidth: 128,
                    height: 80,
                    topLeftR: 255, topLeftG: 0, topLeftB: 0,
                    topRightR: 0, topRightG: 255, topRightB: 0,
                    bottomLeftR: 0, bottomLeftG: 0, bottomLeftB: 255,
                    bottomRightR: 255, bottomRightG: 255, bottomRightB: 0
                )
                RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.015))
                updated = renderer.updateLiveFramesOnly(activeProjectors: [syphonProj])
                if updated.contains(0) {
                    break
                }
            }
            XCTAssertTrue(updated.contains(0), "Syphon live frame should be received and blitted into slot 0")

            let hg = renderer.quadrantBounceTint(forSlot: 0, quadrant: 0) // Top-Left (Red)
            let hd = renderer.quadrantBounceTint(forSlot: 0, quadrant: 1) // Top-Right (Green)
            let bg = renderer.quadrantBounceTint(forSlot: 0, quadrant: 2) // Bottom-Left (Blue)
            let bd = renderer.quadrantBounceTint(forSlot: 0, quadrant: 3) // Bottom-Right (Yellow)

            XCTAssertGreaterThan(hg.x, hg.y * 2.5, "Top-left quadrant tint should be predominantly red (got \(hg))")
            XCTAssertGreaterThan(hd.y, hd.x * 2.5, "Top-right quadrant tint should be predominantly green (got \(hd))")
            XCTAssertGreaterThan(bg.z, bg.x * 2.5, "Bottom-left quadrant tint should be predominantly blue (got \(bg))")
            XCTAssertGreaterThan(bd.x, bd.z * 2.5, "Bottom-right quadrant tint should be yellow (high R & G, low B: got \(bd))")
        }
    }

    @MainActor
    func testGaussianSplatViewportRenderingAndRaycasting() throws {
        let splat0 = SKPModel.PackedSplat(
            position: SIMD3<Float>(0, 0, 0),
            colorR: 0.95, colorG: 0.15, colorB: 0.15, colorA: 1.0,
            covAx: 0.25, covAy: 0.0, covAz: 0.0,
            covBx: 0.25, covBy: 0.0, covBz: 0.25
        )
        let splat1 = SKPModel.PackedSplat(
            position: SIMD3<Float>(1.5, 0, 0.5),
            colorR: 0.15, colorG: 0.90, colorB: 0.25, colorA: 1.0,
            covAx: 0.20, covAy: 0.0, covAz: 0.0,
            covBx: 0.20, covBy: 0.0, covBz: 0.20
        )
        let subBlock = SKPModel.SplatSubBlock(
            startIndex: 0,
            endIndex: 2,
            boundsMin: SIMD3<Float>(-0.5, -0.5, -0.5),
            boundsMax: SIMD3<Float>(2.0, 0.5, 1.0)
        )
        let cloud = SKPModel.SplatCloud(
            kind: .gaussianSplats,
            splats: [splat0, splat1],
            shDegree: 0,
            shCoefficients: [],
            defaultPointRadius: 0.05,
            subBlocks: [subBlock]
        )
        let model = SKPModel(
            root: SKPModel.Definition(name: ""),
            definitions: [],
            materials: [],
            layers: [SKPModel.Layer(name: "Gaussian Splats", isVisible: true)],
            scenes: [],
            camera: nil,
            boundsMin: SIMD3<Float>(-0.5, -0.5, -0.5),
            boundsMax: SIMD3<Float>(2.0, 0.5, 1.0),
            stats: SKPModel.Stats(splats: 2),
            fileInfo: SKPFileInfo(url: URL(fileURLWithPath: "/tmp/test.splat"), fileSize: 64, version: "SPLAT", versionLabel: "3D Gaussian Splat (.splat)", thumbnailPNG: nil),
            splatCloud: cloud
        )

        let scene = ViewportScene(model: model)
        XCTAssertNotNil(scene.splatNode)
        XCTAssertNotNil(scene.splatRenderer)
        XCTAssertFalse(model.isPlanar2D)

        // Raycast along +Y toward origin in Z-up model space
        let hit = scene.raycastSplatCloud(from: SIMD3<Float>(0, -3, 0), direction: SIMD3<Float>(0, 1, 0), reach: 3.0)
        XCTAssertNotNil(hit)
        if let hit {
            XCTAssertEqual(Double(hit.x), 0.0, accuracy: 1e-4)
            XCTAssertEqual(Double(hit.y), 0.0, accuracy: 1e-4)
            XCTAssertEqual(Double(hit.z), 0.0, accuracy: 1e-4)
        }

        // Layer toggle hides splat rendering and disables raycast hit
        scene.setLayer(0, visible: false)
        XCTAssertEqual(scene.splatNode?.isHidden, true)
        XCTAssertNil(scene.raycastSplatCloud(from: SIMD3<Float>(0, -3, 0), direction: SIMD3<Float>(0, 1, 0), reach: 3.0))

        scene.setLayer(0, visible: true)
        XCTAssertEqual(scene.splatNode?.isHidden, false)

        // Render via ViewportView snapshot and verify non-blank output + MSAA disabled for pure splats
        let view = ViewportView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        view.present(scene)
        XCTAssertEqual(view.antialiasingMode, .none)

        // Verify live GPU sphere & box crop + rotation + 3D wireframe gizmo under Metal API Validation
        var edit = SplatEditState.defaultFor(boundsMin: model.boundsMin, boundsMax: model.boundsMax)
        edit.cropShape = .sphere
        edit.cropRadius = 1.0
        edit.rotationDegrees = SIMD3<Float>(0, 0, 45)
        scene.updateSplatEdit(edit)
        XCTAssertNotNil(scene.modelRoot.childNode(withName: "splatCropGizmo", recursively: false))
        _ = view.snapshot()

        edit.cropShape = .box
        edit.cropBoxSize = SIMD3<Float>(2, 2, 2)
        scene.updateSplatEdit(edit)
        XCTAssertNotNil(scene.modelRoot.childNode(withName: "splatCropGizmo", recursively: false))
        let image = view.snapshot()
        XCTAssertEqual(Int(image.size.width), 320)
        XCTAssertEqual(Int(image.size.height), 240)
    }

    func testRaycastSplatCloudRespectsCropRotationAndClipPlane() {
        let splatOrigin = SKPModel.PackedSplat(
            position: SIMD3<Float>(0, 0, 0),
            colorR: 1, colorG: 0, colorB: 0, colorA: 1,
            covAx: 0.01, covAy: 0, covAz: 0,
            covBx: 0.01, covBy: 0, covBz: 0.01
        )
        let splatEast = SKPModel.PackedSplat(
            position: SIMD3<Float>(3, 0, 0),
            colorR: 0, colorG: 1, colorB: 0, colorA: 1,
            covAx: 0.01, covAy: 0, covAz: 0,
            covBx: 0.01, covBy: 0, covBz: 0.01
        )
        let subBlock = SKPModel.SplatSubBlock(
            startIndex: 0,
            endIndex: 2,
            boundsMin: SIMD3<Float>(-0.2, -0.2, -0.2),
            boundsMax: SIMD3<Float>(3.2, 0.2, 0.2)
        )
        let cloud = SKPModel.SplatCloud(
            kind: .gaussianSplats,
            splats: [splatOrigin, splatEast],
            shDegree: 0,
            shCoefficients: [],
            defaultPointRadius: 0.05,
            subBlocks: [subBlock]
        )
        let model = SKPModel(
            root: SKPModel.Definition(name: ""),
            definitions: [],
            materials: [],
            layers: [SKPModel.Layer(name: "Gaussian Splats", isVisible: true)],
            scenes: [],
            camera: nil,
            boundsMin: SIMD3<Float>(-0.2, -0.2, -0.2),
            boundsMax: SIMD3<Float>(3.2, 0.2, 0.2),
            stats: SKPModel.Stats(splats: 2),
            fileInfo: SKPFileInfo(url: URL(fileURLWithPath: "/tmp/crop-ray.splat"), fileSize: 64, version: "SPLAT", versionLabel: "3D Gaussian Splat (.splat)", thumbnailPNG: nil),
            splatCloud: cloud
        )
        let scene = ViewportScene(model: model)

        // 1. Sphere crop centered at origin with radius 1.0 excludes splatEast at (3, 0, 0)
        var edit = SplatEditState()
        edit.cropShape = .sphere
        edit.cropCenter = .zero
        edit.cropRadius = 1.0
        edit.rotationPivot = .zero
        scene.updateSplatEdit(edit)
        XCTAssertNil(
            scene.raycastSplatCloud(from: SIMD3<Float>(3, -4, 0), direction: SIMD3<Float>(0, 1, 0), reach: 8.0),
            "Cropped-out splats must not be hit by raycast"
        )
        XCTAssertNotNil(
            scene.raycastSplatCloud(from: SIMD3<Float>(0, -4, 0), direction: SIMD3<Float>(0, 1, 0), reach: 8.0),
            "Kept splat at origin must still be hit"
        )

        // 2. 90° Z rotation moves splatEast from (3, 0, 0) to (0, 3, 0)
        edit.cropShape = .none
        edit.rotationDegrees = SIMD3<Float>(0, 0, 90)
        scene.updateSplatEdit(edit)
        let rotatedHit = scene.raycastSplatCloud(from: SIMD3<Float>(-4, 3, 0), direction: SIMD3<Float>(1, 0, 0), reach: 8.0)
        XCTAssertNotNil(rotatedHit, "Rotated splat at (0, 3, 0) must be hit in rotated model space")
        if let rotatedHit {
            XCTAssertEqual(rotatedHit.x, 0, accuracy: 1e-3)
            XCTAssertEqual(rotatedHit.y, 3, accuracy: 1e-3)
            XCTAssertEqual(rotatedHit.z, 0, accuracy: 1e-3)
        }
        XCTAssertNil(
            scene.raycastSplatCloud(from: SIMD3<Float>(3, -4, 0), direction: SIMD3<Float>(0, 1, 0), reach: 8.0),
            "Old unrotated position (3, 0, 0) must no longer hit after 90° Z rotation"
        )

        // 3. Active section plane cutting X > 1.0 excludes splatEast when unrotated
        edit.rotationDegrees = .zero
        scene.updateSplatEdit(edit)
        scene.sectionPlaneAxis = 0
        scene.sectionPlanePosition = 1.0
        scene.sectionPlaneInverted = false
        scene.sectionPlaneEnabled = true
        XCTAssertNil(
            scene.raycastSplatCloud(from: SIMD3<Float>(3, -4, 0), direction: SIMD3<Float>(0, 1, 0), reach: 8.0),
            "Splats clipped by section plane must not be hit"
        )
    }

    func testMetalSplatShaderProjectsOntoWorldModelPosWhenRotated() {
        XCTAssertTrue(
            MetalSplatRenderer.metalShaderSource.contains("float4 clip = vp * float4(worldModelPos, 1.0f);"),
            "Projector & stage light shader must project onto rotated worldModelPos, not unrotated modelPos"
        )
    }

    @MainActor
    func testGaussianSplatGPUFrameTimeBenchmark() throws {
        guard let path = ProcessInfo.processInfo.environment["SIMPLESKP_SPLAT_BENCH"], !path.isEmpty else {
            return
        }
        let url = URL(fileURLWithPath: path)
        let model = try SKPReader.load(url)
        let scene = ViewportScene(model: model)
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            XCTFail("No Metal device")
            return
        }
        let W = 2560, H = 1440
        let cDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: W, height: H, mipmapped: false)
        cDesc.usage = [.renderTarget, .shaderRead]
        cDesc.storageMode = .private
        let dDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: W, height: H, mipmapped: false)
        dDesc.usage = .renderTarget
        dDesc.storageMode = .private
        guard let colorTex = device.makeTexture(descriptor: cDesc),
              let depthTex = device.makeTexture(descriptor: dDesc) else {
            XCTFail("Failed to create Metal render targets")
            return
        }

        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene.scene
        let camNode = SCNNode()
        let cam = SCNCamera()
        cam.fieldOfView = 35
        cam.automaticallyAdjustsZRange = true
        camNode.camera = cam
        scene.modelRoot.addChildNode(camNode)
        renderer.pointOfView = camNode

        let center = (model.boundsMin + model.boundsMax) * 0.5
        let radius = max(1.0, simd_length(model.boundsMax - model.boundsMin) * 0.9)

        var gpuMs: [Double] = []
        var cpuMs: [Double] = []
        let totalFrames = 25
        for f in 0..<totalFrames {
            let angle = Float(f) * 0.15
            let eye = center + SIMD3<Float>(cos(angle) * radius, sin(angle) * radius, radius * 0.55)
            camNode.simdPosition = eye
            camNode.simdLook(at: center, up: SIMD3<Float>(0, 0, 1), localFront: SIMD3<Float>(0, 0, -1))

            let rpd = MTLRenderPassDescriptor()
            rpd.colorAttachments[0].texture = colorTex
            rpd.colorAttachments[0].loadAction = .clear
            rpd.colorAttachments[0].storeAction = .store
            rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0.07, green: 0.08, blue: 0.09, alpha: 1)
            rpd.depthAttachment.texture = depthTex
            rpd.depthAttachment.loadAction = .clear
            rpd.depthAttachment.storeAction = .dontCare
            rpd.depthAttachment.clearDepth = 0.0

            guard let cb = queue.makeCommandBuffer() else { continue }
            let t0 = CFAbsoluteTimeGetCurrent()
            renderer.render(atTime: Double(f) / 60.0, viewport: CGRect(x: 0, y: 0, width: W, height: H), commandBuffer: cb, passDescriptor: rpd)
            cb.commit()
            let t1 = CFAbsoluteTimeGetCurrent()
            cb.waitUntilCompleted()
            if f >= 5 {
                cpuMs.append((t1 - t0) * 1000.0)
                if cb.gpuEndTime > cb.gpuStartTime && cb.gpuStartTime > 0 {
                    gpuMs.append((cb.gpuEndTime - cb.gpuStartTime) * 1000.0)
                }
            }
        }
        gpuMs.sort()
        cpuMs.sort()
        let medGPU = gpuMs.isEmpty ? -1 : gpuMs[gpuMs.count / 2]
        let p95GPU = gpuMs.isEmpty ? -1 : gpuMs[Int(Double(gpuMs.count - 1) * 0.95)]
        let medCPU = cpuMs.isEmpty ? -1 : cpuMs[cpuMs.count / 2]
        print(String(format: "BENCH_RESULT file=%@ splats=%d res=%dx%d | medGPU=%.2f ms (%.1f FPS) p95GPU=%.2f ms | medCPU=%.2f ms",
                     url.lastPathComponent, model.stats.splats, W, H, medGPU, medGPU > 0 ? 1000.0 / medGPU : 0, p95GPU, medCPU))
    }
}
