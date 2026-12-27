import SwiftUI

public struct AGStylesDrawer: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var settings: AGSettingsStore
    @State private var showRecipeAlert = false
    @State private var recipeName = ""
    @State private var sectionTab: Int = 0 // 0 = Look & Texture, 1 = Tone & Colour, 2 = Glow & Film

    public init() {}

    public var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("OP STYLES")
                    .font(AGTheme.readoutFont(size: 12, weight: .bold))
                    .foregroundStyle(AGTheme.amber)
                    .tracking(1.2)
                Spacer()
                Button("Reset") {
                    settings.resetFiltersAndStyles()
                    appState.syncSubsystemPowerStates()
                    appState.showToast("Filters off · Stock preview")
                    AGHaptics.softTap()
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AGTheme.amber)
                .padding(.horizontal, 9).padding(.vertical, 5)
                .agGlassPill()
                Button("Save") { showRecipeAlert = true }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AGTheme.bone)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .agGlassPill()
                Button {
                    appState.activeDrawer = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(AGTheme.muted)
                }
            }

            // Processing Mode Quick Switcher (Pure / Natural / Smart HDR)
            HStack(spacing: 8) {
                ForEach(AGProcessingMode.allCases) { mode in
                    let active = settings.renderConfig.processingMode == mode
                    Button {
                        AGHaptics.detent()
                        settings.applyProcessingMode(mode)
                    } label: {
                        Text(mode.rawValue)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(active ? Color.black : AGTheme.bone)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(active ? AGTheme.amber : AGTheme.surfaceElevated, in: Capsule())
                    }
                }
            }

            // Section Selector
            Picker("Section", selection: $sectionTab) {
                Text("Looks & Texture").tag(0)
                Text("Tone & Colour").tag(1)
                Text("Glow & Film").tag(2)
            }
            .pickerStyle(.segmented)

            ScrollView {
                VStack(spacing: 12) {
                    if sectionTab == 0 {
                // 20 Original AG Looks
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(AGColourLook.allCases) { look in
                            let selected = settings.renderConfig.style.look == look
                            Button {
                                AGHaptics.tick()
                                settings.renderConfig.style.look = look
                                settings.save()
                            } label: {
                                VStack(spacing: 4) {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(lookPreviewGradient(for: look))
                                        .frame(width: 66, height: 42)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .strokeBorder(selected ? AGTheme.amber : Color.white.opacity(0.14), lineWidth: selected ? 2 : 0.8)
                                        )
                                    Text(look.shortName)
                                        .font(.system(size: 10, weight: selected ? .bold : .medium))
                                        .foregroundStyle(selected ? AGTheme.amber : AGTheme.bone)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                AGLabeledSlider(title: "Look Intensity", value: $settings.renderConfig.style.lookIntensity, range: 0...1)

                // Texture Presets (Styles 3 Equivalent)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(AGTexturePreset.allCases) { preset in
                            let active = settings.renderConfig.style.texturePreset == preset
                            Button {
                                AGHaptics.tick()
                                settings.renderConfig.style.texturePreset = preset
                                settings.save()
                            } label: {
                                Text(preset.rawValue)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(active ? .black : AGTheme.bone)
                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(active ? AGTheme.bone : AGTheme.surfaceElevated, in: Capsule())
                            }
                        }
                    }
                }

                AGLabeledSlider(title: "Texture Intensity", value: $settings.renderConfig.style.textureIntensity, range: 0...1)

                // Dynamic Range Enhancer
                HStack(spacing: 6) {
                    Text("DRE")
                        .font(AGTheme.readoutFont(size: 11, weight: .bold))
                        .foregroundStyle(AGTheme.muted)
                    ForEach(AGDynamicRangeLevel.allCases) { lvl in
                        let active = settings.renderConfig.dynamicRangeLevel == lvl
                        Button {
                            AGHaptics.tick()
                            settings.renderConfig.dynamicRangeLevel = lvl
                            settings.save()
                        } label: {
                            Text(lvl.rawValue)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(active ? .black : AGTheme.bone)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(active ? AGTheme.amber : AGTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            } else if sectionTab == 1 {
                HStack(spacing: 14) {
                    AGToneColourPad(
                        tone: $settings.renderConfig.style.tone,
                        colour: $settings.renderConfig.style.colour
                    )
                    .frame(width: 116, height: 116)

                    VStack(spacing: 8) {
                        AGLabeledSlider(title: "Warmth", value: $settings.renderConfig.style.warmth, range: -1...1, format: { String(format: "%+.0f", $0 * 100) })
                        AGLabeledSlider(title: "Tint", value: $settings.renderConfig.style.tint, range: -1...1, format: { String(format: "%+.0f", $0 * 100) })
                        AGLabeledSlider(title: "Saturation", value: $settings.renderConfig.style.saturation, range: -1...1, format: { String(format: "%+.0f", $0 * 100) })
                    }
                }
                VStack(spacing: 8) {
                    AGLabeledSlider(title: "Vibrance", value: $settings.renderConfig.style.vibrance, range: -1...1, format: { String(format: "%+.0f", $0 * 100) })
                    AGLabeledSlider(title: "Contrast", value: $settings.renderConfig.style.contrast, range: -1...1, format: { String(format: "%+.0f", $0 * 100) })
                    AGLabeledSlider(title: "Highlights", value: $settings.renderConfig.style.highlights, range: -1...1, format: { String(format: "%+.0f", $0 * 100) })
                    AGLabeledSlider(title: "Shadows", value: $settings.renderConfig.style.shadows, range: -1...1, format: { String(format: "%+.0f", $0 * 100) })
                }
            } else {
                VStack(spacing: 9) {
                        AGLabeledSlider(title: "Glow Intensity", value: $settings.renderConfig.style.glowIntensity, range: 0...1)
                        AGLabeledSlider(title: "Glow Softness", value: $settings.renderConfig.style.glowSoftness, range: 0.05...1)
                        AGLabeledSlider(title: "Glow Threshold", value: $settings.renderConfig.style.glowThreshold, range: 0.35...0.95)
                        AGLabeledSlider(title: "Glow Colour (Cool–Warm)", value: $settings.renderConfig.style.glowWarmth, range: -1...1, format: { String(format: "%+.0f", $0 * 100) })

                        Divider().overlay(Color.white.opacity(0.1))

                        HStack {
                            Text("Grain Size")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(AGTheme.bone)
                            Spacer()
                            ForEach(AGGrainSize.allCases) { sz in
                                let active = settings.renderConfig.style.grainSize == sz
                                Button {
                                    settings.renderConfig.style.grainSize = sz
                                    settings.save()
                                    AGHaptics.tick()
                                } label: {
                                    Text(sz.rawValue)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(active ? .black : AGTheme.bone)
                                        .padding(.horizontal, 10).padding(.vertical, 5)
                                        .background(active ? AGTheme.amber : AGTheme.surfaceElevated, in: Capsule())
                                }
                            }
                        }
                        AGLabeledSlider(title: "Film Grain", value: $settings.renderConfig.style.grainStrength, range: 0...1)
                        AGLabeledSlider(title: "Grain Colour", value: $settings.renderConfig.style.grainChroma, range: 0...1)
                        AGLabeledSlider(title: "Film Fade", value: $settings.renderConfig.style.fade, range: 0...1)
                        AGLabeledSlider(title: "Halation", value: $settings.renderConfig.style.halation, range: 0...1)
                    }
                }
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .alert("Save Film Recipe", isPresented: $showRecipeAlert) {
            TextField("Recipe name", text: $recipeName)
            Button("Save") {
                settings.saveRecipe(named: recipeName)
                recipeName = ""
                appState.showToast("Recipe saved")
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func lookPreviewGradient(for look: AGColourLook) -> LinearGradient {
        let r = AGColourScienceEngine.recipe(for: look)
        if r.isMonochrome {
            return LinearGradient(colors: [Color(white: look == .agNoir ? 0.08 : 0.22), Color(white: 0.85)], startPoint: .bottomLeading, endPoint: .topTrailing)
        }
        let warmShift = AGMath.clamp(r.warmthKelvinShift / 1400.0, min: -1, max: 1)
        let c1 = Color(red: 0.25 + max(0, warmShift) * 0.3, green: 0.26, blue: 0.35 + max(0, -warmShift) * 0.35)
        let c2 = Color(red: 0.72 + max(0, warmShift) * 0.22, green: 0.62, blue: 0.50 + max(0, -warmShift) * 0.32)
        return LinearGradient(colors: [c1, c2], startPoint: .bottomLeading, endPoint: .topTrailing)
    }
}

/// Interactive 2D Tone (Y) × Colour (X) control pad inspired by modern tactile colour wheels.
private struct AGToneColourPad: View {
    @Binding var tone: Double
    @Binding var colour: Double

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let px = CGFloat((colour + 1.0) * 0.5) * w
            let py = CGFloat((1.0 - tone) * 0.5) * h

            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        LinearGradient(colors: [Color.white.opacity(0.20), Color.black.opacity(0.65)], startPoint: .top, endPoint: .bottom)
                    )
                    .overlay(
                        LinearGradient(colors: [Color.cyan.opacity(0.22), Color.clear, AGTheme.amber.opacity(0.28)], startPoint: .leading, endPoint: .trailing)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    )
                // Crosshair grid
                Path { p in
                    p.move(to: CGPoint(x: w * 0.5, y: 0)); p.addLine(to: CGPoint(x: w * 0.5, y: h))
                    p.move(to: CGPoint(x: 0, y: h * 0.5)); p.addLine(to: CGPoint(x: w, y: h * 0.5))
                }
                .stroke(Color.white.opacity(0.18), lineWidth: 0.8)

                Circle()
                    .fill(AGTheme.amber)
                    .frame(width: 16, height: 16)
                    .overlay(Circle().strokeBorder(Color.black, lineWidth: 2))
                    .position(x: AGMath.clamp(px, min: 8, max: w - 8), y: AGMath.clamp(py, min: 8, max: h - 8))
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        colour = AGMath.clamp((Double(value.location.x / w) * 2.0) - 1.0, min: -1, max: 1)
                        tone = AGMath.clamp(1.0 - (Double(value.location.y / h) * 2.0), min: -1, max: 1)
                    }
                    .onEnded { _ in AGHaptics.softTap() }
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(AGTheme.glassBorder, lineWidth: 0.8)
            )
        }
    }
}
