import Foundation
import simd
import zlib

// MARK: - Splat Crop & Rotation Edit State

public enum SplatCropShape: String, CaseIterable, Sendable, Equatable {
    case none
    case sphere
    case box
}

/// Interactive non-destructive crop & rotation parameters for 3D Gaussian Splats and Point Clouds
/// in SimpleSKP's Z-up metric coordinate space.
public struct SplatEditState: Sendable, Equatable {
    public var cropShape: SplatCropShape = .none
    /// Center of the crop sphere or box in Z-up model space (metres).
    public var cropCenter: SIMD3<Float> = .zero
    /// Radius of the crop sphere in metres (used when `cropShape == .sphere`).
    public var cropRadius: Float = 10.0
    /// Full dimensions (width X, depth Y, height Z) of the crop box in metres (used when `cropShape == .box`).
    public var cropBoxSize: SIMD3<Float> = SIMD3<Float>(20, 20, 20)
    /// When true, keeps splats OUTSIDE the volume instead of inside.
    public var cropInverted: Bool = false
    /// Whether the 3D wireframe crop gizmo is visible in the viewport.
    public var showCropGizmo: Bool = true
    /// Model rotation in degrees (extrinsic XYZ / intrinsic ZYX: `Rz * Ry * Rx`) around `rotationPivot`.
    public var rotationDegrees: SIMD3<Float> = .zero
    /// Pivot around which the model rotates (initialized to the cloud's robust bounds center).
    public var rotationPivot: SIMD3<Float> = .zero

    public init() {}

    public static func defaultFor(boundsMin: SIMD3<Float>, boundsMax: SIMD3<Float>) -> SplatEditState {
        var s = SplatEditState()
        let center = (boundsMin + boundsMax) * 0.5
        let size = simd_max(boundsMax - boundsMin, SIMD3<Float>(repeating: 0.2))
        s.cropCenter = center
        s.rotationPivot = center
        s.cropBoxSize = size
        s.cropRadius = max(0.1, simd_length(size) * 0.5)
        return s
    }

    public var hasRotation: Bool {
        abs(rotationDegrees.x) > 1e-4 || abs(rotationDegrees.y) > 1e-4 || abs(rotationDegrees.z) > 1e-4
    }

    public var hasAnyEdit: Bool {
        cropShape != .none || hasRotation
    }

    /// 3×3 proper rotation matrix `Rz * Ry * Rx` in Z-up model space.
    public var rotationMatrix3x3: simd_float3x3 {
        let rxDeg = rotationDegrees.x.isFinite ? rotationDegrees.x : 0
        let ryDeg = rotationDegrees.y.isFinite ? rotationDegrees.y : 0
        let rzDeg = rotationDegrees.z.isFinite ? rotationDegrees.z : 0
        let rx = rxDeg * .pi / 180.0
        let ry = ryDeg * .pi / 180.0
        let rz = rzDeg * .pi / 180.0
        let cx = cos(rx), sx = sin(rx)
        let cy = cos(ry), sy = sin(ry)
        let cz = cos(rz), sz = sin(rz)

        let mX = simd_float3x3(columns: (
            SIMD3<Float>(1, 0, 0),
            SIMD3<Float>(0, cx, sx),
            SIMD3<Float>(0, -sx, cx)
        ))
        let mY = simd_float3x3(columns: (
            SIMD3<Float>(cy, 0, -sy),
            SIMD3<Float>(0, 1, 0),
            SIMD3<Float>(sy, 0, cy)
        ))
        let mZ = simd_float3x3(columns: (
            SIMD3<Float>(cz, sz, 0),
            SIMD3<Float>(-sz, cz, 0),
            SIMD3<Float>(0, 0, 1)
        ))
        return mZ * mY * mX
    }

    /// 4×4 transform `T(pivot) * R * T(-pivot)` in Z-up model space.
    public var modelTransform4x4: simd_float4x4 {
        let r = rotationMatrix3x3
        let p = SIMD3<Float>(
            rotationPivot.x.isFinite ? rotationPivot.x : 0,
            rotationPivot.y.isFinite ? rotationPivot.y : 0,
            rotationPivot.z.isFinite ? rotationPivot.z : 0
        )
        let t = p - (r * p)
        return simd_float4x4(columns: (
            SIMD4<Float>(r.columns.0, 0),
            SIMD4<Float>(r.columns.1, 0),
            SIMD4<Float>(r.columns.2, 0),
            SIMD4<Float>(t, 1)
        ))
    }

    /// Evaluates whether a Z-up position (ALREADY rotated by `modelTransform4x4`) passes the crop filter.
    @inline(__always)
    public func keeps(rotatedPosition p: SIMD3<Float>) -> Bool {
        guard p.x.isFinite, p.y.isFinite, p.z.isFinite else { return false }
        let center = SIMD3<Float>(
            cropCenter.x.isFinite ? cropCenter.x : 0,
            cropCenter.y.isFinite ? cropCenter.y : 0,
            cropCenter.z.isFinite ? cropCenter.z : 0
        )
        switch cropShape {
        case .none:
            return true
        case .sphere:
            let d = p - center
            let safeRadius = cropRadius.isFinite ? cropRadius : 10.0
            let r = max(1e-4, safeRadius)
            let inside = simd_length_squared(d) <= r * r
            return cropInverted ? !inside : inside
        case .box:
            let safeBox = SIMD3<Float>(
                cropBoxSize.x.isFinite ? cropBoxSize.x : 20.0,
                cropBoxSize.y.isFinite ? cropBoxSize.y : 20.0,
                cropBoxSize.z.isFinite ? cropBoxSize.z : 20.0
            )
            let half = simd_max(safeBox * 0.5, SIMD3<Float>(repeating: 1e-4))
            let d = simd_abs(p - center)
            let inside = (d.x <= half.x) && (d.y <= half.y) && (d.z <= half.z)
            return cropInverted ? !inside : inside
        }
    }

