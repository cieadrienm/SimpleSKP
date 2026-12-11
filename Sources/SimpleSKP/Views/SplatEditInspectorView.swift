import AppKit
import simd
import SimpleSKPCore
import SwiftUI

/// Docked right-side inspector panel for live 120 Hz 3D Gaussian Splat / Point Cloud
/// cropping (Sphere or Axis-Aligned Box), rotation (RX/RY/RZ + ±90° + Auto-Horizon PCA),
/// and lossless export back to the original file format (.ply, .splat, .spz).
struct SplatEditInspectorView: View {
    static let panelWidth: CGFloat = 316

    @Bindable var model: DocumentModel

    private var edit: SplatEditState { model.splatEditState }

    private var boundsSpan: SIMD3<Float> {
        guard let skp = model.skp else { return SIMD3<Float>(20, 20, 20) }
        return simd_max(skp.boundsMax - skp.boundsMin, SIMD3<Float>(repeating: 1.0))
    }

    private var boundsCenter: SIMD3<Float> {
        guard let skp = model.skp else { return .zero }
        return (skp.boundsMin + skp.boundsMax) * 0.5
    }

    private var maxExtent: Float {
        max(1.0, simd_length(boundsSpan))
    }

    private var totalSplats: Int {
        model.skp?.splatCloud?.count ?? 0
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 12) {
                    cropSection
                    Divider().overlay(Theme.separator.swiftUI)
                    rotationSection
                    Divider().overlay(Theme.separator.swiftUI)
                    exportSection
                }
                .padding(12)
                .frame(width: Self.panelWidth, alignment: .leading)
            }
        }
        .frame(width: Self.panelWidth)
        .background(Theme.panel.swiftUI)
        .clipped()
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "crop.rotate")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.accent.swiftUI)
            Text(L("Recadrer & Orienter", "Crop & Orient"))
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(Theme.text.swiftUI)
            Spacer(minLength: 4)
            Button {
                model.resetSplatEdit()
            } label: {
                Text(L("Réinitialiser", "Reset"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(edit.hasAnyEdit ? Theme.text.swiftUI : Theme.textDim.swiftUI)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .disabled(!edit.hasAnyEdit)

            Button {
                model.showSplatEditor = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Theme.textDim.swiftUI)
                    .frame(width: 18, height: 18)
                    .background(RoundedRectangle(cornerRadius: 3.5).fill(Color.white.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .help(L("Fermer", "Close"))
            .accessibilityLabel(L("Fermer l'éditeur de splats", "Close splat editor"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Theme.header.swiftUI)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.separator.swiftUI).frame(height: 1)
        }
    }

    // MARK: - Crop Section

    private var cropSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(L("VOLUME DE RECADRAGE", "CROP VOLUME"), icon: "cube.transparent")

            Picker("", selection: Binding<SplatCropShape>(
                get: { edit.cropShape },
                set: { newShape in
                    var next = edit
                    next.cropShape = newShape
                    model.applySplatEdit(next)
                }
            )) {
                Text(L("Aucun", "None")).tag(SplatCropShape.none)
                Text(L("Sphère", "Sphere")).tag(SplatCropShape.sphere)
                Text(L("Boîte", "Box")).tag(SplatCropShape.box)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if edit.cropShape != .none {
                HStack(spacing: 12) {
                    Toggle(L("Afficher le volume", "Show gizmo"), isOn: Binding(
                        get: { edit.showCropGizmo },
                        set: { v in var n = edit; n.showCropGizmo = v; model.applySplatEdit(n) }
                    ))
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.text.swiftUI)

                    Spacer()

                    Toggle(L("Inverser", "Invert"), isOn: Binding(
                        get: { edit.cropInverted },
                        set: { v in var n = edit; n.cropInverted = v; model.applySplatEdit(n) }
                    ))
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.text.swiftUI)
                }

                // Center X, Y, Z
                let halfRange = maxExtent * 0.85
                subLabel(L("Centre (m)", "Center (m)"))
                sliderRow(label: "X", value: Binding(
                    get: { edit.cropCenter.x },
                    set: { v in var n = edit; n.cropCenter.x = v; model.applySplatEdit(n) }
                ), range: (boundsCenter.x - halfRange)...(boundsCenter.x + halfRange), unit: "m")
                sliderRow(label: "Y", value: Binding(
                    get: { edit.cropCenter.y },
                    set: { v in var n = edit; n.cropCenter.y = v; model.applySplatEdit(n) }
                ), range: (boundsCenter.y - halfRange)...(boundsCenter.y + halfRange), unit: "m")
                sliderRow(label: "Z", value: Binding(
                    get: { edit.cropCenter.z },
                    set: { v in var n = edit; n.cropCenter.z = v; model.applySplatEdit(n) }
                ), range: (boundsCenter.z - halfRange)...(boundsCenter.z + halfRange), unit: "m")

                if edit.cropShape == .sphere {
                    subLabel(L("Rayon (m)", "Radius (m)"))
                    sliderRow(label: "R", value: Binding(
                        get: { edit.cropRadius },
                        set: { v in var n = edit; n.cropRadius = max(0.05, v); model.applySplatEdit(n) }
                    ), range: 0.1...(maxExtent * 1.15), unit: "m")
                } else if edit.cropShape == .box {
                    subLabel(L("Taille — L × P × H (m)", "Size — W × D × H (m)"))
                    sliderRow(label: "L", value: Binding(
                        get: { edit.cropBoxSize.x },
                        set: { v in var n = edit; n.cropBoxSize.x = max(0.05, v); model.applySplatEdit(n) }
                    ), range: 0.1...(maxExtent * 1.5), unit: "m")
                    sliderRow(label: "P", value: Binding(
                        get: { edit.cropBoxSize.y },
                        set: { v in var n = edit; n.cropBoxSize.y = max(0.05, v); model.applySplatEdit(n) }
                    ), range: 0.1...(maxExtent * 1.5), unit: "m")
                    sliderRow(label: "H", value: Binding(
                        get: { edit.cropBoxSize.z },
                        set: { v in var n = edit; n.cropBoxSize.z = max(0.05, v); model.applySplatEdit(n) }
                    ), range: 0.1...(maxExtent * 1.5), unit: "m")
                }

                // Live kept splat count badge
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.accent.swiftUI)
                    let pct = totalSplats > 0 ? Int(round(Double(model.splatEstimatedKeptCount) / Double(totalSplats) * 100.0)) : 0
                    Text(L("Conservés : ~\(model.splatEstimatedKeptCount.formatted()) / \(totalSplats.formatted()) (\(pct) %)",
                           "Kept: ~\(model.splatEstimatedKeptCount.formatted()) / \(totalSplats.formatted()) (\(pct)%)"))
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(Theme.textDim.swiftUI)
                }
                .padding(.top, 2)
            }
        }
    }

    // MARK: - Rotation Section

    private var rotationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle(L("ORIENTATION / ROTATION", "ORIENTATION / ROTATION"), icon: "rotate.3d")
                Spacer()
                Button {
                    model.autoLevelSplatHorizon()
                } label: {
                    Label(L("Auto-horizon", "Auto-Level"), systemImage: "level")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Theme.accent.swiftUI)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Theme.accent.swiftUI.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .help(L("Aligner automatiquement le plan du sol à l’horizontale (PCA)", "Automatically level ground plane to horizontal (PCA)"))
            }

            rotationRow(label: "RX", axis: 0, value: Binding(
                get: { edit.rotationDegrees.x },
                set: { v in var n = edit; n.rotationDegrees.x = v; model.applySplatEdit(n) }
            ))
            rotationRow(label: "RY", axis: 1, value: Binding(
                get: { edit.rotationDegrees.y },
                set: { v in var n = edit; n.rotationDegrees.y = v; model.applySplatEdit(n) }
            ))
            rotationRow(label: "RZ", axis: 2, value: Binding(
                get: { edit.rotationDegrees.z },
                set: { v in var n = edit; n.rotationDegrees.z = v; model.applySplatEdit(n) }
            ))
        }
    }

    private func rotationRow(label: String, axis: Int, value: Binding<Float>) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: 6) {
                Text(label)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.textDim.swiftUI)
                    .frame(width: 22, alignment: .leading)
                Slider(value: Binding(
                    get: { Double(value.wrappedValue) },
                    set: { value.wrappedValue = Float($0) }
                ), in: -180...180)
                .controlSize(.mini)
                Text(String(format: "%+.1f°", value.wrappedValue))
                    .font(.system(size: 10.5, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(Theme.text.swiftUI)
                    .frame(width: 48, alignment: .trailing)
                Button("-90") { model.nudgeSplatRotation(axis: axis, deltaDegrees: -90) }
                    .buttonStyle(.plain)
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(Theme.textDim.swiftUI)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.07)))
                    .help(L("Tourner \(label) de −90°", "Rotate \(label) by −90°"))
                    .accessibilityLabel(L("Tourner \(label) de moins 90 degrés", "Rotate \(label) minus 90 degrees"))
                Button("+90") { model.nudgeSplatRotation(axis: axis, deltaDegrees: 90) }
                    .buttonStyle(.plain)
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(Theme.textDim.swiftUI)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.07)))
                    .help(L("Tourner \(label) de +90°", "Rotate \(label) by +90°"))
                    .accessibilityLabel(L("Tourner \(label) de plus 90 degrés", "Rotate \(label) plus 90 degrees"))
            }
        }
    }

    // MARK: - Export / Save Section

    private var exportSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            let ext = model.skp?.fileInfo.url.pathExtension.uppercased() ?? "PLY"
            sectionTitle(L("SAUVEGARDE (.\(ext))", "SAVE (.\(ext))"), icon: "square.and.arrow.down")

            if model.canExportSplatOriginalFormat {
                Button {
                    model.exportSplatSaveAs()
                } label: {
                    HStack(spacing: 6) {
                        if model.isExportingSplat {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "square.and.arrow.down")
                        }
                        Text(L("Enregistrer sous…", "Save As…"))
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.accent.swiftUI))
                    .foregroundStyle(Color.black)
                }
                .buttonStyle(.plain)
                .disabled(model.isExportingSplat || !edit.hasAnyEdit)

                Button {
                    model.exportSplatOverwriteOriginal()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                        Text(L("Écraser le fichier d’origine…", "Overwrite Original File…"))
                            .font(.system(size: 11, weight: .medium))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.07)))
                    .foregroundStyle(Theme.text.swiftUI)
                }
                .buttonStyle(.plain)
                .disabled(model.isExportingSplat || !edit.hasAnyEdit)

                if let msg = model.splatExportStatusMessage {
                    Text(msg)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.alive.swiftUI)
                        .lineLimit(2)
                }
            } else {
                Text(L("Sauvegarde disponible pour les fichiers .ply, .splat et .spz.",
                       "Saving is available for .ply, .splat, and .spz files."))
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textDim.swiftUI)
            }
        }
    }

    // MARK: - Small UI Helpers

    private func sectionTitle(_ title: String, icon: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.textDim.swiftUI)
            Text(title)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Theme.textDim.swiftUI)
                .tracking(0.5)
        }
    }

    private func subLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(Theme.textDim.swiftUI)
            .padding(.top, 2)
    }

    private func sliderRow(label: String, value: Binding<Float>, range: ClosedRange<Float>, unit: String) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.textDim.swiftUI)
                .frame(width: 14, alignment: .leading)
            Slider(value: Binding(
                get: { Double(simd_clamp(value.wrappedValue, range.lowerBound, range.upperBound)) },
                set: { value.wrappedValue = Float($0) }
            ), in: Double(range.lowerBound)...Double(range.upperBound))
            .controlSize(.mini)
            Text(String(format: "%.1f %@", value.wrappedValue, unit))
                .font(.system(size: 10.5, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(Theme.text.swiftUI)
                .frame(width: 56, alignment: .trailing)
        }
    }
}
