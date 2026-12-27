import Foundation
import Combine

@MainActor
public final class AGSettingsStore: ObservableObject {
    /// Default launch state = 100% pure stock iPhone Camera (zero filters, zero GPU shader heat!).
    @Published public var renderConfig: AGRenderConfiguration = .stockDefault
    @Published public var overlays: AGOverlaySettings = AGOverlaySettings()
    /// When OFF (default), every fresh app launch opens like the stock iPhone Camera.
    /// When ON, remembers your last saved filters, styles, beauty, and feature toggles.
    @Published public var persistSettingsAcrossLaunches: Bool = false
    @Published public var captureFormat: AGCaptureFormat = .heif
    @Published public var aspectRatio: AGAspectRatio = .fourThree
    @Published public var resolution: AGResolutionPreference = .balanced24MP
    @Published public var livePhotoEnabled: Bool = false
    @Published public var timerSeconds: Int = 0
    @Published public var hapticsEnabled: Bool = true
    @Published public var preserveOriginals: Bool = true
    @Published public var mirrorFrontCamera: Bool = true
    @Published public var previewFitMode: IGPreviewFitMode = .fit
    @Published public var centerStage: IGCenterStageSettings = IGCenterStageSettings()
    @Published public var autoUnlockStyles3OnSave: Bool = true
    @Published public var useZeroShutterLag: Bool = true
    @Published public var astroMaxSeconds: Double = 24.0
    @Published public var topShotEnabled: Bool = false
    @Published public var intervalometerSeconds: Double = 3.0
    @Published public var intervalometerCount: Int = 5
    @Published public var exposureBracketCount: Int = 3
    @Published public var focusBracketCount: Int = 5
    @Published public var longExposureDurationSeconds: Double = 4.0
    @Published public var longExposureMode: AGLongExposureMode = .waterSmoothing
    @Published public var videoResolution: AGVideoResolution = .k4
    @Published public var videoFPS: Int = 30
    @Published public var videoCodec: AGVideoCodec = .hevc
    @Published public var videoColorProfile: AGVideoColorProfile = .sdr
    @Published public var videoStabilizationEnabled: Bool = true
    @Published public var videoLiveBeautyEnabled: Bool = false
    /// When false (default), original camera buffers go straight to AVAssetWriter for max 4K60/120 performance.
    /// When true, active styles/LUTs/beauty are rendered into the recorded video stream.
    @Published public var applyEffectsToVideo: Bool = false
    @Published public var controlPanelPlacement: IGControlPanelPlacement = .top
    @Published public var recordToExternalStorage: Bool = false
    @Published public var externalStoragePath: String? = nil
    @Published public var externalStorageBookmark: Data? = nil
    private let externalStorageAccess = IGExternalStorageAccess()
    @Published public var savedCameraPresets: [AGCameraPreset] = []
    @Published public var savedRecipes: [AGFilmRecipe] = []
    @Published public var favoriteLookIDs: Set<String> = []

    private let defaults: UserDefaults
    private let recipesKey = "ag.savedRecipes.v1"
    private let presetsKey = "ag.cameraPresets.v1"
    private let configKey = "ag.lastRenderConfig.v1"
    private let persistKey = "ig.persistSettingsAcrossLaunches.v1"
    private let overlaysKey = "ig.savedOverlays.v1"
    private let styles3Key = "ig.autoUnlockStyles3.v1"
    private let prefsKey = "ig.savedCameraPrefs.v1"

    private struct SavedCameraPrefs: Codable {
        var captureFormat: AGCaptureFormat
        var aspectRatio: AGAspectRatio
        var resolution: AGResolutionPreference
        var livePhotoEnabled: Bool
        var timerSeconds: Int
        var preserveOriginals: Bool
        var mirrorFrontCamera: Bool
        var previewFitMode: IGPreviewFitMode
        var centerStage: IGCenterStageSettings
        var useZeroShutterLag: Bool
        var astroMaxSeconds: Double
        var topShotEnabled: Bool
        var exposureBracketCount: Int
        var focusBracketCount: Int
        var longExposureDurationSeconds: Double
        var longExposureMode: AGLongExposureMode
        var videoResolution: AGVideoResolution
        var videoFPS: Int
        var videoCodec: AGVideoCodec
        var videoColorProfile: AGVideoColorProfile
        var videoStabilizationEnabled: Bool
        var videoLiveBeautyEnabled: Bool?
        var applyEffectsToVideo: Bool?
        var intervalometerSeconds: Double?
        var intervalometerCount: Int?
        var controlPanelPlacement: IGControlPanelPlacement?
        var recordToExternalStorage: Bool?
        var externalStoragePath: String?
        var externalStorageBookmark: Data?
    }