    /// Fast sampled estimate (or exact count for <= 200k splats) of how many splats survive the current crop.
    public func estimateKeptCount(in cloud: SKPModel.SplatCloud) -> Int {
        let total = cloud.count
        guard total > 0 else { return 0 }
        guard cropShape != .none else { return total }
        let r = rotationMatrix3x3
        let p0 = rotationPivot
        let stride = total > 200_000 ? max(1, total / 100_000) : 1
        var sampled = 0
        var kept = 0
        cloud.splats.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            var i = 0
            while i < total {
                let pos = ptr[i].position
                let rotPos = r * (pos - p0) + p0
                if keeps(rotatedPosition: rotPos) {
                    kept += 1
                }
                sampled += 1
                i += stride
            }
        }
        guard sampled > 0 else { return 0 }
        if stride == 1 { return kept }
        return Int((Double(kept) / Double(sampled)) * Double(total))
    }

    /// Estimates Euler rotation degrees `(rx, ry, rz)` that level the dominant ground plane of `cloud`
    /// onto horizontal `Z`-up using 3×3 PCA (Jacobi eigendecomposition) on the dense core splats.
    public static func estimateAutoHorizonRotationDegrees(
        for cloud: SKPModel.SplatCloud,
        boundsMin: SIMD3<Float>,
        boundsMax: SIMD3<Float>
    ) -> SIMD3<Float> {
        let total = cloud.count
        guard total >= 16 else { return .zero }

        let stride = max(1, total / 32_768)
        let pad = simd_max(boundsMax - boundsMin, SIMD3<Float>(repeating: 0.1)) * 0.1
        let lo = boundsMin - pad
        let hi = boundsMax + pad

        var samples: [SIMD3<Float>] = []
        samples.reserveCapacity(min(total, 32_768))
        cloud.splats.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            var i = 0
            while i < total {
                let s = ptr[i]
                let p = s.position
                if p.x.isFinite && p.y.isFinite && p.z.isFinite && s.colorA >= 0.10
                    && p.x >= lo.x && p.x <= hi.x && p.y >= lo.y && p.y <= hi.y && p.z >= lo.z && p.z <= hi.z {
                    samples.append(p)
                }
                i += stride
            }
        }
        guard samples.count >= 16 else { return .zero }

        var mean = SIMD3<Double>.zero
        for p in samples {
            mean += SIMD3<Double>(Double(p.x), Double(p.y), Double(p.z))
        }
        mean /= Double(samples.count)

        var c00 = 0.0, c01 = 0.0, c02 = 0.0, c11 = 0.0, c12 = 0.0, c22 = 0.0
        for p in samples {
            let dx = Double(p.x) - mean.x
            let dy = Double(p.y) - mean.y
            let dz = Double(p.z) - mean.z
            c00 += dx * dx; c01 += dx * dy; c02 += dx * dz
            c11 += dy * dy; c12 += dy * dz; c22 += dz * dz
        }

        var normal = smallestEigenvector3x3(c00: c00, c01: c01, c02: c02, c11: c11, c12: c12, c22: c22)
        if normal.z < 0 { normal = -normal }
        let up = SIMD3<Float>(0, 0, 1)
        let dotVal = simd_clamp(simd_dot(normal, up), -1.0, 1.0)
        if dotVal > 0.99999 { return .zero }

        let axis = simd_cross(normal, up)
        let axisLen = simd_length(axis)
        let q: simd_quatf
        if axisLen < 1e-6 {
            q = simd_quatf(angle: .pi, axis: SIMD3<Float>(1, 0, 0))
        } else {
            q = simd_quatf(angle: acos(dotVal), axis: axis / axisLen)
        }
        let R = simd_float3x3(q)
        return eulerXYZDegrees(from: R)
    }

    /// Extracts extrinsic XYZ (matching `Rz * Ry * Rx`) Euler angles in degrees from a proper 3×3 rotation matrix.
    public static func eulerXYZDegrees(from R: simd_float3x3) -> SIMD3<Float> {
        // R = Rz * Ry * Rx => R[0][2] = -sin(ry) (column 0, row 2 is R.columns.0.z)
        let sinY = simd_clamp(-R.columns.0.z, -1.0, 1.0)
        let ry = asin(sinY)
        let rx: Float
        let rz: Float
        if abs(cos(ry)) > 1e-5 {
            rx = atan2(R.columns.1.z, R.columns.2.z)
            rz = atan2(R.columns.0.y, R.columns.0.x)
        } else {
            rx = atan2(-R.columns.2.y, R.columns.1.y)
            rz = 0
        }
        let deg: Float = 180.0 / .pi
        return SIMD3<Float>(rx * deg, ry * deg, rz * deg)
    }

    /// Symmetric 3×3 Jacobi eigensolver returning the unit eigenvector of the smallest eigenvalue.
    private static func smallestEigenvector3x3(
        c00: Double, c01: Double, c02: Double, c11: Double, c12: Double, c22: Double
    ) -> SIMD3<Float> {
        var a = [
            [c00, c01, c02],
            [c01, c11, c12],
            [c02, c12, c22],
        ]
        var v = [
            [1.0, 0.0, 0.0],
            [0.0, 1.0, 0.0],
            [0.0, 0.0, 1.0],
        ]
        for _ in 0..<24 {
            // Find largest off-diagonal element
            var p = 0, q = 1
            var maxVal = abs(a[0][1])
            if abs(a[0][2]) > maxVal { maxVal = abs(a[0][2]); p = 0; q = 2 }
            if abs(a[1][2]) > maxVal { maxVal = abs(a[1][2]); p = 1; q = 2 }
            if maxVal < 1e-12 { break }

            let diff = a[q][q] - a[p][p]
            let phi = 0.5 * atan2(2.0 * a[p][q], diff)
            let c = cos(phi)
            let s = sin(phi)

            let app = a[p][p], aqq = a[q][q], apq = a[p][q]
            a[p][p] = c * c * app - 2.0 * s * c * apq + s * s * aqq
            a[q][q] = s * s * app + 2.0 * s * c * apq + c * c * aqq
            a[p][q] = 0; a[q][p] = 0

            for r in 0..<3 where r != p && r != q {
                let arp = a[r][p], arq = a[r][q]
                a[r][p] = c * arp - s * arq; a[p][r] = a[r][p]
                a[r][q] = s * arp + c * arq; a[q][r] = a[r][q]
            }
            for r in 0..<3 {
                let vrp = v[r][p], vrq = v[r][q]
                v[r][p] = c * vrp - s * vrq
                v[r][q] = s * vrp + c * vrq
            }
        }
        var minIdx = 0
        if a[1][1] < a[minIdx][minIdx] { minIdx = 1 }
        if a[2][2] < a[minIdx][minIdx] { minIdx = 2 }
        let n = SIMD3<Float>(Float(v[0][minIdx]), Float(v[1][minIdx]), Float(v[2][minIdx]))
        let len = simd_length(n)
        return len > 1e-6 ? (n / len) : SIMD3<Float>(0, 0, 1)
    }
}

