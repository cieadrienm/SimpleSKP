import Foundation
import SimpleSKPCore

/// Version, build number, and build date reported by SimpleSKP (status bar, About window, `--version`).
/// Stamped into the bundle's `Info.plist` by `Scripts/bundle.sh`.
struct AppVersion: Equatable, CustomStringConvertible, Sendable {
    static let defaultVersion = "1.6.0"
    static let bundleIdentifier = "net.cieadrienm.simpleskp"

    let version: String
    let build: String?
    let buildDate: String?

    init(version: String = Self.defaultVersion, build: String? = nil, buildDate: String? = nil) {
        self.version = version
        self.build = build
        self.buildDate = buildDate ?? Self.executableModificationDateString()
    }

    init(infoDictionary info: [String: Any]?) {
        func value(_ key: String) -> String? {
            guard let s = (info?[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !s.isEmpty, !s.hasPrefix("@") else { return nil }
            return s
        }
        self.init(
            version: value("CFBundleShortVersionString") ?? Self.defaultVersion,
            build: value("CFBundleVersion"),
            buildDate: value("CFBundleBuildDate")
        )
    }

    static let current = AppVersion(infoDictionary: Bundle.main.bundleIdentifier == bundleIdentifier ? Bundle.main.infoDictionary : nil)

    static func executableModificationDateString() -> String? {
        guard let url = Bundle.main.executableURL,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let date = attrs[.modificationDate] as? Date else { return nil }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm"
        return df.string(from: date)
    }

    var description: String { build.map { "\(version) (\($0))" } ?? version }
    var shortLabel: String { "v\(description)" }
    var buildDateLabel: String {
        switch (build, buildDate) {
        case let (b?, d?): return "Build \(b) · \(d)"
        case let (nil, d?): return "Build · \(d)"
        case let (b?, nil): return "Build \(b)"
        case (nil, nil): return ""
        }
    }
    var cliLine: String {
        if let d = buildDate { return "SimpleSKP \(description) — \(d)" }
        return "SimpleSKP \(description)"
    }

    static func runIfRequested(arguments: [String] = CommandLine.arguments) {
        let flags = Set(arguments.dropFirst())
        if flags.contains("--version") || flags.contains("-v") {
            print(current.cliLine)
            exit(0)
        }
        if flags.contains("--help") || flags.contains("-h") {
            let subtitle = L(
                "Visualiseur 3D, simulateur de vidéoprojection et d'éclairage scénique (.skp, .dwg, .dxf, .dae, .obj, .fbx, .glb, .gltf, .ply, .splat, .spz, .xyz, .pts, .pcd, .sskp)",
                "3D viewer, video-projection & stage-lighting simulator (.skp, .dwg, .dxf, .dae, .obj, .fbx, .glb, .gltf, .ply, .splat, .spz, .xyz, .pts, .pcd, .sskp)"
            )
            print("""
            \(current.cliLine) — \(subtitle)

            Usage:
              SimpleSKP [file]
              SimpleSKP --version
              SimpleSKP --help
              SimpleSKP --self-test [file]
              SimpleSKP --snapshot <output.png> [file] [--view document|about|help|shortcuts|settings|lighting-sun|lighting-point] [--lang fr|en]
            """)
            exit(0)
        }
    }
}
