import AppKit
import SimpleSKPCore
import SimpleSKPViewport
import SwiftUI

// MARK: - StatusBar

struct StatusBar: View {
    let model: DocumentModel

    var body: some View {
        HStack(spacing: 10) {
            if case .loading = model.state {
                ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 10, height: 10)
            }
            Text(model.statusText)
                .foregroundStyle(model.error != nil ? Theme.danger.swiftUI : Theme.textDim.swiftUI)
                .lineLimit(1)
                .truncationMode(.middle)
            if let warning = model.skp?.loadWarning {
                Chip(text: warning, tint: Theme.warning.swiftUI).help(warning)
            }
            Spacer(minLength: 8)
            if model.syphonOutputEnabled {
                Button {
                    model.toggleSyphonOutput()
                } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(Theme.alive.swiftUI)
                            .frame(width: 6, height: 6)
                        Text("SYPHON \(model.syphonOutputResolution.shortLabel)")
                            .foregroundStyle(Theme.alive.swiftUI)
                    }
                }
                .buttonStyle(.plain)
                .help(L("Sortie vidéo Syphon active (\(model.syphonOutputResolution.label)) — cliquer pour couper (⌥⌘Y)",
                        "Syphon video output active (\(model.syphonOutputResolution.label)) — click to stop (⌥⌘Y)"))
                Divider().frame(height: 12)
            }
            if RemoteControlServer.shared.isOSCListening {
                Text("OSC :\(String(RemoteControlServer.shared.oscInPort))")
                    .monospacedDigit()
                    .foregroundStyle(Theme.textDim.swiftUI)
                    .help(L("Serveur OSC actif (UDP :\(RemoteControlServer.shared.oscInPort)) · OSCQuery & MCP (TCP :\(RemoteControlServer.shared.httpPort))",
                            "OSC server active (UDP :\(RemoteControlServer.shared.oscInPort)) · OSCQuery & MCP (TCP :\(RemoteControlServer.shared.httpPort))"))
                Divider().frame(height: 12)
            }
            if model.isReady {
                StatusBarFPSBadge()
                Divider().frame(height: 12)
            }
            if let seconds = model.loadSeconds {
                Text(Format.seconds(seconds))
                    .monospacedDigit()
                Divider().frame(height: 12)
            }
            Button { HelpWindowController.shared.show() } label: { Text(L("? aide", "? help")) }
                .buttonStyle(.plain).help(L("Aide SimpleSKP (⌘?)", "SimpleSKP Help (⌘?)"))
                .accessibilityLabel(L("Aide SimpleSKP", "SimpleSKP Help"))
            Button { ShortcutsWindowController.shared.show() } label: { Text(L("⌘/ raccourcis", "⌘/ shortcuts")) }
                .buttonStyle(.plain).help(L("Raccourcis clavier (⌘/)", "Keyboard Shortcuts (⌘/)"))
                .accessibilityLabel(L("Raccourcis clavier", "Keyboard Shortcuts"))
            Button { AboutWindowController.shared.show() } label: {
                Text(AppVersion.current.shortLabel)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textDim.swiftUI)
            }
            .buttonStyle(.plain).help(L("À propos de SimpleSKP", "About SimpleSKP"))
            .accessibilityLabel(L("À propos de SimpleSKP", "About SimpleSKP"))
            if let release = AppDelegate.updater?.availableRelease {
                Button { UpdateWindowController.shared.show() } label: {
                    Text(L("↑ MAJ v\(release.version)", "↑ Update v\(release.version)"))
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(Theme.background.swiftUI)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Theme.accent.swiftUI))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("Mise à jour disponible v\(release.version)", "Update available v\(release.version)"))
            }
        }
        .font(.system(size: 10.5, design: .monospaced))
        .monospacedDigit()
        .foregroundStyle(Theme.textFaint.swiftUI)
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(Theme.panel.swiftUI)
        .overlay(alignment: .top) { Rectangle().fill(Theme.separator.swiftUI).frame(height: 1) }
    }
}

/// Isolated leaf view for the Art-Net status pill so DMX packet counts never invalidate `TopBar`.
struct ArtNetTopBarBadge: View {
    let model: DocumentModel

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(model.isArtNetActive ? Theme.alive.swiftUI : Color.orange.opacity(0.85))
                .frame(width: 5.5, height: 5.5)
            Text("Art-Net")
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(model.isArtNetActive ? Theme.alive.swiftUI : Theme.textDim.swiftUI)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 4.5).fill(Color.white.opacity(0.04)))
        .help(L("Art-Net UDP 6454 en écoute (\(model.artNetPacketCount) paquets reçus)",
                "Art-Net UDP 6454 listening (\(model.artNetPacketCount) packets received)"))
    }
}