// MARK: - Lossless Exporter in Original Format (.ply, .splat, .spz)

public enum SplatExportError: LocalizedError {
    case unsupportedFormat(String)
    case emptyResult
    case unreadableSource(URL)
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext):
            return L("Export non pris en charge pour le format .\(ext).", "Export is not supported for .\(ext) format.")
        case .emptyResult:
            return L("Le recadrage ne conserve aucun splat. Agrandir la zone ou décocher « Inverser ».",
                     "The crop volume contains 0 splats. Enlarge the volume or disable Invert.")
        case .unreadableSource(let url):
            return L("Impossible de relire le fichier source \(url.lastPathComponent).",
                     "Unable to read source file \(url.lastPathComponent).")
        case .writeFailed(let msg):
            return L("Échec de l’écriture : \(msg)", "Write failed: \(msg)")
        }
    }
}

public enum SplatAndPointCloudExporter {

    public struct Result: Sendable {
        public let outputURL: URL
        public let inputCount: Int
        public let outputCount: Int
    }

    /// Exports a cropped and rotated copy of `sourceURL` to `destinationURL` in its exact original format
    /// (`.ply` binary 3DGS / point cloud, `.splat`, or `.spz`), using atomic file replacement.
    public static func export(
        sourceURL: URL,
        to destinationURL: URL,
        edit: SplatEditState
    ) throws -> Result {
        let ext = sourceURL.pathExtension.lowercased()
        switch ext {
        case "ply":
            return try exportPLY(sourceURL: sourceURL, to: destinationURL, edit: edit)
        case "splat":
            return try exportDotSplat(sourceURL: sourceURL, to: destinationURL, edit: edit)
        case "spz":
            return try exportSPZ(sourceURL: sourceURL, to: destinationURL, edit: edit)
        default:
            throw SplatExportError.unsupportedFormat(ext)
        }
    }

    // MARK: - Quaternion & Coordinate Helpers

    /// Proper rotation matrix M mapping COLMAP RDF `(x, y, z)` -> SimpleSKP Z-up `(x, z, -y)`.
    private static let mRDFtoZUp = simd_float3x3(columns: (
        SIMD3<Float>(1, 0, 0),
        SIMD3<Float>(0, 0, -1),
        SIMD3<Float>(0, 1, 0)
    ))

    /// Proper rotation matrix M mapping SPZ RUB `(x, y, z)` -> SimpleSKP Z-up `(x, -z, y)`.
    private static let mRUBtoZUp = simd_float3x3(columns: (
        SIMD3<Float>(1, 0, 0),
        SIMD3<Float>(0, 0, 1),
        SIMD3<Float>(0, -1, 0)
    ))

    @inline(__always)
    private static func quatMulWXYZ(_ q1: SIMD4<Float>, _ q2: SIMD4<Float>) -> SIMD4<Float> {
        let w1 = q1.x, x1 = q1.y, y1 = q1.z, z1 = q1.w
        let w2 = q2.x, x2 = q2.y, y2 = q2.z, z2 = q2.w
        return SIMD4<Float>(
            w1 * w2 - x1 * x2 - y1 * y2 - z1 * z2,
            w1 * x2 + x1 * w2 + y1 * z2 - z1 * y2,
            w1 * y2 - x1 * z2 + y1 * w2 + z1 * x2,
            w1 * z2 + x1 * y2 - y1 * x2 + z1 * w2
        )
    }

    private static func quatWXYZ(from R: simd_float3x3) -> SIMD4<Float> {
        let q = simd_quatf(R)
        let v = q.vector // (x, y, z, w)
        return SIMD4<Float>(v.w, v.x, v.y, v.z)
    }

    /// Exact SH1 band rotation matrix in native coordinates for a native-space rotation `R_native`.
    /// SH1 basis is `[-y, z, -x] = P * [x, y, z]`.
    private static func sh1RotationMatrix(nativeRotation R: simd_float3x3) -> simd_float3x3 {
        let P = simd_float3x3(columns: (
            SIMD3<Float>(0, 0, -1),
            SIMD3<Float>(-1, 0, 0),
            SIMD3<Float>(0, 1, 0)
        ))
        return P * R * P.transpose
    }

