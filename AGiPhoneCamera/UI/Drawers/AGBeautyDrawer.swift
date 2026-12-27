import SwiftUI

public struct AGBeautyDrawer: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var settings: AGSettingsStore

    public init() {}

    public var body: some View {
        VStack(spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(settings.renderConfig.beauty.retouchPreset == .appleSoftSkin
                         ? "APPLE SOFT SKIN"
                         : (settings.renderConfig.beauty.retouchPreset == .gcam ? "GCAM-STYLE BEAUTY" : "AG LIVE BEAUTY"))
                        .font(AGTheme.readoutFont(size: 12, weight: .bold))
                        .foregroundStyle(AGTheme.amber)
                        .tracking(1.2)
                    Text(settings.renderConfig.beauty.retouchPreset == .appleSoftSkin
                         ? (settings.livePhotoEnabled
                            ? "Turn off Live Photo to use Apple's native Soft Skin"
                            : "Apple Photos · Native Soft Skin after capture")
                         : (settings.renderConfig.beauty.retouchPreset == .gcam
                            ? "Original OPcamera processing · Skin mask + pore detail"
                            : "On-device · Eyes, brows, lips & hair protected"))
                        .font(.system(size: 10))
                        .foregroundStyle(AGTheme.muted)
                }
                Spacer()
                // Hold Before / After compare button
                Text("COMPARE")
                    .font(AGTheme.readoutFont(size: 10, weight: .bold))
                    .foregroundStyle(appState.isBeforeAfterComparing ? .black : AGTheme.bone)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(appState.isBeforeAfterComparing ? AGTheme.amber : AGTheme.surfaceElevated, in: Capsule())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { _ in appState.isBeforeAfterComparing = true }
                            .onEnded { _ in appState.isBeforeAfterComparing = false }
                    )
                    .disabled(settings.renderConfig.beauty.retouchPreset == .appleSoftSkin)

                Button {
                    appState.activeDrawer = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(AGTheme.muted)
                }
            }

            // Independent switch for the original OPcamera GCam-inspired skin look.
            Toggle(isOn: Binding(
                get: {
                    settings.renderConfig.beauty.retouchPreset == .gcam &&
                    settings.renderConfig.beauty.isEnabled
                },
                set: { enabled in
                    settings.applyFaceRetouchPreset(enabled ? .gcam : .off)
                    appState.syncSubsystemPowerStates()
                }
            )) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("GCam-style Skin & Processing")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AGTheme.bone)
                    Text("Original OPcamera effect · Live preview + saved stills")
                        .font(.system(size: 10))
                        .foregroundStyle(AGTheme.muted)
                }
            }
            .tint(AGTheme.amber)

            // Retouch choices: custom processing or native Apple Photos Soft Skin.
            HStack(spacing: 8) {
                Text("Retouch")
                    .font(AGTheme.readoutFont(size: 11, weight: .bold))
                    .foregroundStyle(AGTheme.muted)
                ForEach(AGFaceRetouchPreset.allCases.filter { $0 != .gcam }) { preset in
                    let active = settings.renderConfig.beauty.retouchPreset == preset && (preset != .off || !settings.renderConfig.beauty.isEnabled)
                    Button {
                        AGHaptics.detent()
                        settings.applyFaceRetouchPreset(preset)
                        appState.syncSubsystemPowerStates()
                    } label: {
                        Text(preset.rawValue)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(active ? Color.black : AGTheme.bone)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(active ? AGTheme.amber : AGTheme.surfaceElevated, in: Capsule())
                    }
                    .disabled(preset == .appleSoftSkin && settings.livePhotoEnabled)
                }
            }

            HStack {
                Toggle(isOn: $settings.renderConfig.beauty.isEnabled) {
                    Text("Fine-Tune Skin Engine")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AGTheme.bone)
                }
                .tint(AGTheme.amber)
                .disabled(settings.renderConfig.beauty.retouchPreset == .appleSoftSkin)

                Button("Reset") {
                    settings.resetBeauty()
                    appState.syncSubsystemPowerStates()
                    appState.showToast("Skin engine off")
                    AGHaptics.softTap()
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(AGTheme.amber)
                .padding(.leading, 8)
            }

            ScrollView {
                VStack(spacing: 9) {
                    AGLabeledSlider(title: "Smoothness", value: $settings.renderConfig.beauty.skinSmoothing, range: 0...1)
                    AGLabeledSlider(title: "Skin Texture (Pore Keep)", value: $settings.renderConfig.beauty.skinTexture, range: 0...1)
                    AGLabeledSlider(title: "Detail Protection", value: $settings.renderConfig.beauty.detailRestoration, range: 0...1)
                    AGLabeledSlider(title: "Blemish Softening", value: $settings.renderConfig.beauty.blemishSoftening, range: 0...1)
                    AGLabeledSlider(title: "Redness Correction", value: $settings.renderConfig.beauty.rednessCorrection, range: 0...1)
                    AGLabeledSlider(title: "Skin Tone", value: $settings.renderConfig.beauty.skinToneBalance, range: -1...1, format: { String(format: "%+.0f", $0 * 100) })
                    AGLabeledSlider(title: "Skin Brightness", value: $settings.renderConfig.beauty.skinBrightness, range: -0.5...0.5, format: { String(format: "%+.0f", $0 * 200) })
                    AGLabeledSlider(title: "Warmth", value: $settings.renderConfig.beauty.warmth, range: -1...1, format: { String(format: "%+.0f", $0 * 100) })
                    AGLabeledSlider(title: "Natural Glow", value: $settings.renderConfig.beauty.glow, range: 0...1)
                }
                .opacity(settings.renderConfig.beauty.isEnabled ? 1.0 : 0.45)
                .disabled(!settings.renderConfig.beauty.isEnabled || settings.renderConfig.beauty.retouchPreset == .appleSoftSkin)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }
}
