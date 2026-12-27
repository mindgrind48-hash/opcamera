import SwiftUI
import UniformTypeIdentifiers

public struct AGProDrawer: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var settings: AGSettingsStore
    @EnvironmentObject private var camera: AGCameraEngine

    @State private var tab: Int = 0
    @State private var isoSlider: Double = 100
    @State private var shutterLog: Double = -7.0 // log2(seconds)
    @State private var focusSlider: Double = 0.5
    @State private var wbKelvin: Double = 5500
    @State private var wbTint: Double = 0
    @State private var showFolderPicker = false

    public init() {}

    public var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("PRO CONTROLS")
                    .font(AGTheme.readoutFont(size: 12, weight: .bold))
                    .foregroundStyle(AGTheme.amber)
                    .tracking(1.2)
                Spacer()
                Button("LUTs") {
                    appState.showingLUTStudio = true
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AGTheme.bone)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .agGlassPill()

                Button {
                    appState.activeDrawer = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(AGTheme.muted)
                }
            }

            Picker("Tab", selection: $tab) {
                Text("Exp").tag(0)
                Text("Focus").tag(1)
                Text("WB").tag(2)
                Text("Engine").tag(3)
                Text("Capture").tag(4)
            }
            .pickerStyle(.segmented)

            ScrollView {
                VStack(spacing: 12) {
                    switch tab {
                    case 0: exposureSection
                    case 1: focusSection
                    case 2: whiteBalanceSection
                    case 3: pipelineSection
                    default: captureSection
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .onAppear {
            isoSlider = Double(camera.currentISO)
            shutterLog = log2(max(camera.currentShutterSeconds, 1.0 / 64000.0))
            focusSlider = Double(camera.currentLensPosition)
            wbKelvin = camera.currentWhiteBalanceKelvin
            wbTint = camera.currentWhiteBalanceTint
        }
    }

    private var exposureSection: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                ForEach(AGExposureMode.allCases) { mode in
                    let active = camera.exposureMode == mode
                    Button {
                        AGHaptics.detent()
                        camera.setExposureMode(mode)
                    } label: {
                        Text(mode.rawValue)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(active ? .black : AGTheme.bone)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(active ? AGTheme.amber : AGTheme.surfaceElevated, in: Capsule())
                    }
                }
            }

            AGLabeledSlider(
                title: "EV Bias",
                value: Binding(get: { Double(camera.exposureBias) }, set: { camera.setExposureBias(Float($0)) }),
                range: Double(camera.minExposureBias)...Double(camera.maxExposureBias),
                format: { AGMath.formatEV($0) + " EV" }
            )

            AGLabeledSlider(
                title: "ISO",
                value: $isoSlider,
                range: Double(camera.minISO)...max(Double(camera.minISO) + 100, Double(camera.maxISO)),
                format: { "\(Int($0.rounded()))" }
            )
            .onChange(of: isoSlider) { _, newVal in
                if camera.exposureMode == .manual || camera.exposureMode == .isoPriority {
                    camera.applyManualExposure(iso: Float(newVal), shutterSeconds: pow(2.0, shutterLog))
                }
            }

            AGLabeledSlider(
                title: "Shutter Speed",
                value: $shutterLog,
                range: log2(max(camera.minShutterSeconds, 1.0 / 64000.0))...log2(max(camera.maxShutterSeconds, 1.0 / 2.0)),
                format: { AGMath.formatShutterDuration(pow(2.0, $0)) }
            )
            .onChange(of: shutterLog) { _, newVal in
                if camera.exposureMode == .manual || camera.exposureMode == .shutterPriority {
                    camera.applyManualExposure(iso: Float(isoSlider), shutterSeconds: pow(2.0, newVal))
                }
            }

            HStack {
                Toggle("Zebra", isOn: $settings.overlays.showZebra).tint(AGTheme.amber)
                Toggle("Clipping", isOn: $settings.overlays.showClippingWarnings).tint(AGTheme.amber)
            }
            .font(.system(size: 12))
            .foregroundStyle(AGTheme.bone)
        }
    }

    private var focusSection: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    camera.setAutoFocus()
                    AGHaptics.softTap()
                } label: {
                    Text("Autofocus (AF)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(!camera.isManualFocusActive ? .black : AGTheme.bone)
                        .frame(maxWidth: .infinity).padding(.vertical, 7)
                        .background(!camera.isManualFocusActive ? AGTheme.amber : AGTheme.surfaceElevated, in: Capsule())
                }
                Button {
                    camera.setManualFocus(lensPosition: Float(focusSlider))
                    AGHaptics.softTap()
                } label: {
                    Text("Manual (MF)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(camera.isManualFocusActive ? .black : AGTheme.bone)
                        .frame(maxWidth: .infinity).padding(.vertical, 7)
                        .background(camera.isManualFocusActive ? AGTheme.amber : AGTheme.surfaceElevated, in: Capsule())
                }
            }

            AGLabeledSlider(title: "Focus Distance", value: $focusSlider, range: 0...1, format: {
                $0 < 0.08 ? "MACRO" : ($0 > 0.92 ? "∞" : String(format: "%.2f", $0))
            })
            .onChange(of: focusSlider) { _, newVal in
                camera.setManualFocus(lensPosition: Float(newVal))
            }

            HStack {
                Toggle("Focus Peaking", isOn: $settings.overlays.showFocusPeaking).tint(AGTheme.amber)
                Toggle("Loupe", isOn: $settings.overlays.showFocusLoupe).tint(AGTheme.amber)
            }
            .font(.system(size: 12)).foregroundStyle(AGTheme.bone)

            Button {
                appState.activeDrawer = nil
                Task { await appState.performFocusStackCapture() }
            } label: {
                Label("Run Focus Stack (\(settings.focusBracketCount) frames)", systemImage: "square.stack.3d.down.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AGTheme.bone)
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                    .background(AGTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10))
            }
            .disabled(appState.isCaptureSessionBusy)
            .opacity(appState.isCaptureSessionBusy ? 0.45 : 1.0)
        }
    }

    private var whiteBalanceSection: some View {
        VStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(AGWhiteBalancePreset.allCases) { preset in
                        let active = camera.whiteBalancePreset == preset
                        Button {
                            AGHaptics.tick()
                            wbKelvin = preset.kelvin
                            camera.setWhiteBalance(preset: preset, kelvin: preset.kelvin, tint: wbTint)
                        } label: {
                            Text(preset.rawValue)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(active ? .black : AGTheme.bone)
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(active ? AGTheme.amber : AGTheme.surfaceElevated, in: Capsule())
                        }
                    }
                }
            }

            AGLabeledSlider(title: "Temperature", value: $wbKelvin, range: 2500...10000, format: { "\(Int($0))K" })
                .onChange(of: wbKelvin) { _, k in camera.setWhiteBalance(preset: .manual, kelvin: k, tint: wbTint) }
            AGLabeledSlider(title: "Tint", value: $wbTint, range: -100...100, format: { String(format: "%+.0f", $0) })
                .onChange(of: wbTint) { _, t in camera.setWhiteBalance(preset: .manual, kelvin: wbKelvin, tint: t) }

            Button {
                camera.calibrateGreyCardWhiteBalance()
            } label: {
                Label("Grey-Card Sample WB", systemImage: "eyedropper")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AGTheme.bone)
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                    .background(AGTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private var pipelineSection: some View {
        VStack(spacing: 10) {
            AGLabeledSlider(
                title: "AG Processing Intensity",
                value: $settings.renderConfig.processingIntensity,
                range: 0...100,
                format: { "\(Int($0.rounded()))%" }
            )
            // Quick stops: 0, 10, 25, 50, 75, 100
            HStack(spacing: 5) {
                ForEach([0, 10, 25, 50, 75, 100], id: \.self) { stop in
                    Button {
                        settings.renderConfig.processingIntensity = Double(stop)
                        AGHaptics.tick()
                    } label: {
                        Text("\(stop)%")
                            .font(AGTheme.readoutFont(size: 10, weight: .semibold))
                            .foregroundStyle(Int(settings.renderConfig.processingIntensity.rounded()) == stop ? .black : AGTheme.bone)
                            .frame(maxWidth: .infinity).padding(.vertical, 5)
                            .background(Int(settings.renderConfig.processingIntensity.rounded()) == stop ? AGTheme.amber : AGTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
            Text("Scales AG's sharpening, denoising, curve & contrast pipeline (does not claim to toggle hidden Apple ISP flags).")
                .font(.system(size: 10))
                .foregroundStyle(AGTheme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack {
                Text("HDR Engine").font(.system(size: 12, weight: .medium)).foregroundStyle(AGTheme.bone)
                Spacer()
                Picker("Engine", selection: Binding(
                    get: { settings.renderConfig.resolvedHDRCaptureStrategy },
                    set: { strategy in
                        settings.renderConfig.hdrCaptureStrategy = strategy
                        settings.save()
                    }
                )) {
                    ForEach(AGHDRCaptureStrategy.allCases) { strategy in
                        Text(strategy.rawValue).tag(strategy)
                    }
                }
                .pickerStyle(.menu).tint(AGTheme.amber)
            }
            Text(settings.renderConfig.resolvedHDRCaptureStrategy.subtitle)
                .font(.system(size: 10))
                .foregroundStyle(AGTheme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack {
                Text("HDR Fusion").font(.system(size: 12, weight: .medium)).foregroundStyle(AGTheme.bone)
                Spacer()
                Picker("HDR", selection: $settings.renderConfig.hdrLevel) {
                    ForEach(AGHDRLevel.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu).tint(AGTheme.amber)
            }

            AGLabeledSlider(title: "Tone Fusion — Highlights", value: $settings.renderConfig.toneFusionRecoverHighlights, range: 0...1)
            AGLabeledSlider(title: "Tone Fusion — Shadows", value: $settings.renderConfig.toneFusionLiftShadows, range: 0...1)
            Toggle("RAW Lens Correction", isOn: $settings.renderConfig.lensCorrectionEnabled)
                .font(.system(size: 12)).foregroundStyle(AGTheme.bone).tint(AGTheme.amber)
        }
    }

    private var captureSection: some View {
        let locked = appState.isCaptureSessionBusy
        return VStack(spacing: 10) {
            HStack {
                Text("Format").font(.system(size: 12, weight: .medium)).foregroundStyle(AGTheme.bone)
                Spacer()
                Picker("Format", selection: $settings.captureFormat) {
                    ForEach(AGCaptureFormat.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.menu).tint(AGTheme.amber).disabled(locked)
            }
            HStack {
                Text("Resolution").font(.system(size: 12, weight: .medium)).foregroundStyle(AGTheme.bone)
                Spacer()
                Picker("Res", selection: $settings.resolution) {
                    ForEach(AGResolutionPreference.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).frame(width: 190).disabled(locked)
            }
            HStack {
                Text("Long Exp Mode").font(.system(size: 12, weight: .medium)).foregroundStyle(AGTheme.bone)
                Spacer()
                Picker("LE", selection: $settings.longExposureMode) {
                    ForEach(AGLongExposureMode.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.menu).tint(AGTheme.amber).disabled(locked)
            }
            AGLabeledSlider(title: "Stacked Duration", value: $settings.longExposureDurationSeconds, range: 2...30, format: { "\(Int($0))s (stack)" })
                .disabled(locked)
            HStack {
                Toggle("Live Photo", isOn: $settings.livePhotoEnabled).tint(AGTheme.amber)
                Toggle("Zero Lag", isOn: $settings.useZeroShutterLag).tint(AGTheme.amber)
            }.font(.system(size: 12)).foregroundStyle(AGTheme.bone)

            if appState.selectedMode == .video {
                let isLockedDuringRec = appState.isCaptureSessionBusy
                Divider().overlay(Color.white.opacity(0.1))
                HStack {
                    Picker("Res", selection: $settings.videoResolution) {
                        ForEach(AGVideoResolution.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(isLockedDuringRec)
                    .onChange(of: settings.videoResolution) { _, res in
                        guard !appState.isCaptureSessionBusy else { return }
                        camera.applyVideoColorProfile(settings.videoColorProfile, resolution: res, fps: settings.videoFPS, stabilizationEnabled: settings.videoStabilizationEnabled)
                    }
                    Picker("FPS", selection: $settings.videoFPS) {
                        ForEach(camera.availableVideoFPSOptions, id: \.self) { Text("\($0)fps").tag($0) }
                    }
                    .pickerStyle(.menu).tint(AGTheme.amber)
                    .disabled(isLockedDuringRec)
                    .onChange(of: settings.videoFPS) { _, fps in
                        guard !appState.isCaptureSessionBusy else { return }
                        camera.applyVideoColorProfile(settings.videoColorProfile, resolution: settings.videoResolution, fps: fps, stabilizationEnabled: settings.videoStabilizationEnabled)
                    }
                }
                if isLockedDuringRec {
                    Text("Video format controls are locked while capturing.")
                        .font(.system(size: 10))
                        .foregroundStyle(AGTheme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let warn = camera.lastVideoFormatWarning {
                    Text(warn)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AGTheme.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Picker("Codec", selection: $settings.videoCodec) {
                        ForEach(AGVideoCodec.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.menu).tint(AGTheme.amber).disabled(isLockedDuringRec)
                    Picker("Colour", selection: $settings.videoColorProfile) {
                        ForEach(AGVideoColorProfile.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.menu).tint(AGTheme.amber).disabled(isLockedDuringRec)
                }
                .onChange(of: settings.videoColorProfile) { _, p in
                    guard !appState.isCaptureSessionBusy else { return }
                    camera.applyVideoColorProfile(p, resolution: settings.videoResolution, fps: settings.videoFPS, stabilizationEnabled: settings.videoStabilizationEnabled)
                }
                Toggle("Video Stabilization", isOn: $settings.videoStabilizationEnabled)
                    .font(.system(size: 12)).foregroundStyle(AGTheme.bone).tint(AGTheme.amber)
                    .disabled(isLockedDuringRec)
                    .onChange(of: settings.videoStabilizationEnabled) { _, on in
                        camera.setVideoStabilizationEnabled(on)
                    }
                Toggle("Bake Styles & Beauty into Video", isOn: $settings.applyEffectsToVideo)
                    .font(.system(size: 12)).foregroundStyle(AGTheme.bone).tint(AGTheme.amber)
                    .disabled(isLockedDuringRec)
                if settings.applyEffectsToVideo {
                    Text("4K60/120 effects may drop frames under load; live DROP badge reports real FPS.")
                        .font(.system(size: 9))
                        .foregroundStyle(AGTheme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Toggle("External Storage Recording", isOn: $settings.recordToExternalStorage)
                    .font(.system(size: 12)).foregroundStyle(AGTheme.bone).tint(AGTheme.amber)
                    .disabled(isLockedDuringRec)
                if settings.recordToExternalStorage {
                    HStack {
                        Text(settings.externalStoragePath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "No folder chosen (temp fallback)")
                            .font(.system(size: 10))
                            .foregroundStyle(settings.externalStoragePath == nil ? AGTheme.danger : AGTheme.muted)
                            .lineLimit(1)
                        Spacer()
                        Button("Choose Folder") { showFolderPicker = true }
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(AGTheme.amber)
                            .disabled(isLockedDuringRec)
                    }
                }
            }
        }
        .fileImporter(isPresented: $showFolderPicker, allowedContentTypes: [.folder], allowsMultipleSelection: false) { res in
            if case .success(let urls) = res, let folder = urls.first {
                do {
                    try settings.setExternalStorageFolder(folder)
                    appState.showToast("External folder saved: \(folder.lastPathComponent)")
                } catch {
                    appState.showToast("Folder bookmark failed: \(error.localizedDescription)")
                }
            }
        }
    }
}