/// Isolated leaf view displaying the rolling 1-second FPS count in the status bar; clicking opens the Frame Profiler (`⌥⌘M`).
/// Event-driven via `FrameProfiler.frameRecordedNotification` with a one-shot decay task so idle windows consume 0 % CPU (`G42`).
struct StatusBarFPSBadge: View {
    @State private var fps: Int = FrameProfiler.shared.framesInLastSecond()
    @State private var decayTask: Task<Void, Never>?

    var body: some View {
        Button {
            FrameProfilerWindowController.shared.toggle()
        } label: {
            Text("\(fps) fps")
                .font(.system(size: 10.5, weight: fps > 0 ? .semibold : .regular, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(fps > 0 ? Theme.alive.swiftUI : Theme.textDim.swiftUI)
        }
        .buttonStyle(.plain)
        .help(L("Images rendues sur la dernière seconde — cliquer pour ouvrir le Profileur de frame (⌥⌘M)",
                "Frames rendered over the last second — click to open the Frame Profiler (⌥⌘M)"))
        .accessibilityLabel(L("Fréquence d'images : \(fps) images par seconde", "Frame rate: \(fps) frames per second"))
        .onReceive(NotificationCenter.default.publisher(for: FrameProfiler.frameRecordedNotification)) { _ in
            let current = FrameProfiler.shared.framesInLastSecond()
            if current != fps {
                fps = current
            }
            decayTask?.cancel()
            decayTask = Task {
                try? await Task.sleep(nanoseconds: 1_100_000_000)
                guard !Task.isCancelled else { return }
                let after = FrameProfiler.shared.framesInLastSecond()
                if after != fps {
                    fps = after
                }
            }
        }
        .onDisappear {
            decayTask?.cancel()
            decayTask = nil
        }
    }
}

// MARK: - PS4 DualShock 4 / PS5 DualSense TopBar Badge & HUD Help Card

enum DualShockUITheme {
    static func color(for layer: DualShockControlLayer) -> Color {
        switch layer {
        case .cameraOrbit:
            return Color(red: 0.96, green: 0.66, blue: 0.22)
        case .cameraFly:
            return Color(red: 0.28, green: 0.84, blue: 0.96)
        case .scenicSculpt:
            return Color(red: 0.78, green: 0.50, blue: 0.98)
        }
    }
}

struct DualShockTopBarBadge: View {
    let model: DocumentModel

    var body: some View {
        let tint = DualShockUITheme.color(for: model.dualShockLayer)
        let gearSuffix = model.dualShockSpeedGear == .normal ? "" : " \(model.dualShockSpeedGear.shortLabel)"
        let devName = model.dualShockDeviceName ?? "DualShock 4"
        let batText: String = {
            if let bat = model.dualShockBatteryLevel, bat > 0 {
                return " · \(Int((bat * 100).rounded())) %"
            }
            return ""
        }()

        HStack(spacing: 1) {
            Button {
                model.cycleDualShockLayer()
            } label: {
                HStack(spacing: 4.5) {
                    Circle()
                        .fill(model.dualShockDarkStageLED ? Color.gray : tint)
                        .frame(width: 6, height: 6)
                    Image(systemName: "gamecontroller.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(tint)
                    Text("\(model.dualShockLayer.badgeLabel)\(gearSuffix)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(tint)
                }
                .padding(.horizontal, 6.5)
                .padding(.vertical, 3.5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!model.isReady)
            .help(L(
                "\(devName)\(batText) — Couche active : \(model.dualShockLayer.displayName) · Cliquer pour basculer ORB → 6D → SCÈNE · R3 : ORB ↔ 6D · Share : Caméra ↔ Scène · Options : mémo HUD",
                "\(devName)\(batText) — Active layer: \(model.dualShockLayer.displayName) · Click to cycle ORB → 6D → STAGE · R3: ORB ↔ 6D · Share: Camera ↔ Stage · Options: HUD help"
            ))

            Menu {
                Section("\(devName)\(batText)") {
                    ForEach(DualShockControlLayer.allCases) { layer in
                        Button {
                            model.setDualShockLayer(layer)
                        } label: {
                            HStack {
                                Text("\(layer.displayName) — \(layer.ledDescription)")
                                if model.dualShockLayer == layer {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                Divider()
                Section(L("Allure (clic L3)", "Speed Gear (L3 click)")) {
                    ForEach(DualShockSpeedGear.allCases) { gear in
                        Button {
                            model.setDualShockSpeedGear(gear)
                        } label: {
                            HStack {
                                Text(gear.displayName)
                                if model.dualShockSpeedGear == gear {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                Divider()
                Button {
                    model.toggleDualShockHUDHelp()
                } label: {
                    HStack {
                        Text(L("Aide manette à l'écran (Options)", "On-Screen Controller Help (Options)"))
                        if model.showDualShockHUDHelp {
                            Image(systemName: "checkmark")
                        }
                    }
                }
                Button {
                    model.setDualShockAllowBackground(!model.dualShockAllowBackground)
                } label: {
                    HStack {
                        Text(L("Piloter en arrière-plan (Millumin / OSCScore)", "Allow Background Control (Millumin / OSCScore)"))
                        if model.dualShockAllowBackground {
                            Image(systemName: "checkmark")
                        }
                    }
                }
                Button {
                    model.setDualShockDarkStageLED(!model.dualShockDarkStageLED)
                } label: {
                    HStack {
                        Text(L("Mode Régie Noire (barre LED éteinte)", "Dark Stage Mode (Lightbar Off)"))
                        if model.dualShockDarkStageLED {
                            Image(systemName: "checkmark")
                        }
                    }
                }
                Button {
                    model.setDualShockHapticsEnabled(!model.dualShockHapticsEnabled)
                } label: {
                    HStack {
                        Text(L("Retours haptiques discrets", "Subtle Haptic Detents"))
                        if model.dualShockHapticsEnabled {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(tint)
                    .frame(width: 15, height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("Options de la manette PS4 / DualSense", "PS4 / DualSense controller options"))
            .accessibilityLabel(L("Options de la manette PS4 / DualSense", "PS4 / DualSense controller options"))
        }
        .padding(1)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(tint.opacity(0.12))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(tint.opacity(0.38), lineWidth: 1))
        )
    }
}

struct DualShockHUDHelpCard: View {
    let model: DocumentModel

    var body: some View {
        let layer = model.dualShockLayer
        let tint = DualShockUITheme.color(for: layer)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "gamecontroller.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
                Text(model.dualShockDeviceName ?? L("Manette PS4 / DualSense", "PS4 / DualSense Controller"))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Theme.text.swiftUI)
                    .lineLimit(1)
                Spacer()
                Text(model.dualShockSpeedGear.shortLabel)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(tint.opacity(0.16)))
                Button {
                    model.toggleDualShockHUDHelp()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.textDim.swiftUI)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help(L("Masquer la fiche manette (Options)", "Hide controller card (Options)"))
                .accessibilityLabel(L("Masquer la fiche manette", "Hide controller card"))
            }

            HStack(spacing: 4) {
                ForEach(DualShockControlLayer.allCases) { item in
                    let itemTint = DualShockUITheme.color(for: item)
                    let selected = (item == layer)
                    Button {
                        model.setDualShockLayer(item)
                    } label: {
                        HStack(spacing: 4) {
                            Circle().fill(itemTint).frame(width: 5.5, height: 5.5)
                            Text(item.shortTitle)
                                .font(.system(size: 10, weight: selected ? .bold : .medium))
                                .foregroundStyle(selected ? Theme.text.swiftUI : Theme.textDim.swiftUI)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(selected ? itemTint.opacity(0.22) : Color.white.opacity(0.04))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5)
                                        .strokeBorder(selected ? itemTint.opacity(0.55) : Color.clear, lineWidth: 1)
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            Rectangle().fill(Theme.separator.swiftUI).frame(height: 1)

            VStack(alignment: .leading, spacing: 4.5) {
                ForEach(rows(for: layer), id: \.0) { key, desc in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(key)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(tint)
                            .frame(width: 96, alignment: .leading)
                        Text(desc)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.textDim.swiftUI)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 344, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Theme.panel.swiftUI.opacity(0.95))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(tint.opacity(0.45), lineWidth: 1))
        )
        .shadow(color: .black.opacity(0.42), radius: 12, y: 4)
    }

    private func rows(for layer: DualShockControlLayer) -> [(String, String)] {
        switch layer {
        case .cameraOrbit:
            return [
                (L("Stick gauche", "Left stick"), L("DJI Spotlight : Altitude ↕ · Pan cible ↔", "DJI Spotlight: Altitude ↕ · Target pan ↔")),
                (L("Stick droit", "Right stick"), L("DJI Spotlight : Approche ↕ · Orbite ↔", "DJI Spotlight: Zoom ↕ · Orbit ↔")),
                ("L2 / R2", L("Nacelle verticale Z du point cible (bas / haut)", "Target Z gimbal height (down / up)")),
                (L("Pavé tactile", "Touchpad"), L("1 doigt : Pan/Tilt VP (ou orbite) · 2 doigts ↕ : Master", "1 finger: VP Pan/Tilt (or orbit) · 2 fingers ↕: Master")),
                ("PS + Gyro", L("Visée orbitale portée (maintenir PS)", "Handheld orbital aim (hold PS)")),
                ("✕ · ○ · □ · △", L("Vue Z · Étendu ⇧Z · Style · Frustums 3D", "Reset Z · Extents ⇧Z · Style · 3D Frustums")),
                ("L1/R1 · Croix", L("Scènes / cues · ←/→ VP · ↑/↓ Focale mm", "Scenes / cues · ←/→ VP · ↑/↓ Focal mm")),
                ("L3 · R3 · Share", L("Cine/Normal/Sport · ORB↔6D · Scène", "Cine/Normal/Sport · ORB↔6D · Stage")),
            ]
        case .cameraFly:
            return [
                (L("Stick gauche", "Left stick"), L("DJI Mode 2 : Gaz/Altitude Z ↕ · Lacet/Cap ↔", "DJI Mode 2: Altitude Z ↕ · Yaw ↔")),
                (L("Stick droit", "Right stick"), L("DJI Mode 2 : Avancer à plat ↕ · Glisser ↔", "DJI Mode 2: Level Forward ↕ · Strafe ↔")),
                ("L2 / R2", L("Molette Nacelle DJI (piquer L2 / relever R2)", "DJI Gimbal Pitch (tilt down L2 / up R2)")),
                (L("Pavé tactile", "Touchpad"), L("1 doigt : Pan/Tilt VP (ou regard) · 2 doigts ↕ : Master", "1 finger: VP Pan/Tilt (or look) · 2 fingers ↕: Master")),
                ("PS + Gyro", L("Visée caméra portée (maintenir PS)", "Handheld camera aim (hold PS)")),
                ("✕ · ○ · □ · △", L("Vue Z · Étendu ⇧Z · Style · Frustums 3D", "Reset Z · Extents ⇧Z · Style · 3D Frustums")),
                ("L1/R1 · Croix", L("Scènes / cues · ←/→ VP · ↑/↓ Focale mm", "Scenes / cues · ←/→ VP · ↑/↓ Focal mm")),
                ("L3 · R3 · Share", L("Cine/Normal/Sport · ORB↔6D · Scène", "Cine/Normal/Sport · ORB↔6D · Stage")),
            ]
        case .scenicSculpt:
            return [
                (L("Stick gauche", "Left stick"), L("Déplacer VP / Lumière (X Jardin/Cour, Y Face/Fond)", "Move VP / Light (X Left/Right, Y Front/Upstage)")),
                ("L2 / R2", L("Hauteur d'accroche Z (sol ↔ grill)", "Rigging height Z (floor ↔ grid)")),
                (L("Stick droit", "Right stick"), L("Lens Shift (H, V) ou Pan / Tilt lumière", "Lens Shift (H, V) or light Pan / Tilt")),
                (L("Pavé tactile", "Touchpad"), L("1 doigt : Pan/Tilt fin · 2 doigts ↕ : Intensité · Clic : Mires", "1 finger: fine Pan/Tilt · 2 fingers ↕: Intensity · Click: Mute")),
                ("PS + Gyro", L("Visée Pan/Tilt du VP (maintenir PS)", "Handheld VP Pan/Tilt aim (hold PS)")),
                ("✕ · □ · △ · ○", L("Douche 90° · On/Off · Symétrie X=0 · Vue VP", "Down 90° · On/Off · Mirror X=0 · Look VP")),
                ("Croix ← / →", L("Projecteur précédent / suivant (↑/↓ Focale)", "Previous / next projector (↑/↓ Focal)")),
                ("Share · R3", L("Retour caméra (tap ou relâcher maintien)", "Return to camera (tap or release hold)")),
            ]
        }
    }
}