    /// True ONLY when live viewfinder needs GPU Core Image / Metal shaders.
    /// When false, camera uses Apple's native hardware `AVCaptureVideoPreviewLayer` (ice-cold, 60fps!).
    public var needsGPUViewfinder: Bool {
        renderConfig.hasAnyActiveProcessing ||
        overlays.showZebra ||
        overlays.showFocusPeaking ||
        overlays.showClippingWarnings ||
        overlays.showFocusLoupe
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    public func load() {
        let decoder = JSONDecoder()
        if defaults.object(forKey: persistKey) != nil {
            persistSettingsAcrossLaunches = defaults.bool(forKey: persistKey)
        }
        // Saved user recipes & camera presets are always loaded so your library is never lost.
        if let data = defaults.data(forKey: recipesKey),
           let recipes = try? decoder.decode([AGFilmRecipe].self, from: data) {
            savedRecipes = recipes
        }
        if let data = defaults.data(forKey: presetsKey),
           let presets = try? decoder.decode([AGCameraPreset].self, from: data) {
            savedCameraPresets = presets
        }
        if defaults.object(forKey: "ag.hapticsEnabled") != nil {
            hapticsEnabled = defaults.bool(forKey: "ag.hapticsEnabled")
            AGHaptics.isEnabled = hapticsEnabled
        }

        // Only restore filters, beauty, overlays & feature toggles if user opted into "Remember Settings Next Launch".
        if persistSettingsAcrossLaunches {
            if let data = defaults.data(forKey: configKey),
               let cfg = try? decoder.decode(AGRenderConfiguration.self, from: data) {
                renderConfig = cfg
            }
            if let data = defaults.data(forKey: overlaysKey),
               let ov = try? decoder.decode(AGOverlaySettings.self, from: data) {
                overlays = ov
            }
            // Keep the two-axis GCam-style highlight/shadow controls discoverable
            // after upgrades, even when an older saved preference had them hidden.
            overlays.showDualExposureSliders = true
            if defaults.object(forKey: styles3Key) != nil {
                autoUnlockStyles3OnSave = defaults.bool(forKey: styles3Key)
            }
            if let data = defaults.data(forKey: prefsKey),
               let p = try? decoder.decode(SavedCameraPrefs.self, from: data) {
                captureFormat = p.captureFormat
                aspectRatio = p.aspectRatio
                resolution = p.resolution
                livePhotoEnabled = p.livePhotoEnabled
                timerSeconds = p.timerSeconds
                preserveOriginals = p.preserveOriginals
                mirrorFrontCamera = p.mirrorFrontCamera
                previewFitMode = p.previewFitMode
                centerStage = p.centerStage
                useZeroShutterLag = p.useZeroShutterLag
                astroMaxSeconds = p.astroMaxSeconds
                topShotEnabled = p.topShotEnabled
                exposureBracketCount = p.exposureBracketCount
                focusBracketCount = p.focusBracketCount
                longExposureDurationSeconds = p.longExposureDurationSeconds
                longExposureMode = p.longExposureMode
                videoResolution = p.videoResolution
                videoFPS = p.videoFPS
                videoCodec = p.videoCodec
                videoColorProfile = p.videoColorProfile
                videoStabilizationEnabled = p.videoStabilizationEnabled
                videoLiveBeautyEnabled = p.videoLiveBeautyEnabled ?? false
                applyEffectsToVideo = p.applyEffectsToVideo ?? false
                intervalometerSeconds = p.intervalometerSeconds ?? 3.0
                intervalometerCount = p.intervalometerCount ?? 5
                controlPanelPlacement = p.controlPanelPlacement ?? .top
                recordToExternalStorage = p.recordToExternalStorage ?? false
                externalStoragePath = p.externalStoragePath
                externalStorageBookmark = p.externalStorageBookmark
            }
        } else {
            renderConfig = .stockDefault
            overlays = AGOverlaySettings()
        }
    }

    public func save() {
        let encoder = JSONEncoder()
        defaults.set(persistSettingsAcrossLaunches, forKey: persistKey)
        defaults.set(autoUnlockStyles3OnSave, forKey: styles3Key)
        if persistSettingsAcrossLaunches {
            if let data = try? encoder.encode(renderConfig) {
                defaults.set(data, forKey: configKey)
            }
            if let data = try? encoder.encode(overlays) {
                defaults.set(data, forKey: overlaysKey)
            }
            let prefs = SavedCameraPrefs(
                captureFormat: captureFormat,
                aspectRatio: aspectRatio,
                resolution: resolution,
                livePhotoEnabled: livePhotoEnabled,
                timerSeconds: timerSeconds,
                preserveOriginals: preserveOriginals,
                mirrorFrontCamera: mirrorFrontCamera,
                previewFitMode: previewFitMode,
                centerStage: centerStage,
                useZeroShutterLag: useZeroShutterLag,
                astroMaxSeconds: astroMaxSeconds,
                topShotEnabled: topShotEnabled,
                exposureBracketCount: exposureBracketCount,
                focusBracketCount: focusBracketCount,
                longExposureDurationSeconds: longExposureDurationSeconds,
                longExposureMode: longExposureMode,
                videoResolution: videoResolution,
                videoFPS: videoFPS,
                videoCodec: videoCodec,
                videoColorProfile: videoColorProfile,
                videoStabilizationEnabled: videoStabilizationEnabled,
                videoLiveBeautyEnabled: videoLiveBeautyEnabled,
                applyEffectsToVideo: applyEffectsToVideo,
                intervalometerSeconds: intervalometerSeconds,
                intervalometerCount: intervalometerCount,
                controlPanelPlacement: controlPanelPlacement,
                recordToExternalStorage: recordToExternalStorage,
                externalStoragePath: externalStoragePath,
                externalStorageBookmark: externalStorageBookmark
            )
            if let data = try? encoder.encode(prefs) {
                defaults.set(data, forKey: prefsKey)
            }
        }
        if let data = try? encoder.encode(savedRecipes) {
            defaults.set(data, forKey: recipesKey)
        }
        if let data = try? encoder.encode(savedCameraPresets) {
            defaults.set(data, forKey: presetsKey)
        }
        defaults.set(hapticsEnabled, forKey: "ag.hapticsEnabled")
        AGHaptics.isEnabled = hapticsEnabled
    }

    /// Stores a verified security-scoped bookmark for the selected external folder so access survives app relaunches.
    public func setExternalStorageFolder(_ url: URL) throws {
        let bookmark = try externalStorageAccess.selectFolder(url)
        externalStorageBookmark = bookmark
        externalStoragePath = url.path
        save()
    }

    /// Resolves and verifies the persisted external storage folder bookmark with strict failure handling
    /// (never claims external storage is ready if `startAccessingSecurityScopedResource()` fails!).
    public func resolveExternalStorageURL() -> (url: URL?, warning: String?) {
        let res = externalStorageAccess.resolve(
            enabled: recordToExternalStorage,
            bookmarkData: externalStorageBookmark,
            fallbackPath: externalStoragePath
        )
        if let refreshed = res.refreshedBookmark {
            externalStorageBookmark = refreshed
            save()
        }
        return (res.url, res.warning)
    }

    /// Resets ONLY filters, looks, texture, tone, grain, curves, and active LUTs back to zero.
    public func resetFiltersAndStyles() {
        renderConfig.processingMode = .stockOff
        renderConfig.processingIntensity = 0.0
        renderConfig.dynamicRangeLevel = .off
        renderConfig.hdrLevel = .off
        renderConfig.toneFusionRecoverHighlights = 0.0
        renderConfig.toneFusionLiftShadows = 0.0
        renderConfig.dualExposureHighlights = 0.0
        renderConfig.dualExposureShadows = 0.0
        renderConfig.style = AGStyleSettings()
        renderConfig.style.look = .agNeutral
        renderConfig.style.lookIntensity = 0.0
        renderConfig.style.texturePreset = .standard
        renderConfig.style.textureIntensity = 0.0
        renderConfig.grading = AGColorGradingSettings()
        renderConfig.activeLUTs = []
        save()
    }

    /// Resets ONLY GCam Face Retouching / Skin Engine back to Off.
    public func resetBeauty() {
        renderConfig.beauty.reset()
        save()
    }

    /// Resets EVERY camera setting, filter, beauty toggle, overlay, and saved launch config to stock default.
    public func resetAllToStockDefaults() {
        renderConfig = .stockDefault
        overlays = AGOverlaySettings()
        captureFormat = .heif
        aspectRatio = .fourThree
        resolution = .balanced24MP
        livePhotoEnabled = false
        timerSeconds = 0
        mirrorFrontCamera = true
        previewFitMode = .fit
        centerStage = IGCenterStageSettings()
        autoUnlockStyles3OnSave = true
        persistSettingsAcrossLaunches = false
        useZeroShutterLag = true
        topShotEnabled = false
        videoResolution = .k4
        videoFPS = 30
        videoCodec = .hevc
        videoColorProfile = .sdr
        videoStabilizationEnabled = true
        videoLiveBeautyEnabled = false
        applyEffectsToVideo = false
        controlPanelPlacement = .top
        recordToExternalStorage = false
        externalStoragePath = nil
        externalStorageBookmark = nil
        externalStorageAccess.releaseAccess()
        astroMaxSeconds = 24.0
        longExposureDurationSeconds = 4.0
        longExposureMode = .waterSmoothing
        exposureBracketCount = 3
        focusBracketCount = 5
        intervalometerSeconds = 3.0
        intervalometerCount = 5
        preserveOriginals = true
        hapticsEnabled = true
        AGHaptics.isEnabled = true
        defaults.removeObject(forKey: configKey)
        defaults.removeObject(forKey: overlaysKey)
        defaults.removeObject(forKey: styles3Key)
        defaults.removeObject(forKey: prefsKey)
        defaults.set(false, forKey: persistKey)
        save()
    }

    /// Produces a single centralized capture snapshot used by preview, capture, and final save.
    public func currentCaptureConfiguration(mode: AGCameraMode, flashMode: AGFlashMode) -> IGCaptureConfiguration {
        var cfg = renderConfig
        cfg.cropAspectRatio = aspectRatio
        return IGCaptureConfiguration(
            mode: mode,
            format: captureFormat,
            resolution: resolution,
            aspectRatio: aspectRatio,
            fitMode: previewFitMode,
            flashMode: flashMode,
            livePhotoEnabled: livePhotoEnabled,
            zeroShutterLag: useZeroShutterLag,
            autoUnlockStyles3: autoUnlockStyles3OnSave,
            upscaleFrontTo24MP: centerStage.upscaleFrontTo24MPIfCapped,
            mirrorFrontCamera: mirrorFrontCamera,
            exposureBracketCount: exposureBracketCount,
            nightDenoiseStrength: (mode == .nightSight) ? 0.50 : 0.0,
            renderConfig: cfg
        )
    }

    public func applyProcessingMode(_ mode: AGProcessingMode) {
        renderConfig.processingMode = mode
        switch mode {
        case .stockOff:
            resetFiltersAndStyles()
            return
        case .pure:
            renderConfig.processingIntensity = 0.0
            renderConfig.dynamicRangeLevel = .off
            renderConfig.hdrLevel = .off
            if captureFormat == .heif {
                captureFormat = .bayerRAW
            }
        case .natural:
            renderConfig.processingIntensity = 50.0
            renderConfig.dynamicRangeLevel = .light
            renderConfig.hdrLevel = .auto
        case .smartHDR:
            renderConfig.processingIntensity = 65.0
            renderConfig.dynamicRangeLevel = .medium
            if renderConfig.hdrLevel == .off {
                renderConfig.hdrLevel = .medium
            }
        }
        save()
    }

    public func saveRecipe(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let recipe = AGFilmRecipe(name: trimmed, style: renderConfig.style, grading: renderConfig.grading)
        savedRecipes.insert(recipe, at: 0)
        save()
    }

    public func deleteRecipe(id: UUID) {
        savedRecipes.removeAll { $0.id == id }
        save()
    }

    public func applyRecipe(_ recipe: AGFilmRecipe) {
        renderConfig.style = recipe.style
        renderConfig.grading = recipe.grading
        save()
    }

    public func saveCameraPreset(_ preset: AGCameraPreset) {
        savedCameraPresets.insert(preset, at: 0)
        save()
    }

    public func deleteCameraPreset(id: UUID) {
        savedCameraPresets.removeAll { $0.id == id }
        save()
    }

    public func applyFaceRetouchPreset(_ preset: AGFaceRetouchPreset) {
        renderConfig.beauty.apply(preset: preset)
        if preset == .smooth {
            renderConfig.style.texturePreset = .softSkin
            renderConfig.style.textureIntensity = max(renderConfig.style.textureIntensity, 0.6)
        } else if preset == .natural {
            renderConfig.style.texturePreset = .naturalTexture
        } else if preset == .appleSoftSkin {
            // Avoid the custom Soft Skin renderer. Graft Apple's native Styles 3 skin/person
            // metadata so Apple Photos can render its own Soft Skin texture after capture.
            renderConfig.style.texturePreset = .standard
            renderConfig.style.textureIntensity = 0.0
            autoUnlockStyles3OnSave = true
        }
        save()
    }

    public func exportPresetJSON(name: String) -> Data? {
        let preset = IGConfigPreset(
            name: name,
            renderConfig: renderConfig,
            preferredCaptureFormat: captureFormat,
            preferredAspectRatio: aspectRatio
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(preset)
    }

    @discardableResult
    public func importPresetJSON(_ data: Data) -> IGConfigPreset? {
        guard let preset = try? JSONDecoder().decode(IGConfigPreset.self, from: data) else {
            return nil
        }
        renderConfig = preset.renderConfig
        captureFormat = preset.preferredCaptureFormat
        aspectRatio = preset.preferredAspectRatio
        save()
        return preset
    }
}
