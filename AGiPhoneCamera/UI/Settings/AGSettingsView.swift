import SwiftUI

public struct AGSettingsView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var settings: AGSettingsStore
    @EnvironmentObject private var camera: AGCameraEngine
    @Environment(\.dismiss) private var dismiss

    public init() {}

    public var body: some View {
        NavigationStack {
            List {
                Section("iPhone 18 Pro Max Styles 3 (Apple Photos)") {
                    Toggle("Auto-Unlock Styles 3 on Save", isOn: $settings.autoUnlockStyles3OnSave)
                        .tint(AGTheme.amber)
                        .onChange(of: settings.autoUnlockStyles3OnSave) { _, _ in settings.save() }
                    if let last = appState.lastStyles3Status {
                        LabeledContent("Last Status", value: last)
                    }
                    Text("Keeps Apple's REAL native HEIC + HDR gain map + skin/face mattes and patches via StylePortCore (MITNC-1.0, nathanatgit/Shalielie) so iOS 27 Photos opens Soft Skin, Glow, Film & Grain! Originals stay backed up.")
                        .font(.caption2).foregroundStyle(.secondary)
                }

                Section("Startup, Reset & Modular Toggles (OFF = 0 GPU Load)") {
                    Toggle("Remember Settings Next Launch", isOn: $settings.persistSettingsAcrossLaunches)
                        .tint(AGTheme.amber)
                        .onChange(of: settings.persistSettingsAcrossLaunches) { _, _ in settings.save() }
                    Toggle("GCam Dual Exposure Sliders", isOn: $settings.overlays.showDualExposureSliders)
                        .tint(AGTheme.amber)
                    Toggle("Live Histogram (CPU Scan)", isOn: $settings.overlays.showHistogram)
                        .tint(AGTheme.amber)
                    Toggle("Gyro Horizon Level", isOn: $settings.overlays.showLevel)
                        .tint(AGTheme.amber)
                    Button("Reset Filters & Styles Only") {
                        settings.resetFiltersAndStyles()
                        appState.syncSubsystemPowerStates()
                        AGHaptics.detent()
                    }
                    .foregroundStyle(AGTheme.amber)
                    Button("Reset Skin / Beauty Only") {
                        settings.resetBeauty()
                        appState.syncSubsystemPowerStates()
                        AGHaptics.detent()
                    }
                    .foregroundStyle(AGTheme.amber)
                    Button(role: .destructive) {
                        settings.resetAllToStockDefaults()
                        appState.applyHardwareSettingsToCamera()
                        appState.syncSubsystemPowerStates()
                        AGHaptics.detent()
                    } label: {
                        Text("Reset Whole Camera to Stock Default")
                    }
                }

                Section("Camera & Storage") {
                    Toggle("Preserve Untouched Originals", isOn: $settings.preserveOriginals).tint(AGTheme.amber)
                    Toggle("Haptic Detents", isOn: $settings.hapticsEnabled).tint(AGTheme.amber)
                    Toggle("Mirror Front Camera", isOn: $settings.mirrorFrontCamera)
                        .tint(AGTheme.amber)
                        .onChange(of: settings.mirrorFrontCamera) { _, val in
                            camera.setMirrorFrontCamera(val)
                        }
                    Picker("Viewfinder Framing", selection: $settings.previewFitMode) {
                        ForEach(IGPreviewFitMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Advanced Panel Position", selection: $settings.controlPanelPlacement) {
                        ForEach(IGControlPanelPlacement.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("Zero Shutter Lag Priority", isOn: $settings.useZeroShutterLag).tint(AGTheme.amber)
                    Picker("Timer", selection: $settings.timerSeconds) {
                        Text("Off").tag(0)
                        Text("3s").tag(3)
                        Text("5s").tag(5)
                        Text("10s").tag(10)
                    }
                    Picker("Grid", selection: $settings.overlays.gridMode) {
                        ForEach(AGGridMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                }

                Section("Runtime Hardware Capability Report") {
                    let r = camera.capabilityReport
                    LabeledContent("Model ID", value: r.deviceModelName)
                    LabeledContent("OS", value: r.osVersionString)
                    LabeledContent("GPU / Renderer", value: r.metalDeviceName)
                    LabeledContent("Preview Pixel Format", value: camera.activePixelFormatName)
                    LabeledContent("Thermal State", value: thermalLabel(r.thermalState))
                    LabeledContent("48MP Capture", value: r.supports48MP ? "Supported" : "Unavailable")
                    LabeledContent("Bayer RAW (DNG)", value: r.supportsBayerRAW ? "Supported" : "Unavailable")
                    LabeledContent("Apple ProRAW", value: r.supportsAppleProRAW ? "Supported" : "Unavailable")
                    LabeledContent("Live Photos", value: r.supportsLivePhotos ? "Supported" : "Unavailable")
                    LabeledContent("Depth Delivery", value: r.supportsDepthDelivery ? "Supported" : "Unavailable")
                    LabeledContent("Apple Log", value: r.supportsAppleLog ? "Supported" : "Unavailable")
                    LabeledContent("Apple Log 2", value: r.supportsAppleLog2 ? "Supported" : "Unavailable")
                    LabeledContent("ProRes", value: r.supportsProRes ? "Supported" : "Unavailable")
                }

                Section("Detected Cameras") {
                    ForEach(camera.capabilityReport.availableLenses) { lens in
                        HStack {
                            VStack(alignment: .leading) {
                                Text("\(lens.displayName) · \(AGMath.formatFocalLength(lens.focalLengthMM)) \(lens.fStopLabel)")
                                    .font(.subheadline.weight(.semibold))
                                Text(lens.isOpticalSensorCrop ? "Optical-quality sensor crop" : "Physical camera · \(lens.maxPhotoMegapixels)MP max")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if lens.supportsBayerRAW {
                                Text("RAW").font(AGTheme.readoutFont(size: 9, weight: .bold))
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(AGTheme.amber, in: Capsule())
                                    .foregroundStyle(.black)
                            }
                        }
                    }
                }

                Section("Honest Hardware & API Limitations") {
                    ForEach(camera.capabilityReport.limitations, id: \.self) { note in
                        Text("• \(note)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Front Square Center Stage Sensor") {
                    LabeledContent("Front Max Native MP", value: "\(camera.frontMaxNativeMegapixels)MP")
                    LabeledContent("Rotation Angle", value: "\(Int(camera.activeVideoRotationAngle.rounded()))°")
                    LabeledContent("Dynamic Aspect Ratio", value: camera.frontSupportsDynamicAspectRatio ? "Supported" : "Standard Crop")
                    LabeledContent("Smart Framing Monitor", value: camera.frontSupportsSmartFraming ? "Supported" : "Unavailable")
                    Toggle("Auto-Framing (Center Stage)", isOn: $settings.centerStage.smartFramingEnabled)
                        .tint(AGTheme.amber)
                        .onChange(of: settings.centerStage.smartFramingEnabled) { _, val in
                            camera.setSmartFramingEnabled(val)
                        }
                    Toggle("Full 1:1 Square Sensor Ratio", isOn: $settings.centerStage.fullSquareSensor)
                        .tint(AGTheme.amber)
                        .onChange(of: settings.centerStage.fullSquareSensor) { _, val in
                            if val {
                                settings.aspectRatio = .oneOne
                                camera.applyDynamicAspectRatio(.oneOne)
                            } else if settings.aspectRatio == .oneOne {
                                // Only switch away from 1:1 — never clobber Reset All's .fourThree!
                                settings.aspectRatio = .threeFour
                                camera.applyDynamicAspectRatio(.threeFour)
                            }
                        }
                    Toggle("Upscale Front to 24MP (Labeled)", isOn: $settings.centerStage.upscaleFrontTo24MPIfCapped)
                        .tint(AGTheme.amber)
                    Text("Uses Apple's highest exposed format (18MP native, or up to 24MP if unlocked in iOS). Upscale toggle applies Lanczos + micro-detail only when hardware caps native output below 24MP.")
                        .font(.caption2).foregroundStyle(.secondary)
                }

                Section("GCam Astrophotography") {
                    Picker("Astro Stack Duration", selection: $settings.astroMaxSeconds) {
                        Text("8s").tag(8.0)
                        Text("16s").tag(16.0)
                        Text("24s").tag(24.0)
                        Text("45s").tag(45.0)
                    }
                    LabeledContent("Tripod Stability", value: "\(Int((appState.motion.stabilityScore * 100).rounded()))%")
                }

                Section("About OPcamera") {
                    let shortVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.2.0"
                    let buildNum = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "4"
                    LabeledContent("Version", value: "\(shortVer) (Build \(buildNum))")
                    LabeledContent("Bundle ID", value: "com.mindgrind.igcam")
                    LabeledContent("Privacy", value: "100% On-Device Processing")
                    LabeledContent("StylePortCore License", value: "MITNC-1.0 (Shalielie)")
                    LabeledContent("Signing", value: "Unsigned IPA Release")
                }
            }
            .navigationTitle("Settings")
            .onDisappear {
                settings.save()
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        settings.save()
                        dismiss()
                    }
                }
            }
        }
    }

    private func thermalLabel(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious (Throttled)"
        case .critical: return "Critical (Low Res)"
        @unknown default: return "Unknown"
        }
    }
}