    private static func writeAtomically(_ data: Data, to destinationURL: URL) throws {
        let dir = destinationURL.deletingLastPathComponent()
        let tmpURL = dir.appendingPathComponent(".\(destinationURL.lastPathComponent).tmp-\(UUID().uuidString)")
        do {
            try data.write(to: tmpURL, options: .atomic)
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                _ = try FileManager.default.replaceItemAt(destinationURL, withItemAt: tmpURL)
            } else {
                try FileManager.default.moveItem(at: tmpURL, to: destinationURL)
            }
        } catch {
            try? FileManager.default.removeItem(at: tmpURL)
            throw SplatExportError.writeFailed(error.localizedDescription)
        }
    }

    // MARK: - 1. `.ply` Lossless Exporter (3DGS Binary Little Endian & Point Cloud Binary Little Endian)

    private struct PLYProp {
        let name: String
        let typeToken: String
        let byteSize: Int
        let byteOffset: Int
    }

    private static func exportPLY(sourceURL: URL, to destinationURL: URL, edit: SplatEditState) throws -> Result {
        guard let data = try? Data(contentsOf: sourceURL, options: .mappedIfSafe) else {
            throw SplatExportError.unreadableSource(sourceURL)
        }

        // Locate end_header
        let endMarker = Data("end_header".utf8)
        guard let markerRange = data.range(of: endMarker, in: 0..<min(data.count, 65_536)) else {
            throw SplatExportError.unreadableSource(sourceURL)
        }
        var bodyStart = markerRange.upperBound
        while bodyStart < data.count && (data[bodyStart] == 0x0D || data[bodyStart] == 0x0A) {
            let b = data[bodyStart]
            bodyStart += 1
            if b == 0x0A { break }
        }
        guard let headerText = String(data: data[0..<markerRange.lowerBound], encoding: .ascii)
            ?? String(data: data[0..<markerRange.lowerBound], encoding: .utf8) else {
            throw SplatExportError.unreadableSource(sourceURL)
        }

        var isBinaryLE = false
        var vertexCount = 0
        var inVertex = false
        var vertexHasListProperty = false
        var props: [PLYProp] = []
        var offset = 0
        var headerLines: [String] = []
        var vertexLineIdx: Int?

        headerText.enumerateLines { line, _ in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("format ") {
                if trimmed.contains("binary_little_endian") { isBinaryLE = true }
            } else if trimmed.hasPrefix("element ") {
                let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
                if parts.count >= 3 && parts[1] == "vertex" {
                    inVertex = true
                    vertexCount = Int(parts[2]) ?? 0
                    vertexLineIdx = headerLines.count
                } else {
                    inVertex = false
                }
            } else if inVertex && trimmed.hasPrefix("property ") {
                let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
                if parts.count >= 3 && parts[1] == "list" {
                    vertexHasListProperty = true
                } else if parts.count >= 3 {
                    let t = String(parts[1])
                    let n = String(parts[2])
                    let sz: Int = {
                        switch t.lowercased() {
                        case "char", "int8", "uchar", "uint8": return 1
                        case "short", "int16", "ushort", "uint16": return 2
                        case "int", "int32", "uint", "uint32", "float", "float32": return 4
                        case "double", "float64": return 8
                        default: return 0
                        }
                    }()
                    props.append(PLYProp(name: n, typeToken: t, byteSize: sz, byteOffset: offset))
                    offset += sz
                }
            }
            headerLines.append(line)
        }

        guard isBinaryLE, !vertexHasListProperty, vertexCount > 0, offset > 0, let vLineIdx = vertexLineIdx else {
            throw SplatExportError.unsupportedFormat("ply (binary_little_endian requis)")
        }
        let stride = offset
        let (payloadBytes, mulOverflow) = vertexCount.multipliedReportingOverflow(by: stride)
        let (endOffset, addOverflow) = bodyStart.addingReportingOverflow(payloadBytes)
        guard !mulOverflow, !addOverflow, endOffset <= data.count else {
            throw SplatExportError.unreadableSource(sourceURL)
        }

        let propByName = Dictionary(uniqueKeysWithValues: props.map { ($0.name, $0) })
        guard let pX = propByName["x"], let pY = propByName["y"], let pZ = propByName["z"],
              pX.byteSize == 4, pY.byteSize == 4, pZ.byteSize == 4 else {
            throw SplatExportError.unreadableSource(sourceURL)
        }

        let isGaussianSplat = propByName["f_dc_0"] != nil && propByName["scale_0"] != nil && propByName["rot_0"] != nil
        let pRot0 = propByName["rot_0"], pRot1 = propByName["rot_1"], pRot2 = propByName["rot_2"], pRot3 = propByName["rot_3"]
        let canRotateQuat = isGaussianSplat
            && pRot0?.byteSize == 4 && pRot1?.byteSize == 4 && pRot2?.byteSize == 4 && pRot3?.byteSize == 4

        // Optional SH1 properties for exact SH1 rotation
        var restProps: [PLYProp] = []
        for k in 0..<45 {
            if let rp = propByName["f_rest_\(k)"] { restProps.append(rp) } else { break }
        }
        let fileBandsPerChannel = restProps.count / 3
        let canRotateSH1 = isGaussianSplat && fileBandsPerChannel >= 3 && edit.hasRotation && (0..<3).allSatisfy { ch in
            let baseIdx = ch * fileBandsPerChannel
            return restProps[baseIdx + 0].byteSize == 4
                && restProps[baseIdx + 1].byteSize == 4
                && restProps[baseIdx + 2].byteSize == 4
        }

        let rZUp = edit.rotationMatrix3x3
        let pivotZUp = edit.rotationPivot
        let M = isGaussianSplat ? mRDFtoZUp : matrix_identity_float3x3
        let MT = M.transpose
        let rDeltaNative = MT * rZUp * M
        let qDeltaNative = quatWXYZ(from: rDeltaNative)
        let sh1Rot = sh1RotationMatrix(nativeRotation: rDeltaNative)
        let hasRot = edit.hasRotation

        // Pass 1: Filter & collect kept indices + transformed rows directly into output Data
        var outBody = Data()
        outBody.reserveCapacity(min(data.count - bodyStart, vertexCount * stride))
        var keptCount = 0

        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            let vBase = base.advanced(by: bodyStart)
            var rowScratch = [UInt8](repeating: 0, count: stride)

            for i in 0..<vertexCount {
                let rowOff = i * stride
                let nx = Float(bitPattern: vBase.loadUnaligned(fromByteOffset: rowOff + pX.byteOffset, as: UInt32.self).littleEndian)
                let ny = Float(bitPattern: vBase.loadUnaligned(fromByteOffset: rowOff + pY.byteOffset, as: UInt32.self).littleEndian)
                let nz = Float(bitPattern: vBase.loadUnaligned(fromByteOffset: rowOff + pZ.byteOffset, as: UInt32.self).littleEndian)

                let pNative = SIMD3<Float>(nx.isFinite ? nx : 0, ny.isFinite ? ny : 0, nz.isFinite ? nz : 0)
                let pZUp = M * pNative
                let pZUpRot = hasRot ? (rZUp * (pZUp - pivotZUp) + pivotZUp) : pZUp

                guard edit.keeps(rotatedPosition: pZUpRot) else { continue }

                // Copy exact original row bytes so every single property is preserved losslessly
                rowScratch.withUnsafeMutableBytes { dstBuf in
                    memcpy(dstBuf.baseAddress!, vBase.advanced(by: rowOff), stride)
                    let dst = dstBuf.baseAddress!

                    if hasRot {
                        let pNativeNew = MT * pZUpRot
                        var bx = pNativeNew.x.bitPattern.littleEndian
                        var by = pNativeNew.y.bitPattern.littleEndian
                        var bz = pNativeNew.z.bitPattern.littleEndian
                        memcpy(dst.advanced(by: pX.byteOffset), &bx, 4)
                        memcpy(dst.advanced(by: pY.byteOffset), &by, 4)
                        memcpy(dst.advanced(by: pZ.byteOffset), &bz, 4)

                        if canRotateQuat, let pRot0, let pRot1, let pRot2, let pRot3 {
                            let qw = Float(bitPattern: dst.loadUnaligned(fromByteOffset: pRot0.byteOffset, as: UInt32.self).littleEndian)
                            let qx = Float(bitPattern: dst.loadUnaligned(fromByteOffset: pRot1.byteOffset, as: UInt32.self).littleEndian)
                            let qy = Float(bitPattern: dst.loadUnaligned(fromByteOffset: pRot2.byteOffset, as: UInt32.self).littleEndian)
                            let qz = Float(bitPattern: dst.loadUnaligned(fromByteOffset: pRot3.byteOffset, as: UInt32.self).littleEndian)
                            var qIn = SIMD4<Float>(qw, qx, qy, qz)
                            let qLen = simd_length(qIn)
                            if qLen > 1e-8 { qIn /= qLen } else { qIn = SIMD4<Float>(1, 0, 0, 0) }
                            let qOut = quatMulWXYZ(qDeltaNative, qIn)
                            var bw = qOut.x.bitPattern.littleEndian
                            var bqx = qOut.y.bitPattern.littleEndian
                            var bqy = qOut.z.bitPattern.littleEndian
                            var bqz = qOut.w.bitPattern.littleEndian
                            memcpy(dst.advanced(by: pRot0.byteOffset), &bw, 4)
                            memcpy(dst.advanced(by: pRot1.byteOffset), &bqx, 4)
                            memcpy(dst.advanced(by: pRot2.byteOffset), &bqy, 4)
                            memcpy(dst.advanced(by: pRot3.byteOffset), &bqz, 4)
                        }

                        if canRotateSH1 {
                            for ch in 0..<3 {
                                let baseIdx = ch * fileBandsPerChannel
                                let p0 = restProps[baseIdx + 0], p1 = restProps[baseIdx + 1], p2 = restProps[baseIdx + 2]
                                let c0 = Float(bitPattern: dst.loadUnaligned(fromByteOffset: p0.byteOffset, as: UInt32.self).littleEndian)
                                let c1 = Float(bitPattern: dst.loadUnaligned(fromByteOffset: p1.byteOffset, as: UInt32.self).littleEndian)
                                let c2 = Float(bitPattern: dst.loadUnaligned(fromByteOffset: p2.byteOffset, as: UInt32.self).littleEndian)
                                let rotC = sh1Rot * SIMD3<Float>(c0, c1, c2)
                                var b0 = rotC.x.bitPattern.littleEndian
                                var b1 = rotC.y.bitPattern.littleEndian
                                var b2 = rotC.z.bitPattern.littleEndian
                                memcpy(dst.advanced(by: p0.byteOffset), &b0, 4)
                                memcpy(dst.advanced(by: p1.byteOffset), &b1, 4)
                                memcpy(dst.advanced(by: p2.byteOffset), &b2, 4)
                            }
                        }
                    }
                }
                outBody.append(contentsOf: rowScratch)
                keptCount += 1
            }
        }

        guard keptCount > 0 else { throw SplatExportError.emptyResult }

        headerLines[vLineIdx] = "element vertex \(keptCount)"
        let outHeaderStr = headerLines.joined(separator: "\n") + "\nend_header\n"
        var finalData = Data(outHeaderStr.utf8)
        finalData.append(outBody)
        try writeAtomically(finalData, to: destinationURL)
        return Result(outputURL: destinationURL, inputCount: vertexCount, outputCount: keptCount)
    }

    // MARK: - 2. `.splat` Lossless Exporter (antimatter15 32-byte format)

    private static func exportDotSplat(sourceURL: URL, to destinationURL: URL, edit: SplatEditState) throws -> Result {
        guard let data = try? Data(contentsOf: sourceURL, options: .mappedIfSafe) else {
            throw SplatExportError.unreadableSource(sourceURL)
        }
        let stride = 32
        let count = data.count / stride
        guard count > 0 else { throw SplatExportError.unreadableSource(sourceURL) }

        let rZUp = edit.rotationMatrix3x3
        let pivotZUp = edit.rotationPivot
        let M = mRDFtoZUp
        let MT = M.transpose
        let rDeltaNative = MT * rZUp * M
        let qDeltaNative = quatWXYZ(from: rDeltaNative)
        let hasRot = edit.hasRotation

        var outData = Data()
        outData.reserveCapacity(data.count)
        var keptCount = 0

        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var row = [UInt8](repeating: 0, count: 32)
            for i in 0..<count {
                let off = i * 32
                let px = base.loadUnaligned(fromByteOffset: off + 0, as: Float.self)
                let py = base.loadUnaligned(fromByteOffset: off + 4, as: Float.self)
                let pz = base.loadUnaligned(fromByteOffset: off + 8, as: Float.self)
                let pZUp = M * SIMD3<Float>(px.isFinite ? px : 0, py.isFinite ? py : 0, pz.isFinite ? pz : 0)
                let pZUpRot = hasRot ? (rZUp * (pZUp - pivotZUp) + pivotZUp) : pZUp
                guard edit.keeps(rotatedPosition: pZUpRot) else { continue }

                row.withUnsafeMutableBytes { dstBuf in
                    memcpy(dstBuf.baseAddress!, base.advanced(by: off), 32)
                    let dst = dstBuf.baseAddress!
                    if hasRot {
                        let pNew = MT * pZUpRot
                        var bx = pNew.x.bitPattern.littleEndian
                        var by = pNew.y.bitPattern.littleEndian
                        var bz = pNew.z.bitPattern.littleEndian
                        memcpy(dst.advanced(by: 0), &bx, 4)
                        memcpy(dst.advanced(by: 4), &by, 4)
                        memcpy(dst.advanced(by: 8), &bz, 4)

                        let rw = (Float(dst.loadUnaligned(fromByteOffset: 28, as: UInt8.self)) - 128.0) / 128.0
                        let rx = (Float(dst.loadUnaligned(fromByteOffset: 29, as: UInt8.self)) - 128.0) / 128.0
                        let ry = (Float(dst.loadUnaligned(fromByteOffset: 30, as: UInt8.self)) - 128.0) / 128.0
                        let rz = (Float(dst.loadUnaligned(fromByteOffset: 31, as: UInt8.self)) - 128.0) / 128.0
                        var qIn = SIMD4<Float>(rw, rx, ry, rz)
                        let qLen = simd_length(qIn)
                        if qLen > 1e-8 { qIn /= qLen } else { qIn = SIMD4<Float>(1, 0, 0, 0) }
                        let qOut = quatMulWXYZ(qDeltaNative, qIn)
                        let enc: (Float) -> UInt8 = { v in UInt8(simd_clamp(round(v * 128.0 + 128.0), 0, 255)) }
                        dst.storeBytes(of: enc(qOut.x), toByteOffset: 28, as: UInt8.self)
                        dst.storeBytes(of: enc(qOut.y), toByteOffset: 29, as: UInt8.self)
                        dst.storeBytes(of: enc(qOut.z), toByteOffset: 30, as: UInt8.self)
                        dst.storeBytes(of: enc(qOut.w), toByteOffset: 31, as: UInt8.self)
                    }
                }
                outData.append(contentsOf: row)
                keptCount += 1
            }
        }

        guard keptCount > 0 else { throw SplatExportError.emptyResult }
        try writeAtomically(outData, to: destinationURL)
        return Result(outputURL: destinationURL, inputCount: count, outputCount: keptCount)
    }

    // MARK: - 3. `.spz` Lossless Exporter (Niantic NGSP v2/v3 gzipped)

    private static func exportSPZ(sourceURL: URL, to destinationURL: URL, edit: SplatEditState) throws -> Result {
        guard let fileData = try? Data(contentsOf: sourceURL, options: .mappedIfSafe) else {
            throw SplatExportError.unreadableSource(sourceURL)
        }
        let rawData: Data
        let wasGzipped: Bool
        if fileData.count >= 4 && fileData.starts(with: Data("NGSP".utf8)) {
            rawData = fileData
            wasGzipped = false
        } else {
            rawData = try gunzip(fileData, sourceURL: sourceURL)
            wasGzipped = true
        }
        guard rawData.count >= 16 else { throw SplatExportError.unreadableSource(sourceURL) }

        let result: (Data, Int, Int) = try rawData.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { throw SplatExportError.unreadableSource(sourceURL) }
            let magic = base.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian
            let version = base.loadUnaligned(fromByteOffset: 4, as: UInt32.self).littleEndian
            let numPoints = Int(base.loadUnaligned(fromByteOffset: 8, as: UInt32.self).littleEndian)
            let shDegree = base.loadUnaligned(fromByteOffset: 12, as: UInt8.self)
            let fractionalBits = base.loadUnaligned(fromByteOffset: 13, as: UInt8.self)
            let flags = base.loadUnaligned(fromByteOffset: 14, as: UInt8.self)
            let reserved = base.loadUnaligned(fromByteOffset: 15, as: UInt8.self)

            guard magic == 0x5053474E, version >= 1, version <= 3, numPoints > 0, shDegree <= 3, fractionalBits <= 30 else {
                throw SplatExportError.unreadableSource(sourceURL)
            }

            let usesFloat16 = (version == 1)
            let usesSmallestThree = (version >= 3)
            let posBytesPer = usesFloat16 ? 6 : 9
            let rotBytesPer = usesSmallestThree ? 4 : 3
            let shCoeffsPer: Int = { switch shDegree { case 1: return 9; case 2: return 24; case 3: return 45; default: return 0 } }()

            let bytesPerPoint = posBytesPer + 1 + 3 + 3 + rotBytesPer + shCoeffsPer
            let (payloadBytes, mulOverflow) = numPoints.multipliedReportingOverflow(by: bytesPerPoint)
            let (expected, addOverflow) = payloadBytes.addingReportingOverflow(16)
            guard !mulOverflow, !addOverflow, rawData.count >= expected else {
                throw SplatExportError.unreadableSource(sourceURL)
            }
            let posOff = 16
            let alphaOff = posOff + numPoints * posBytesPer
            let colorOff = alphaOff + numPoints
            let scaleOff = colorOff + numPoints * 3
            let rotOff = scaleOff + numPoints * 3
            let shOff = rotOff + numPoints * rotBytesPer

            let ptr = base.assumingMemoryBound(to: UInt8.self)
            let posScale = 1.0 / Float(1 << Int(fractionalBits))
            let invPosScale = Float(1 << Int(fractionalBits))
            let sqrt1_2: Float = 0.7071067811865475

            let rZUp = edit.rotationMatrix3x3
            let pivotZUp = edit.rotationPivot
            let M = mRUBtoZUp
            let MT = M.transpose
            let rDeltaNative = MT * rZUp * M
            let qDeltaNative = quatWXYZ(from: rDeltaNative)
            let hasRot = edit.hasRotation

            var keptIndices: [Int] = []
            var newPositionsRUB: [SIMD3<Float>] = []
            keptIndices.reserveCapacity(numPoints)
            if hasRot { newPositionsRUB.reserveCapacity(numPoints) }

            for i in 0..<numPoints {
                let px: Float, py: Float, pz: Float
                if usesFloat16 {
                    let o = posOff + i * 6
                    px = Float(base.loadUnaligned(fromByteOffset: o + 0, as: Float16.self))
                    py = Float(base.loadUnaligned(fromByteOffset: o + 2, as: Float16.self))
                    pz = Float(base.loadUnaligned(fromByteOffset: o + 4, as: Float16.self))
                } else {
                    let o = posOff + i * 9
                    px = readFixed24(ptr, offset: o + 0, scale: posScale)
                    py = readFixed24(ptr, offset: o + 3, scale: posScale)
                    pz = readFixed24(ptr, offset: o + 6, scale: posScale)
                }
                let pZUp = M * SIMD3<Float>(px, py, pz)
                let pZUpRot = hasRot ? (rZUp * (pZUp - pivotZUp) + pivotZUp) : pZUp
                guard edit.keeps(rotatedPosition: pZUpRot) else { continue }
                keptIndices.append(i)
                if hasRot {
                    newPositionsRUB.append(MT * pZUpRot)
                }
            }

            let outCount = keptIndices.count
            guard outCount > 0 else { throw SplatExportError.emptyResult }

            // Assemble output NGSP payload (always preserve original version / fractionalBits / shDegree)
            var out = Data()
            out.reserveCapacity(16 + outCount * (posBytesPer + 1 + 3 + 3 + rotBytesPer + shCoeffsPer))
            var mLE = magic.littleEndian
            var vLE = version.littleEndian
            var nLE = UInt32(outCount).littleEndian
            withUnsafeBytes(of: &mLE) { out.append(contentsOf: $0) }
            withUnsafeBytes(of: &vLE) { out.append(contentsOf: $0) }
            withUnsafeBytes(of: &nLE) { out.append(contentsOf: $0) }
            out.append(contentsOf: [shDegree, fractionalBits, flags, reserved])

            // 1. Positions
            for (k, origIdx) in keptIndices.enumerated() {
                if hasRot {
                    let p = newPositionsRUB[k]
                    if usesFloat16 {
                        var hx = Float16(p.x), hy = Float16(p.y), hz = Float16(p.z)
                        withUnsafeBytes(of: &hx) { out.append(contentsOf: $0) }
                        withUnsafeBytes(of: &hy) { out.append(contentsOf: $0) }
                        withUnsafeBytes(of: &hz) { out.append(contentsOf: $0) }
                    } else {
                        for comp in [p.x, p.y, p.z] {
                            let fixed = Int32(simd_clamp(round(comp * invPosScale), -8_388_608, 8_388_607))
                            out.append(UInt8(truncatingIfNeeded: fixed))
                            out.append(UInt8(truncatingIfNeeded: fixed >> 8))
                            out.append(UInt8(truncatingIfNeeded: fixed >> 16))
                        }
                    }
                } else {
                    out.append(ptr.advanced(by: posOff + origIdx * posBytesPer), count: posBytesPer)
                }
            }
            // 2. Alphas
            for origIdx in keptIndices { out.append(ptr[alphaOff + origIdx]) }
            // 3. Colors
            for origIdx in keptIndices { out.append(ptr.advanced(by: colorOff + origIdx * 3), count: 3) }
            // 4. Scales
            for origIdx in keptIndices { out.append(ptr.advanced(by: scaleOff + origIdx * 3), count: 3) }
            // 5. Rotations
            for origIdx in keptIndices {
                if !hasRot {
                    out.append(ptr.advanced(by: rotOff + origIdx * rotBytesPer), count: rotBytesPer)
                } else {
                    // Decode RUB quaternion (x, y, z, w)
                    var qXYZW: SIMD4<Float>
                    if usesSmallestThree {
                        let rBase = rotOff + origIdx * 4
                        var comp = SIMD4<Float>(0, 0, 0, 0)
                        let iLargest = Int((ptr[rBase + 3] >> 6) & 3)
                        var compMask: UInt32 = UInt32(ptr[rBase + 0])
                            | (UInt32(ptr[rBase + 1]) << 8)
                            | (UInt32(ptr[rBase + 2]) << 16)
                            | (UInt32(ptr[rBase + 3]) << 24)
                        var sumSq: Float = 0
                        for k in (0...3).reversed() where k != iLargest {
                            let mag = compMask & 511
                            let neg = (compMask >> 9) & 1
                            compMask >>= 10
                            var val = sqrt1_2 * Float(mag) / 511.0
                            if neg == 1 { val = -val }
                            comp[k] = val
                            sumSq += val * val
                        }
                        comp[iLargest] = sqrt(max(0, 1.0 - sumSq))
                        qXYZW = comp
                    } else {
                        let rBase = rotOff + origIdx * 3
                        let qx = Float(ptr[rBase + 0]) / 127.5 - 1.0
                        let qy = Float(ptr[rBase + 1]) / 127.5 - 1.0
                        let qz = Float(ptr[rBase + 2]) / 127.5 - 1.0
                        let qw = sqrt(max(0, 1.0 - (qx * qx + qy * qy + qz * qz)))
                        qXYZW = SIMD4<Float>(qx, qy, qz, qw)
                    }
                    let qWXYZ = SIMD4<Float>(qXYZW.w, qXYZW.x, qXYZW.y, qXYZW.z)
                    var qOutWXYZ = quatMulWXYZ(qDeltaNative, qWXYZ)
                    let qLen = simd_length(qOutWXYZ)
                    if qLen > 1e-8 { qOutWXYZ /= qLen }
                    var qOutXYZW = SIMD4<Float>(qOutWXYZ.y, qOutWXYZ.z, qOutWXYZ.w, qOutWXYZ.x)

                    if usesSmallestThree {
                        var iLargest = 0
                        for k in 1..<4 where abs(qOutXYZW[k]) > abs(qOutXYZW[iLargest]) { iLargest = k }
                        if qOutXYZW[iLargest] < 0 { qOutXYZW = -qOutXYZW }
                        var packed: UInt32 = UInt32(iLargest) << 30
                        var shift: UInt32 = 20
                        for k in 0..<4 where k != iLargest {
                            let val = qOutXYZW[k]
                            let neg: UInt32 = val < 0 ? 1 : 0
                            let mag = UInt32(simd_clamp(round(abs(val) / sqrt1_2 * 511.0), 0, 511))
                            packed |= ((neg << 9) | mag) << shift
                            if shift >= 10 { shift -= 10 }
                        }
                        var pLE = packed.littleEndian
                        withUnsafeBytes(of: &pLE) { out.append(contentsOf: $0) }
                    } else {
                        if qOutXYZW.w < 0 { qOutXYZW = -qOutXYZW }
                        let enc: (Float) -> UInt8 = { v in UInt8(simd_clamp(round((v + 1.0) * 127.5), 0, 255)) }
                        out.append(contentsOf: [enc(qOutXYZW.x), enc(qOutXYZW.y), enc(qOutXYZW.z)])
                    }
                }
            }
            // 6. SH coefficients (with exact SH1 band rotation in RUB space when rotating)
            if shCoeffsPer > 0 {
                if hasRot && shDegree >= 1 && shCoeffsPer >= 9 {
                    let sh1Rot = sh1RotationMatrix(nativeRotation: rDeltaNative)
                    var shScratch = [UInt8](repeating: 0, count: shCoeffsPer)
                    let encSH: (Float) -> UInt8 = { v in UInt8(simd_clamp(round(v * 128.0 + 128.0), 0, 255)) }
                    for origIdx in keptIndices {
                        let srcOff = shOff + origIdx * shCoeffsPer
                        shScratch.withUnsafeMutableBufferPointer { dst in
                            guard let dstBase = dst.baseAddress else { return }
                            memcpy(dstBase, ptr.advanced(by: srcOff), shCoeffsPer)
                            for ch in 0..<3 {
                                let c0 = (Float(ptr[srcOff + 0 * 3 + ch]) - 128.0) / 128.0
                                let c1 = (Float(ptr[srcOff + 1 * 3 + ch]) - 128.0) / 128.0
                                let c2 = (Float(ptr[srcOff + 2 * 3 + ch]) - 128.0) / 128.0
                                let rotC = sh1Rot * SIMD3<Float>(c0, c1, c2)
                                dstBase[0 * 3 + ch] = encSH(rotC.x)
                                dstBase[1 * 3 + ch] = encSH(rotC.y)
                                dstBase[2 * 3 + ch] = encSH(rotC.z)
                            }
                        }
                        out.append(contentsOf: shScratch)
                    }
                } else {
                    for origIdx in keptIndices {
                        out.append(ptr.advanced(by: shOff + origIdx * shCoeffsPer), count: shCoeffsPer)
                    }
                }
            }
            return (out, numPoints, outCount)
        }

        let finalPayload = wasGzipped ? try gzip(result.0) : result.0
        try writeAtomically(finalPayload, to: destinationURL)
        return Result(outputURL: destinationURL, inputCount: result.1, outputCount: result.2)
    }

    @inline(__always)
    private static func readFixed24(_ ptr: UnsafePointer<UInt8>, offset off: Int, scale: Float) -> Float {
        var fixed: Int32 = Int32(ptr[off]) | (Int32(ptr[off + 1]) << 8) | (Int32(ptr[off + 2]) << 16)
        if (fixed & 0x800000) != 0 { fixed |= Int32(bitPattern: 0xFF000000) }
        return Float(fixed) * scale
    }

    private static func gunzip(_ compressed: Data, sourceURL: URL) throws -> Data {
        var stream = z_stream()
        guard inflateInit2_(&stream, 15 + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw SplatExportError.unreadableSource(sourceURL)
        }
        defer { inflateEnd(&stream) }
        let chunkSize = max(65_536, compressed.count * 2)
        var output = Data(capacity: compressed.count * 3)
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        try compressed.withUnsafeBytes { rawIn in
            guard let inPtr = rawIn.baseAddress?.assumingMemoryBound(to: Bytef.self) else {
                throw SplatExportError.unreadableSource(sourceURL)
            }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inPtr)
            stream.avail_in = uInt(compressed.count)
            while true {
                let status: Int32 = buffer.withUnsafeMutableBufferPointer { outBuf in
                    stream.next_out = outBuf.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 { output.append(buffer, count: produced) }
                if status == Z_STREAM_END { break }
                if status != Z_OK && status != Z_BUF_ERROR { throw SplatExportError.unreadableSource(sourceURL) }
                if stream.avail_in == 0 && produced == 0 { break }
            }
        }
        return output
    }

    private static func gzip(_ raw: Data) throws -> Data {
        var stream = z_stream()
        guard deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY,
                            ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw SplatExportError.writeFailed("deflateInit2 failed")
        }
        defer { deflateEnd(&stream) }
        let chunkSize = 131_072
        var output = Data(capacity: raw.count / 2)
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        try raw.withUnsafeBytes { rawIn in
            guard let inPtr = rawIn.baseAddress?.assumingMemoryBound(to: Bytef.self) else {
                throw SplatExportError.writeFailed("empty buffer")
            }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inPtr)
            stream.avail_in = uInt(raw.count)
            while true {
                let status: Int32 = buffer.withUnsafeMutableBufferPointer { outBuf in
                    stream.next_out = outBuf.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return deflate(&stream, Z_FINISH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 { output.append(buffer, count: produced) }
                if status == Z_STREAM_END { break }
                if status != Z_OK && status != Z_BUF_ERROR {
                    throw SplatExportError.writeFailed("deflate error \(status)")
                }
            }
        }
        return output
    }
}
