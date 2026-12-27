import SwiftUI
import CoreImage

public struct AGEditorView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    public let item: AGVaultItem
    @State private var recipe: AGRenderConfiguration
    @State private var geometry = AGCropGeometry()
    @State private var previewSourceCI: CIImage?
    @State private var previewImage: UIImage?
    @State private var originalPreviewImage: UIImage?
    @State private var showingOriginal = false
    @State private var showMetadata = false
    @State private var tab = 0
    private enum StatusKind {
        case info, success, warning, error

        var color: Color {
            switch self {
            case .info: return AGTheme.bone
            case .success: return AGTheme.okGreen
            case .warning: return AGTheme.amber
            case .error: return .red
            }
        }
    }

    @State private var statusMessage: String?
    @State private var statusKind: StatusKind = .info
    @State private var isUnlockingStyles3 = false
    @State private var renderTask: Task<Void, Never>?

    public init(item: AGVaultItem) {
        self.item = item
        self._recipe = State(initialValue: item.recipe)
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                // Canvas
                ZStack {
                    Color.black
                    if let ui = showingOriginal ? originalPreviewImage : previewImage {
                        Image(uiImage: ui)
                            .resizable()
                            .scaledToFit()
                    } else {
                        ProgressView()
                    }
                    if showingOriginal {
                        Text("ORIGINAL")
                            .font(AGTheme.readoutFont(size: 10, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(AGTheme.amber, in: Capsule())
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .padding(12)
                    }
                }
                .frame(maxHeight: 360)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in showingOriginal = true }
                        .onEnded { _ in showingOriginal = false }
                )

                // Prominent One-Tap Styles 3 Unlock + Rating / Favorite / EXIF bar
                HStack(spacing: 8) {
                    Button {
                        unlockInApplePhotos()
                    } label: {
                        HStack(spacing: 5) {
                            if isUnlockingStyles3 {
                                ProgressView().scaleEffect(0.7).tint(.black)
                            } else {
                                Image(systemName: "sparkles")
                            }
                            Text(item.isLivePhoto ? "Styles 3: Still Photos Only" : "Unlock Styles 3 (Photos)")
                                .font(.system(size: 11, weight: .bold))
                        }
                        .foregroundStyle(.black)
                        .padding(.horizontal, 11).padding(.vertical, 6)
                        .background(AGTheme.amber, in: Capsule())
                    }
                    .disabled(isUnlockingStyles3 || item.isLivePhoto)
                    .opacity(item.isLivePhoto ? 0.55 : 1.0)

                    Spacer()

                    Button {
                        recipe.style = AGStyleSettings()
                        recipe.style.look = .agNeutral
                        recipe.style.lookIntensity = 0
                        recipe.style.texturePreset = .standard
                        recipe.style.textureIntensity = 0
                        recipe.grading = AGColorGradingSettings()
                        recipe.beauty.reset()
                        recipe.portrait.isEnabled = false
                        recipe.activeLUTs = []
                        recipe.processingMode = .stockOff
                        recipe.dynamicRangeLevel = .off
                        recipe.dualExposureHighlights = 0
                        recipe.dualExposureShadows = 0
                        setStatus("Reset all edits on this photo.", kind: .info)
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.subheadline)
                            .foregroundStyle(AGTheme.bone)
                    }

                    Button {
                        if !appState.library.toggleFavorite(id: item.id) {
                            setStatus(appState.library.lastSaveError ?? "Could not update favorite status.", kind: .error)
                            AGHaptics.error()
                        }
                    } label: {
                        let isFav = appState.library.items.first(where: { $0.id == item.id })?.isFavorite ?? item.isFavorite
                        Image(systemName: isFav ? "heart.fill" : "heart")
                            .foregroundStyle(isFav ? .red : AGTheme.bone)
                    }
                    Button { showMetadata.toggle() } label: {
                        Image(systemName: "info.circle")
                            .foregroundStyle(AGTheme.bone)
                    }
                }
                .padding(.horizontal, 14)

                Text(item.isLivePhoto
                     ? "Shalielie's current still-photo port does not modify paired Live Photo video; this item is left unchanged."
                     : "Prepares editable Styles 3 controls for Apple Photos. Apple's private style renderer runs in Photos, not in OPcamera's live preview.")
                    .font(.system(size: 9))
                    .foregroundStyle(AGTheme.muted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)

                Picker("Edit", selection: $tab) {
                    Text("Tone").tag(0)
                    Text("Skin").tag(1)
                    Text("Film").tag(2)
                    Text("Portrait").tag(3)
                    Text("Crop").tag(4)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 12)

                ScrollView {
                    VStack(spacing: 10) {
                        switch tab {
                        case 0: toneControls
                        case 1: skinControls
                        case 2: filmControls
                        case 3: portraitControls
                        default: cropControls
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }

                if let msg = statusMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(statusKind.color)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 4)
                }
            }
            .background(AGTheme.obsidian)
            .navigationTitle("OPcamera Editor")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Save") {
                        Button("Save Non-Destructive Edit") { saveEdit() }
                        Divider()
                        ForEach(AGExportFormat.allCases) { fmt in
                            Button("Export \(fmt.rawValue) to Photos") { exportToPhotos(format: fmt) }
                        }
                    }
                    .foregroundStyle(AGTheme.amber)
                }
            }
            .task { await loadPreviewSource() }
            .onChange(of: recipe) { _, _ in scheduleRerender() }
            .onChange(of: geometry) { _, _ in scheduleRerender() }
            .onDisappear { renderTask?.cancel() }
            .sheet(isPresented: $showMetadata) {
                NavigationStack {
                    List {
                        LabeledContent("Lens", value: item.lensLabel)
                        LabeledContent("Mode", value: item.processingMode.displayName)
                        LabeledContent("Look", value: item.recipe.style.look.rawValue)
                        LabeledContent("RAW DNG", value: item.isRAW ? "Yes (preserved)" : "No")
                        if let iso = item.iso { LabeledContent("ISO", value: "\(Int(iso))") }
                        if let sh = item.shutterSeconds { LabeledContent("Shutter", value: AGMath.formatShutterDuration(sh)) }
                        if let fn = item.fNumber { LabeledContent("Aperture", value: String(format: "ƒ/%.2f", fn)) }
                        if let fl = item.focalLengthMM { LabeledContent("Focal Length", value: AGMath.formatFocalLength(fl)) }
                        if let wb = item.whiteBalanceKelvin { LabeledContent("White Balance", value: "\(Int(wb))K") }
                        LabeledContent("Captured", value: item.createdAt.formatted())
                    }
                    .navigationTitle("Metadata & EXIF")
                    .toolbar { Button("Done") { showMetadata = false } }
                }
                .presentationDetents([.medium])
            }
        }
    }

    private var toneControls: some View {
        VStack(spacing: 10) {
            AGLabeledSlider(title: "Exposure", value: $recipe.grading.exposureEV, range: -3...3, format: { AGMath.formatEV($0) + " EV" })
            AGLabeledSlider(title: "Contrast", value: $recipe.style.contrast, range: -1...1, format: { String(format: "%+.0f", $0 * 100) })
            AGLabeledSlider(title: "Highlights", value: $recipe.style.highlights, range: -1...1, format: { String(format: "%+.0f", $0 * 100) })
            AGLabeledSlider(title: "Shadows", value: $recipe.style.shadows, range: -1...1, format: { String(format: "%+.0f", $0 * 100) })
            AGLabeledSlider(title: "Temperature", value: $recipe.grading.temperatureKelvin, range: 2500...10000, format: { "\(Int($0))K" })
            AGLabeledSlider(title: "Tint", value: $recipe.grading.tintOffset, range: -100...100, format: { String(format: "%+.0f", $0) })
            AGLabeledSlider(title: "Saturation", value: $recipe.style.saturation, range: -1...1, format: { String(format: "%+.0f", $0 * 100) })
            AGLabeledSlider(title: "Sharpness", value: $recipe.grading.sharpness, range: 0...1)
            AGLabeledSlider(title: "Noise Reduction", value: $recipe.grading.noiseReduction, range: 0...1)
        }
    }

    private var skinControls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                ForEach(AGFaceRetouchPreset.allCases) { preset in
                    let active = recipe.beauty.retouchPreset == preset && (preset != .off || !recipe.beauty.isEnabled)
                    Button {
                        recipe.beauty.apply(preset: preset)
                        AGHaptics.detent()
                    } label: {
                        Text(preset.rawValue)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(active ? .black : AGTheme.bone)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(active ? AGTheme.amber : AGTheme.surfaceElevated, in: Capsule())
                    }
                }
            }
            Toggle("Enable Skin Engine", isOn: $recipe.beauty.isEnabled).tint(AGTheme.amber)
            AGLabeledSlider(title: "Skin Smoothing", value: $recipe.beauty.skinSmoothing, range: 0...1)
            AGLabeledSlider(title: "Texture (Pores)", value: $recipe.beauty.skinTexture, range: 0...1)
            AGLabeledSlider(title: "Blemish Reduction", value: $recipe.beauty.blemishSoftening, range: 0...1)
            AGLabeledSlider(title: "Redness Correction", value: $recipe.beauty.rednessCorrection, range: 0...1)
            AGLabeledSlider(title: "Glow", value: $recipe.beauty.glow, range: 0...1)
        }
    }

    private var filmControls: some View {
        VStack(spacing: 10) {
            Picker("Look", selection: $recipe.style.look) {
                ForEach(AGColourLook.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.menu).tint(AGTheme.amber)
            AGLabeledSlider(title: "Look Intensity", value: $recipe.style.lookIntensity, range: 0...1)
            AGLabeledSlider(title: "Film Grain", value: $recipe.style.grainStrength, range: 0...1)
            AGLabeledSlider(title: "Fade", value: $recipe.style.fade, range: 0...1)
            AGLabeledSlider(title: "Halation", value: $recipe.style.halation, range: 0...1)
            AGLabeledSlider(title: "Glow Bloom", value: $recipe.style.glowIntensity, range: 0...1)
            AGLabeledSlider(title: "Vignette", value: $recipe.grading.vignette, range: 0...1)
        }
    }

    private var portraitControls: some View {
        VStack(spacing: 10) {
            Toggle("Computational Portrait Blur", isOn: $recipe.portrait.isEnabled).tint(AGTheme.amber)
            Text("Software aperture simulation — does not alter physical lens optics.")
                .font(.caption2).foregroundStyle(AGTheme.muted)
            AGLabeledSlider(title: "Simulated Aperture", value: $recipe.portrait.simulatedFStop, range: 1.4...16.0, format: { String(format: "ƒ/%.1f", $0) })
            AGLabeledSlider(title: "Focus X", value: $recipe.portrait.focusPointX, range: 0...1)
            AGLabeledSlider(title: "Focus Y", value: $recipe.portrait.focusPointY, range: 0...1)
            Picker("Bokeh Shape", selection: $recipe.portrait.bokehShape) {
                ForEach(AGBokehShape.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Picker("Portrait Light", selection: $recipe.portrait.lightPreset) {
                ForEach(AGPortraitLightPreset.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.menu).tint(AGTheme.amber)
            Toggle("Show Depth Visualization", isOn: $recipe.portrait.showDepthMap).tint(AGTheme.amber)
        }
    }

    private var cropControls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Button("Free") { geometry.aspectRatio = nil }
                    .buttonStyle(.bordered)
                ForEach(AGAspectRatio.allCases) { ratio in
                    Button(ratio.rawValue) { geometry.aspectRatio = ratio }
                        .buttonStyle(.bordered)
                        .tint(geometry.aspectRatio == ratio ? AGTheme.amber : .secondary)
                }
            }
            AGLabeledSlider(title: "Straighten", value: $geometry.straightenDegrees, range: -25...25, format: { String(format: "%+.1f°", $0) })
            AGLabeledSlider(title: "Horizontal Perspective", value: $geometry.horizontalPerspective, range: -1...1, format: { String(format: "%+.0f", $0 * 100) })
            AGLabeledSlider(title: "Vertical Perspective", value: $geometry.verticalPerspective, range: -1...1, format: { String(format: "%+.0f", $0 * 100) })
        }
    }

    private func loadPreviewSource() async {
        let origURL = appState.library.urlForOriginal(item)
        let renderedURL = appState.library.urlForRendered(item)
        let rawURL = appState.library.urlForRAW(item)
        let rawEngine = appState.rawEngine
        let rend = appState.renderer
        let intensity = recipe.processingIntensity

        let loaded: (CIImage, UIImage?)? = await Task.detached(priority: .userInitiated) {
            autoreleasepool {
                let full: CIImage?
                if let rawURL,
                   let dev = rawEngine.developRAW(url: rawURL, settings: .forNatural(intensity: intensity)) {
                    full = dev
                } else {
                    full = CIImage(contentsOf: origURL) ?? CIImage(contentsOf: renderedURL)
                }
                guard let full else { return nil }
                // Downscale preview once to max 1280px so editor sliders stay fast & cool!
                let maxEdge = max(full.extent.width, full.extent.height)
                let scaled: CIImage
                if maxEdge > 1280 {
                    let s = 1280.0 / maxEdge
                    scaled = full.transformed(by: CGAffineTransform(scaleX: s, y: s))
                } else {
                    scaled = full
                }
                let origUI = rend.renderToCGImage(scaled).map { UIImage(cgImage: $0) }
                return (scaled, origUI)
            }
        }.value

        if let loaded {
            previewSourceCI = loaded.0
            originalPreviewImage = loaded.1
            previewImage = loaded.1
            scheduleRerender()
        }
    }

    private func scheduleRerender() {
        renderTask?.cancel()
        guard let src = previewSourceCI else { return }
        let currentRecipe = recipe
        let currentGeo = geometry
        let editor = appState.editor
        let rend = appState.renderer

        renderTask = Task.detached(priority: .userInitiated) {
            try? await Task.sleep(nanoseconds: 45_000_000) // Debounce slider drag
            if Task.isCancelled { return }
            let rendered: UIImage? = autoreleasepool {
                let out = editor.renderEdited(originalImage: src, configuration: currentRecipe, geometry: currentGeo)
                return rend.renderToCGImage(out).map { UIImage(cgImage: $0) }
            }
            if !Task.isCancelled, let rendered {
                await MainActor.run {
                    self.previewImage = rendered
                }
            }
        }
    }

    private func setStatus(_ message: String, kind: StatusKind) {
        statusMessage = message
        statusKind = kind
    }

    private func saveEdit() {
        setStatus("Saving full-resolution edit...", kind: .info)
        let origURL = appState.library.urlForOriginal(item)
        let renderedURL = appState.library.urlForRendered(item)
        let rawURL = appState.library.urlForRAW(item)
        let currentRecipe = recipe
        let currentGeo = geometry
        let itemID = item.id
        let rawEngine = appState.rawEngine
        let editor = appState.editor

        Task.detached(priority: .userInitiated) {
            let data: Data? = autoreleasepool {
                let src: CIImage?
                if let rawURL,
                   let dev = rawEngine.developRAW(url: rawURL, settings: .forNatural(intensity: currentRecipe.processingIntensity)) {
                    src = dev
                } else {
                    src = CIImage(contentsOf: origURL) ?? CIImage(contentsOf: renderedURL)
                }
                guard let src else { return nil }
                return editor.exportData(originalImage: src, configuration: currentRecipe, geometry: currentGeo, format: .heif)
            }
            await MainActor.run {
                guard let data else {
                    setStatus("Failed to render edit.", kind: .error)
                    AGHaptics.error()
                    return
                }
                do {
                    try appState.library.updateRecipe(id: itemID, recipe: currentRecipe, updatedRenderedData: data)
                    if let warn = appState.library.lastSaveError {
                        setStatus(warn, kind: .warning)
                    } else {
                        setStatus("Saved non-destructive edit (original preserved).", kind: .success)
                    }
                    AGHaptics.success()
                } catch {
                    setStatus("Edit save failed: \(error.localizedDescription)", kind: .error)
                    AGHaptics.error()
                }
            }
        }
    }

    private func exportToPhotos(format: AGExportFormat) {
        setStatus("Exporting \(format.rawValue)...", kind: .info)
        let origURL = appState.library.urlForOriginal(item)
        let renderedURL = appState.library.urlForRendered(item)
        let rawURL = appState.library.urlForRAW(item)
        let currentRecipe = recipe
        let currentGeo = geometry
        let rawEngine = appState.rawEngine
        let editor = appState.editor
        let lensLabel = item.lensLabel

        Task {
            let data: Data? = await Task.detached(priority: .userInitiated) {
                autoreleasepool {
                    let src: CIImage?
                    if let rawURL,
                       let dev = rawEngine.developRAW(url: rawURL, settings: .forNatural(intensity: currentRecipe.processingIntensity)) {
                        src = dev
                    } else {
                        src = CIImage(contentsOf: origURL) ?? CIImage(contentsOf: renderedURL)
                    }
                    guard let src else { return nil }
                    return editor.exportData(originalImage: src, configuration: currentRecipe, geometry: currentGeo, format: format)
                }
            }.value
            guard let data else {
                setStatus("Export failed.", kind: .error)
                AGHaptics.error()
                return
            }
            switch format {
            case .png:
                let ok = await appState.library.saveImageDataToPhotos(data)
                setStatus(ok ? "Exported PNG to Photos." : "PNG export failed (check Photos permission).", kind: ok ? .success : .error)
                if ok { AGHaptics.success() } else { AGHaptics.error() }
            case .heif, .jpeg, .tiff:
                let capFormat: AGCaptureFormat = (format == .jpeg) ? .jpeg : ((format == .tiff) ? .tiff : .heif)
                do {
                    let saved = try await appState.library.saveCapture(
                        renderedData: data,
                        originalData: data,
                        rawData: nil,
                        format: capFormat,
                        livePhotoMovieURL: nil,
                        lensLabel: lensLabel,
                        metadata: nil,
                        recipe: currentRecipe,
                        groupLabel: "Export \(format.rawValue)"
                    )
                    if saved.photoKitLocalIdentifier != nil {
                        if appState.library.lastSaveError != nil {
                            setStatus("Exported \(format.rawValue) to Photos (Photos index link failed).", kind: .warning)
                            AGHaptics.warning()
                        } else {
                            setStatus("Exported \(format.rawValue) to Photos.", kind: .success)
                            AGHaptics.success()
                        }
                    } else {
                        setStatus("Saved \(format.rawValue) to OPcamera vault; Photos export failed (check Photos permission).", kind: .warning)
                        AGHaptics.warning()
                    }
                } catch {
                    setStatus("Export failed: \(error.localizedDescription)", kind: .error)
                    AGHaptics.error()
                }
            }
        }
    }

    private func unlockInApplePhotos() {
        isUnlockingStyles3 = true
        setStatus("Unlocking iOS 27 Styles 3 (Soft Skin / Texture / Grain)...", kind: .info)
        Task {
            let msg = await appState.unlockStyles3ForVaultItem(item)
            isUnlockingStyles3 = false
            let lower = msg.lowercased()
            if lower.contains("error") || lower.contains("could not") {
                setStatus(msg, kind: .error)
            } else if lower.contains("failed") {
                setStatus(msg, kind: .warning)
            } else {
                setStatus(msg, kind: .success)
            }
        }
    }
}
