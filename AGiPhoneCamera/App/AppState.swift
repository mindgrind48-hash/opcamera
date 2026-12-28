import Foundation
import SwiftUI
import CoreImage
import CoreVideo
import Combine
import UIKit

/// Immutable, retained handoff for Core Video frames crossing Dispatch/actor boundaries.
/// The capture buffer is read-only after delivery; this wrapper keeps it alive while workers use it.
private final class IGSendablePixelBuffer: @unchecked Sendable {
    let value: CVPixelBuffer
    init(_ value: CVPixelBuffer) { self.value = value }
}

/// CIImage is immutable; this wrapper makes the cross-actor handoff explicit.
private final class IGSendableCIImage: @unchecked Sendable {
    let value: CIImage
    init(_ value: CIImage) { self.value = value }
}

@MainActor
public final class AppState: ObservableObject {
    public let settings = AGSettingsStore()
    public let camera = AGCameraEngine()
    public let motion = AGMotionManager()
    public let renderer = AGMetalRenderer()
    public let lutEngine = AGLUTEngine()
    public let rawEngine = AGRAWEngine()
    public let hdrEngine: AGHDRFusionEngine
    public let photonHDREngine: AGPhotonHDRFusionEngine
    public let longExposureEngine: AGLongExposureEngine
    public let panoramaEngine: AGPanoramaEngine
    public let videoEngine = AGVideoEngine()
    public let library = AGPhotoLibraryEngine()
    public let pipeline: AGImagePipeline
    public let editor: AGPhotoEditorEngine
    public let skinEngine = AGSkinSegmentationEngine()
    public let styles3Bridge = IGStyles3Bridge()
    public let topShotAnalyzer = IGTopShotAnalyzer()
    public let actionPanEngine: IGActionPanEngine
    public let astroEngine: IGAstrophotographyEngine

    public private(set) var captureEngine: AGCaptureEngine

    // UI Navigation & Live State
    @Published public var selectedMode: AGCameraMode = .photo
    @Published public var activeDrawer: AGDrawerType? = nil
    @Published public var showingLibrary = false
    @Published public var showingSettings = false
    @Published public var showingLUTStudio = false
    @Published public var isBeforeAfterComparing = false
    @Published public private(set) var activeCaptureOperation: IGCaptureOperation = .idle
    @Published public var isCapturing = false
    @Published public var isLongExposureActive = false
    @Published public var longExposureProgress: Double = 0.0
    @Published public var countdownRemaining: Int = 0
    @Published public var statusToast: String? = nil
    @Published public var lastCaptureNotice: String? = nil
    @Published public var previewCIImage: CIImage? = nil
    @Published public var currentLoupeCenter: CGPoint = CGPoint(x: 0.5, y: 0.5)
    @Published public var availableLUTs: [AGLUTMetadata] = []
    @Published public var panoramaFramesCount: Int = 0
    @Published public var isPanoramaCapturing = false
    @Published public var isAstroCapturing = false
    @Published public var astroProgress: Double = 0.0
    @Published public var astroFramesCount: Int = 0
    @Published public var lastTopShotNote: String? = nil
    @Published public var lastFrontResolutionNote: String? = nil
    @Published public var lastStyles3Status: String? = nil
    @Published public private(set) var isCameraViewVisible = false

    private struct PipelineStateSnapshot {
        var isPreviewBusy = false
        var isVisionBusy = false
        var pendingVideoBakeFrames = 0
        var lastBakeDropLogTime: CFAbsoluteTime = 0
        var lastVisionTimestamp: CFAbsoluteTime = 0
        var latestConfig: AGRenderConfiguration = .stockDefault
        var latestThermal: ProcessInfo.ThermalState = .nominal
        var isBeforeAfter = false
        var cachedSkinMask: CIImage?
        var cachedDepthMap: CIImage?
        var cachedNormalizedDepthMap: CIImage?
        var activeLiveCaptureStacking = false
        var activeVideoRecording = false
        var activeBakeVideoEffects = false
        var videoLiveBeautyEnabled = false
        var isLongExp = false
        var isAstro = false
        var longExpInterval: Double = 0.25
        var astroInterval: Double = 0.65
        var activeStackToken: UUID? = nil
        var lastStackCaptureTime: CFAbsoluteTime = 0
    }

    private let previewQueue = DispatchQueue(label: "com.mindgrind.igcam.preview", qos: .userInteractive)
    private let visionQueue = DispatchQueue(label: "com.mindgrind.igcam.vision", qos: .utility)
    private let videoBakeQueue = DispatchQueue(label: "com.mindgrind.igcam.videobake", qos: .userInitiated)
    nonisolated private let stateLock = NSLock()
    /// Every read/write is performed inside withPipelineState while stateLock is held.
    nonisolated(unsafe) private var pipelineState = PipelineStateSnapshot()
    private let panoramaTracker = IGPanoramaSessionTracker()
    private var configCancellables: Set<AnyCancellable> = []

    private static let maxPanoramaFrames = 12
    private static let maxPendingVideoBakeFrames = 4
    private var longExposureFrames: [CIImage] = []
    private var longExposureStart: Date?
    private var longExposureToken: UUID?
    private var astroFrames: [CIImage] = []
    private var astroStart: Date?
    private var astroToken: UUID?
    private var activePanoramaSessionID: UUID?
    private var pendingVideoStart = IGPendingVideoStartTracker()
    private var focusStackTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    nonisolated private func withPipelineState<T>(_ body: (inout PipelineStateSnapshot) -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body(&pipelineState)
    }

    public init() {
        let lut = self.lutEngine
        let rend = self.renderer
        self.pipeline = AGImagePipeline(lutEngine: lut, renderer: rend)
        self.hdrEngine = AGHDRFusionEngine(renderer: rend)
        self.photonHDREngine = AGPhotonHDRFusionEngine(renderer: rend)
        self.longExposureEngine = AGLongExposureEngine(renderer: rend)
        self.panoramaEngine = AGPanoramaEngine(renderer: rend)
        self.actionPanEngine = IGActionPanEngine(renderer: rend)
        self.astroEngine = IGAstrophotographyEngine(renderer: rend)
        self.editor = AGPhotoEditorEngine(pipeline: self.pipeline, renderer: rend)
        self.captureEngine = AGCaptureEngine(photoOutput: self.camera.photoOutput)
        self.availableLUTs = lut.loadLibrary()
        wireCallbacks()
        syncSubsystemPowerStates()
    }

    public func onAppear() {
        onCameraViewAppear()
    }

    public func onCameraViewAppear() {
        isCameraViewVisible = true
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        syncSubsystemPowerStates()
        // Prime startup preferences (including iOS 26+ Smart Framing enabledFramings)
        // on the serial sessionQueue BEFORE `startRunning()` executes!
        camera.primeStartupPreferences(
            mirrorFront: settings.mirrorFrontCamera,
            videoStabilization: settings.videoStabilizationEnabled,
            smartFramingEnabled: settings.centerStage.smartFramingEnabled
        )
        Task {
            await camera.requestPermissionsAndStart()
            if settings.centerStage.fullSquareSensor {
                settings.aspectRatio = .oneOne
                camera.applyDynamicAspectRatio(.oneOne)
            } else {
                camera.applyDynamicAspectRatio(settings.aspectRatio)
            }
            if settings.recordToExternalStorage {
                let res = settings.resolveExternalStorageURL()
                if let warn = res.warning {
                    showToast(warn)
                }
            }
        }
    }

    /// Separates view visibility from `AVCaptureSession` ownership:
    /// pausing UI-only work (motion/histogram) on disappear NEVER kills an active video recording or stack!
    public func onCameraViewDisappear() {
        isCameraViewVisible = false
        motion.stop()
        camera.isHistogramEnabled = false
        if !isCaptureSessionBusy {
            camera.isLiveFrameProcessingEnabled = false
            camera.stopSession()
        } else {
            syncSubsystemPowerStates()
        }
    }

    public func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            syncSubsystemPowerStates()
            if isCameraViewVisible && !camera.isRunning && !(showingLibrary || showingSettings || showingLUTStudio) {
                camera.startSession()
            }
        case .background:
            if videoEngine.isRecording || activeCaptureOperation == .videoRecording {
                finalizeActiveCaptureForInterruption(reason: videoEngine.isRecording ? "App moved to background · Saving recording" : "Recording start cancelled (backgrounded)")
            } else if activeCaptureOperation == .focusStack {
                cancelFocusStack()
            } else if isLongExposureActive {
                finalizeLongExposure()
            } else if isAstroCapturing {
                finalizeAstroCapture()
            } else if isPanoramaCapturing {
                stopPanoramaCapture(preserveExistingToast: true)
            }
            motion.stop()
            camera.isHistogramEnabled = false
            camera.isLiveFrameProcessingEnabled = false
            camera.setSuspendedForOverlay(true)
        case .inactive:
            break
        @unknown default:
            break
        }
    }

    public func finalizeActiveCaptureForInterruption(reason: String) {
        showToast(reason)
        if videoEngine.isRecording {
            stopActiveVideoRecording()
        } else if activeCaptureOperation == .videoRecording {
            // Cancel pending start awaiting format confirmation so UI never sticks in .videoRecording!
            pendingVideoStart.cancel()
            activeCaptureOperation = .idle
            syncSubsystemPowerStates()
        } else if activeCaptureOperation == .focusStack {
            cancelFocusStack()
        } else if isLongExposureActive {
            finalizeLongExposure()
        } else if isAstroCapturing {
            finalizeAstroCapture()
        } else if isPanoramaCapturing {
            stopPanoramaCapture(preserveExistingToast: true)
        }
    }

    /// Pushes current persisted/reset hardware preferences directly to `AGCameraEngine`
    /// so startup and Reset All always leave the real camera matching the UI!
    public func applyHardwareSettingsToCamera() {
        camera.setMirrorFrontCamera(settings.mirrorFrontCamera)
        camera.setVideoStabilizationEnabled(settings.videoStabilizationEnabled)
        camera.setSmartFramingEnabled(settings.centerStage.smartFramingEnabled)
        if settings.centerStage.fullSquareSensor {
            settings.aspectRatio = .oneOne
            camera.applyDynamicAspectRatio(.oneOne)
        } else {
            camera.applyDynamicAspectRatio(settings.aspectRatio)
        }
    }

    public func onDisappear() {
        onCameraViewDisappear()
    }

    /// STRICT POWER & GPU GATE: Every module that is OFF consumes ZERO GPU/CPU/ISP/CoreMotion resources.
    /// NEVER suspends `AVCaptureSession` during any active capture operation!
    public func syncSubsystemPowerStates() {
        let overlayOpen = showingLibrary || showingSettings || showingLUTStudio
        let hasActiveCapture = isCaptureSessionBusy
        camera.setSuspendedForOverlay(overlayOpen && !hasActiveCapture)

        // CoreMotion only runs when Horizon Level is toggled ON or in Astro mode (never on stock idle!)
        if isCameraViewVisible && !overlayOpen && (settings.overlays.showLevel || selectedMode == .astro) {
            motion.start()
        } else {
            motion.stop()
        }

        // Only enable hardware depth streaming for native Portrait mode.
        // Turning on hardware depth during Photo/HDR/Night Sight switches physical back lenses
        // to the virtual `.builtInTripleCamera`, which disables genuine 14-bit Bayer RAW!
        // StylePortCore (`IGStyles3Bridge`) estimates people/skin mattes on export without needing hardware depth.
        let config = settings.renderConfig
        let wantsHardwareDepth = (selectedMode == .portrait || config.portrait.isEnabled) && selectedMode != .nightSight
        let needsDepth = !overlayOpen && wantsHardwareDepth
        camera.setDepthStreamEnabled(needsDepth)

        // CPU Histogram YUV scan only runs when Histogram toggle is ON, viewfinder is visible, and pressure is safe
        let pressureCritical = camera.systemPressureLevel == .critical || camera.systemPressureLevel == .shutdown
        camera.isHistogramEnabled = isCameraViewVisible && !overlayOpen && settings.overlays.showHistogram && !pressureCritical

        // Live GPU preview frame pipeline ONLY runs when preview effects, overlays, stacking, or baked video effects need pixels!
        // Opening Settings/LUT sheet mid-recording MUST NOT freeze video or drop audio/video sync!
        let needsStack = isLongExposureActive || isAstroCapturing || isPanoramaCapturing
        let bakeEffectsToVideo = videoEngine.isRecording && settings.applyEffectsToVideo && (settings.renderConfig.hasAnyActiveProcessing || settings.videoLiveBeautyEnabled)
        let needsGPU = needsStack || bakeEffectsToVideo || (!overlayOpen && settings.needsGPUViewfinder)

        camera.isVideoFrameDeliveryEnabled = videoEngine.isRecording && !bakeEffectsToVideo
        camera.isLiveFrameProcessingEnabled = needsGPU

        let longExpInt = max(0.22, settings.longExposureDurationSeconds / 24.0)
        let astroInt = max(0.25, settings.astroMaxSeconds / 36.0)
        let cfgSnap = settings.renderConfig
        let thermalSnap = AGCameraEngine.effectiveThermalState(thermal: camera.thermalState, pressure: camera.systemPressureLevel)
        let cmpSnap = isBeforeAfterComparing
        let beautyVideoOn = settings.videoLiveBeautyEnabled
        let leActive = isLongExposureActive
        let astroActive = isAstroCapturing
        let recActive = videoEngine.isRecording
        let activeTok = astroActive ? astroToken : (leActive ? longExposureToken : nil)

        withPipelineState { st in
            st.activeLiveCaptureStacking = leActive || astroActive
            st.isLongExp = leActive
            st.isAstro = astroActive
            st.longExpInterval = longExpInt
            st.astroInterval = astroInt
            st.activeStackToken = activeTok
            st.activeVideoRecording = recActive
            st.activeBakeVideoEffects = bakeEffectsToVideo
            st.videoLiveBeautyEnabled = beautyVideoOn
            st.latestConfig = cfgSnap
            st.latestThermal = thermalSnap
            st.isBeforeAfter = cmpSnap
            if !needsGPU {
                st.cachedSkinMask = nil
            }
        }

        if !needsGPU {
            previewCIImage = nil
        }
    }

    private func wireCallbacks() {
        // Keep power states automatically in sync whenever settings change
        settings.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    self?.syncSubsystemPowerStates()
                }
            }
            .store(in: &configCancellables)

        // Proactively throttle preview GPU/histogram load as AVCaptureDevice.systemPressureState rises
        camera.$systemPressureLevel
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] level in
                guard let self else { return }
                self.syncSubsystemPowerStates()
                if level == .shutdown {
                    self.showToast("Camera cooling required · System pressure critical")
                } else if level == .critical {
                    self.showToast("High camera pressure · Throttling preview load")
                } else if level == .serious {
                    self.showToast("Camera warming · Lowering preview load")
                }
            }
            .store(in: &configCancellables)

        videoEngine.onWriterFailure = { [weak self] msg in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.showToast("Recording error: \(msg)")
                if self.videoEngine.isRecording {
                    self.stopActiveVideoRecording()
                }
            }
        }

        camera.callbacks.setLifecycleHandler { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch event {
                case .interrupted(let reason):
                    if self.isCaptureSessionBusy {
                        self.finalizeActiveCaptureForInterruption(reason: "Interrupted: \(reason)")
                    }
                case .interruptionEnded:
                    let overlayOpen = self.showingLibrary || self.showingSettings || self.showingLUTStudio
                    if self.isCameraViewVisible && !overlayOpen && !self.camera.isRunning {
                        self.camera.startSession()
                    }
                case .runtimeError(let err):
                    if self.isCaptureSessionBusy {
                        self.finalizeActiveCaptureForInterruption(reason: "Camera error: \(err)")
                    } else {
                        self.showToast("Camera error: \(err)")
                    }
                    let overlayOpen = self.showingLibrary || self.showingSettings || self.showingLUTStudio
                    self.camera.recoverFromRuntimeError(allowStart: self.isCameraViewVisible && !overlayOpen) { [weak self] msg in
                        Task { @MainActor [weak self] in
                            self?.showToast(msg)
                        }
                    }
                }
            }
        }

        camera.callbacks.setDepthFrameHandler { [weak self] depthData, _ in
            guard let self else { return }
            let rawDepth = AGPortraitEngine.depthImage(from: depthData, targetSize: CGSize(width: 480, height: 640))
            let normDepth = AGPortraitEngine.normalizedDisparityImage(from: depthData, targetSize: CGSize(width: 480, height: 640))
            self.withPipelineState { st in
                st.cachedDepthMap = rawDepth
                st.cachedNormalizedDepthMap = normDepth
            }
        }

        camera.callbacks.setAudioSampleHandler { [weak self] sample in
            guard let self else { return }
            guard self.withPipelineState({ $0.activeVideoRecording }) else { return }
            self.videoEngine.appendAudioSample(sample)
        }

        camera.callbacks.setRawVideoSampleHandler { [weak self] pixelBuffer, pts in
            guard let self else { return }
            let shouldSend = self.withPipelineState { $0.activeVideoRecording && !$0.activeBakeVideoEffects }
            guard shouldSend else { return }
            self.videoEngine.appendVideoFrame(pixelBuffer, presentationTime: pts)
        }

        camera.callbacks.setVideoFrameHandler { [weak self] pixelBuffer, pts in
            guard let self else { return }
            let pixelBufferBox = IGSendablePixelBuffer(pixelBuffer)

            // Bounded FIFO queue (max 4 in-flight frames) for opt-in baked video effects;
            // explicitly counts & logs any overflow drop instead of silently pretending full FPS!
            enum BakeDecision {
                case skip
                case overflow
                case enqueue(config: AGRenderConfiguration, comparing: Bool, skinMask: CIImage?, depthMap: CIImage?, normalizedDepthMap: CIImage?, liveBeauty: Bool)
            }
            var shouldLogDrop = false
            let decision = self.withPipelineState { st -> BakeDecision in
                guard st.activeVideoRecording && st.activeBakeVideoEffects else { return .skip }
                guard st.pendingVideoBakeFrames < Self.maxPendingVideoBakeFrames else {
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - st.lastBakeDropLogTime >= 1.5 {
                        st.lastBakeDropLogTime = now
                        shouldLogDrop = true
                    }
                    return .overflow
                }
                st.pendingVideoBakeFrames += 1
                return .enqueue(config: st.latestConfig, comparing: st.isBeforeAfter, skinMask: st.cachedSkinMask, depthMap: st.cachedDepthMap, normalizedDepthMap: st.cachedNormalizedDepthMap, liveBeauty: st.videoLiveBeautyEnabled)
            }
            switch decision {
            case .skip:
                break
            case .overflow:
                self.videoEngine.recordBakeQueueDrop()
                if shouldLogDrop {
                    AGLogger.video.warning("Baked video queue full (max \(Self.maxPendingVideoBakeFrames)); dropped frame to bound memory.")
                }
            case .enqueue(let cfgIn, let comparing, let skinMask, let depthMap, let normDepthMap, let liveBeauty):
                self.videoBakeQueue.async { [weak self, pixelBufferBox] in
                    guard let self else { return }
                    autoreleasepool {
                        var cfg = cfgIn
                        if liveBeauty && !cfg.beauty.isEnabled {
                            cfg.beauty.apply(preset: .natural)
                        }
                        // Fast zero-copy path when no effect actually needs Core Image work
                        if comparing || !cfg.hasAnyActiveProcessing {
                            // Keep the in-flight budget reserved until MainActor submits this
                            // frame to the writer's serial queue.
                            Task { @MainActor [weak self, pixelBufferBox] in
                                guard let self else { return }
                                self.videoEngine.appendVideoFrame(pixelBufferBox.value, presentationTime: pts)
                                self.withPipelineState { st in
                                    st.pendingVideoBakeFrames = max(0, st.pendingVideoBakeFrames - 1)
                                }
                            }
                            return
                        }
                        let fullCI = CIImage(cvPixelBuffer: pixelBufferBox.value)
                        let outCI = self.pipeline.process(
                            fullCI,
                            configuration: cfg,
                            skinMask: skinMask,
                            depthMap: depthMap,
                            normalizedDepthMap: normDepthMap,
                            isFinalCapture: false
                        )
                        let outputBox = IGSendableCIImage(outCI)
                        Task { @MainActor [weak self, pixelBufferBox, outputBox] in
                            guard let self else { return }
                            self.videoEngine.appendVideoCIImage(outputBox.value, sourceBuffer: pixelBufferBox.value, presentationTime: pts)
                            self.withPipelineState { st in
                                st.pendingVideoBakeFrames = max(0, st.pendingVideoBakeFrames - 1)
                            }
                        }
                    }
                }
            }

            // Lock-synchronized preview busy flag (zero cross-queue race!)
            let snap = self.withPipelineState { st -> (config: AGRenderConfiguration, thermal: ProcessInfo.ThermalState, comparing: Bool, shouldAccumulate: Bool, isAstro: Bool, minInterval: Double, stackToken: UUID?, skinMask: CIImage?, depthMap: CIImage?, normalizedDepthMap: CIImage?)? in
                guard !st.isPreviewBusy else { return nil }
                st.isPreviewBusy = true
                let interval = st.isAstro ? st.astroInterval : st.longExpInterval
                return (st.latestConfig, st.latestThermal, st.isBeforeAfter, st.activeLiveCaptureStacking, st.isAstro, interval, st.activeStackToken, st.cachedSkinMask, st.cachedDepthMap, st.cachedNormalizedDepthMap)
            }
            guard let s = snap else { return }

            self.previewQueue.async { [weak self, pixelBufferBox] in
                guard let self else { return }
                defer { self.withPipelineState { $0.isPreviewBusy = false } }

                autoreleasepool {
                    let fullCI = CIImage(cvPixelBuffer: pixelBufferBox.value)
                    let fullMaxEdge = max(fullCI.extent.width, fullCI.extent.height)

                    // Per-session Panorama accounting: late renders strictly affect ONLY their own sessionID!
                    if let panoSessionID = self.panoramaTracker.claimPendingFrame() {
                        var rendered: CIImage? = nil
                        if fullMaxEdge > 0 {
                            let pScale = min(1.0, 3840.0 / fullMaxEdge)
                            let panoCI = pScale < 1.0 ? fullCI.transformed(by: CGAffineTransform(scaleX: pScale, y: pScale)) : fullCI
                            if let cg = self.renderer.renderToCGImage(panoCI) {
                                rendered = CIImage(cgImage: cg)
                            }
                        }
                        if let acceptedCount = self.panoramaTracker.completeRenderAndStore(sessionID: panoSessionID, frame: rendered) {
                            Task { @MainActor [weak self] in
                                guard let self, self.isPanoramaCapturing, self.activePanoramaSessionID == panoSessionID else { return }
                                self.panoramaFramesCount = max(self.panoramaFramesCount, acceptedCount)
                                AGHaptics.tick()
                            }
                        }
                    }

                    // Duration-spaced Long Exposure / Astro high-res frame grab tagged with unique session token
                    if s.shouldAccumulate, let tok = s.stackToken, fullMaxEdge > 0 {
                        let shouldGrab = self.withPipelineState { st -> Bool in
                            let now = CFAbsoluteTimeGetCurrent()
                            guard now - st.lastStackCaptureTime >= s.minInterval else { return false }
                            st.lastStackCaptureTime = now
                            return true
                        }
                        if shouldGrab {
                            let sScale = min(1.0, 2560.0 / fullMaxEdge)
                            let stackCI = sScale < 1.0 ? fullCI.transformed(by: CGAffineTransform(scaleX: sScale, y: sScale)) : fullCI
                            if let cg = self.renderer.renderToCGImage(stackCI) {
                                let ownedCI = CIImage(cgImage: cg)
                                Task { @MainActor [weak self] in
                                    guard let self else { return }
                                    if s.isAstro {
                                        self.handleAstroFrame(ownedCI, token: tok)
                                    } else {
                                        self.handleLongExposureFrame(ownedCI, token: tok)
                                    }
                                }
                            }
                        }
                    }

                    // Cap live GPU preview to max 960px (and downscale further under heat) so A19 Pro stays cool!
                    var ci = fullCI
                    let targetEdge = 960.0 * Double(AGMetalRenderer.thermalPreviewScale(for: s.thermal))
                    if fullMaxEdge > targetEdge && fullMaxEdge > 0 {
                        let scale = CGFloat(targetEdge / fullMaxEdge)
                        ci = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                    }

                    // Throttled background Vision face/skin mask (max ~2.5 Hz at 384px — NEVER on MainActor!)
                    let beautyActive = s.config.beauty.hasActiveEffect ||
                        (s.config.style.texturePreset == .softSkin && s.config.style.textureIntensity > 0.05)
                    if beautyActive && s.thermal != .critical {
                        let startVision = self.withPipelineState { st -> Bool in
                            let now = CFAbsoluteTimeGetCurrent()
                            guard !st.isVisionBusy && (now - st.lastVisionTimestamp) >= 0.40 else { return false }
                            st.isVisionBusy = true
                            st.lastVisionTimestamp = now
                            return true
                        }
                        if startVision {
                            let vScale = min(1.0, 384.0 / max(ci.extent.width, ci.extent.height, 1.0))
                            let smallCI = ci.transformed(by: CGAffineTransform(scaleX: vScale, y: vScale))
                            let extent = ci.extent
                            self.visionQueue.async { [weak self] in
                                guard let self else { return }
                                defer { self.withPipelineState { $0.isVisionBusy = false } }
                                autoreleasepool {
                                    if let cg = self.renderer.renderToCGImage(smallCI) {
                                        let rawMask = self.skinEngine.buildSkinRegions(
                                            for: cg,
                                            includePersonSegmentation: false,
                                            renderer: self.renderer
                                        ).skinMask
                                        if let rawMask {
                                            let sx = extent.width / max(rawMask.extent.width, 1)
                                            let sy = extent.height / max(rawMask.extent.height, 1)
                                            let scaledMask = rawMask.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                                            self.withPipelineState { $0.cachedSkinMask = scaledMask }
                                        }
                                    }
                                }
                            }
                        }
                    } else if !beautyActive {
                        self.withPipelineState { $0.cachedSkinMask = nil }
                    }

                    let outCI: CIImage
                    if s.comparing || !s.config.hasAnyActiveProcessing {
                        outCI = ci
                    } else {
                        outCI = self.pipeline.process(
                            ci,
                            configuration: s.config,
                            skinMask: s.skinMask,
                            depthMap: s.depthMap,
                            normalizedDepthMap: s.normalizedDepthMap,
                            isFinalCapture: false
                        )
                    }

                    Task { @MainActor [weak self] in
                        self?.previewCIImage = outCI
                    }
                }
            }
        }
    }

    public var isCaptureSessionBusy: Bool {
        activeCaptureOperation.blocksCameraChanges || videoEngine.isRecording || videoEngine.isFinishing
    }

    public func switchMode(_ mode: AGCameraMode) {
        guard AGCameraMode.primaryModes.contains(mode), mode != selectedMode else { return }
        guard !isCaptureSessionBusy else {
            showToast("Stop current capture before switching modes.")
            AGHaptics.error()
            return
        }
        let wasVideo = (selectedMode == .video)
        selectedMode = mode
        AGHaptics.detent()
        if wasVideo && mode != .video {
            // Restore full-resolution still-photo format when exiting Video mode!
            camera.restoreStillPhotoFormat()
        }
        // Keep Portrait enabled when entering Night Sight so Portrait + Night Sight works together.
        if mode != .portrait && mode != .nightSight {
            settings.renderConfig.portrait.isEnabled = false
        }
        switch mode {
        case .portrait:
            break
        case .nightSight:
            settings.renderConfig.processingMode = .smartHDR
            settings.renderConfig.hdrLevel = .strong
            settings.renderConfig.dynamicRangeLevel = .strong
        case .astro:
            settings.renderConfig.processingMode = .smartHDR
            settings.renderConfig.dynamicRangeLevel = .medium
            settings.renderConfig.portrait.isEnabled = false
            showToast(IGAstrophotographyEngine.isTripodSteady(stabilityScore: motion.stabilityScore) ? "Tripod steady · Ready for Astro" : "Hold steady or mount on tripod")
        case .actionPan:
            settings.renderConfig.portrait.isEnabled = false
            showToast("Action Pan · Subject stays sharp")
        case .macro:
            if let uw = camera.capabilityReport.availableLenses.first(where: { $0.focalLengthMM < 18 }) {
                camera.selectLens(uw)
            }
            settings.renderConfig.portrait.isEnabled = false
        case .video:
            camera.applyVideoColorProfile(settings.videoColorProfile, resolution: settings.videoResolution, fps: settings.videoFPS, stabilizationEnabled: settings.videoStabilizationEnabled)
            settings.renderConfig.portrait.isEnabled = false
        case .photo, .longExposure, .panorama:
            settings.renderConfig.portrait.isEnabled = false
        }
    }

    // MARK: Primary Shutter Action

    public func triggerShutter() {
        // Always prioritize stopping/cancelling active operations regardless of selectedMode!
        switch activeCaptureOperation {
        case .videoRecording:
            toggleVideoRecording()
            return
        case .focusStack:
            cancelFocusStack()
            return
        case .longExposure:
            toggleLongExposureCapture()
            return
        case .astro:
            toggleAstroCapture()
            return
        case .panorama:
            togglePanoramaCapture()
            return
        case .stillCapture, .videoFinishing:
            return
        case .idle:
            break
        }
        switch selectedMode {
        case .video:
            toggleVideoRecording()
        case .longExposure:
            toggleLongExposureCapture()
        case .astro:
            toggleAstroCapture()
        case .panorama:
            togglePanoramaCapture()
        default:
            Task { await performStillCapture() }
        }
    }

    public func performStillCapture() async {
        guard activeCaptureOperation == .idle else { return }
        activeCaptureOperation = .stillCapture
        if settings.timerSeconds > 0 {
            for sec in stride(from: settings.timerSeconds, through: 1, by: -1) {
                countdownRemaining = sec
                AGHaptics.softTap()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            countdownRemaining = 0
        }

        isCapturing = true
        AGHaptics.shutter()
        defer {
            isCapturing = false
            if activeCaptureOperation == .stillCapture {
                activeCaptureOperation = .idle
            }
        }

        do {
            // Single centralized capture configuration shared across capture, processing, and saving
            let cap = settings.currentCaptureConfiguration(mode: selectedMode, flashMode: camera.flashMode)
            let config = cap.renderConfig
            let supportedDims = camera.currentSupportedMaxPhotoDimensions()
            let wantsPortrait = (cap.mode == .portrait || config.portrait.isEnabled)
            let wantsAppleSoftSkin = config.beauty.retouchPreset == .appleSoftSkin
            // Apple Portrait depth and Apple Soft Skin / Styles 3 metadata require a processed HEIF.
            // Do not let a JPEG preference silently discard Apple's native editing controls.
            let captureFormat: AGCaptureFormat = (wantsPortrait || wantsAppleSoftSkin) ? .heif : cap.format
            if wantsPortrait && cap.format != .heif {
                showToast("Portrait uses HEIF to preserve Apple's native depth data.")
            } else if wantsAppleSoftSkin && cap.format != .heif {
                showToast("Apple Soft Skin uses HEIF so Photos can retain its native editing data.")
            }
            if wantsAppleSoftSkin && cap.livePhotoEnabled {
                showToast("Apple Soft Skin is available on still photos; turn off Live Photo.")
                return
            }
            // Shalielie currently ports still-photo HEIC metadata only. Do not
            // attach still-only style metadata to a Live Photo whose paired MOV
            // has not been given the matching native style tracks.
            let wantsStyles3 = cap.autoUnlockStyles3 && !cap.livePhotoEnabled
            if cap.autoUnlockStyles3 && cap.livePhotoEnabled {
                showToast("Styles 3 is skipped for Live Photos; use a still photo for Apple Photos editing.")
            }

            // Stage 1: Capture source (single frame OR selected multi-frame HDR path).
            var primaryCaptured: AGCapturedFrameData?
            var hdrFusedCI: CIImage?
            var hdrCountLabel = ""
            var hdrGroupLabel: String?

            let pressureLevel = camera.systemPressureLevel
            let thermalState = ProcessInfo.processInfo.thermalState
            let shouldThrottleBracket =
                pressureLevel == .serious || pressureLevel == .critical || pressureLevel == .shutdown ||
                thermalState == .serious || thermalState == .critical
            if shouldThrottleBracket &&
                (config.resolvedHDRCaptureStrategy == .photonRaw || config.resolvedHDRCaptureStrategy == .opcamera) &&
                config.hdrLevel != .off {
                lastCaptureNotice = "Multi-frame HDR skipped because the camera or device is under thermal pressure. Captured a single frame."
                showToast(lastCaptureNotice ?? "Thermal pressure: using a single-frame capture.")
            }

            let selectedHDREngine = config.resolvedHDRCaptureStrategy
            if cap.mode == .nightSight && !shouldThrottleBracket {
                let isFront = (camera.activePosition == .front)
                var previousFrontBias: Float? = nil
                if isFront {
                    let boostedBias = min(camera.maxExposureBias, max(Float(2.5), camera.exposureBias + 2.0))
                    previousFrontBias = await camera.setExposureBiasAndWait(boostedBias)
                }
                let nightFrames: [AGCapturedFrameData]
                do {
                    nightFrames = try await captureEngine.captureNightSightBurst(
                        preferRAW: !isFront,
                        supportedDimensions: supportedDims
                    )
                } catch {
                    nightFrames = []
                    lastCaptureNotice = "Night Sight burst fallback: \(error.localizedDescription)"
                }
                if let restoreBias = previousFrontBias {
                    _ = await camera.setExposureBiasAndWait(restoreBias)
                }
                if !nightFrames.isEmpty {
                    primaryCaptured = nightFrames[nightFrames.count / 2]
                    if !isFront, let fusedRAW = photonHDREngine.fuseRAWBracket(nightFrames, level: .strong) {
                        hdrFusedCI = fusedRAW.image
                        hdrCountLabel = " · Night Sight RAW \(fusedRAW.fusedFrameCount)f"
                        hdrGroupLabel = "Night Sight RAW (\(fusedRAW.fusedFrameCount) frames)"
                    } else {
                        let processedFrames = nightFrames.compactMap {
                            $0.processedData.flatMap { CIImage(data: $0, options: [.applyOrientationProperty: true]) }
                        }
                        if processedFrames.count >= 2 {
                            var nsOpts = AGHDRFusionOptions(level: .strong)
                            nsOpts.enableAlignment = true
                            nsOpts.enableGhostRejection = true
                            nsOpts.naturalToneMappingStrength = 0.72
                            if let fused = hdrEngine.fuseFrames(processedFrames, options: nsOpts) {
                                hdrFusedCI = fused.image
                                hdrCountLabel = " · Night Sight \(fused.fusedFrameCount)f"
                                hdrGroupLabel = "Night Sight (\(fused.fusedFrameCount) frames)"
                            }
                        }
                    }
                }
            } else if selectedHDREngine == .photonRaw && config.hdrLevel != .off && !shouldThrottleBracket {
                // RAW burst fusion currently targets the main Photo capture path only.
                // Portrait depth and Live Photo have separate auxiliary-resource requirements.
                if !(cap.mode == .photo && !wantsPortrait && !cap.livePhotoEnabled) {
                    showToast("Photon HDR requires Photo mode, a still capture, and Portrait turned off. Using the normal capture path.")
                    if cap.mode == .photo && cap.livePhotoEnabled {
                        lastCaptureNotice = "Photon HDR was skipped to preserve Live Photo video."
                    }
                } else {
                    if cap.resolution != .standard12MP {
                        showToast("Photon HDR uses a 12MP RAW bracket for memory safety.")
                    }
                    let bracketFrames: [AGCapturedFrameData]
                    do {
                        bracketFrames = try await captureEngine.captureExposureBracket(
                            frameCount: 3,
                            spreadEV: config.hdrLevel.bracketSpreadEV,
                            preferRAW: true,
                            resolution: .standard12MP,
                            supportedDimensions: supportedDims
                        )
                    } catch {
                        // A lens/active format may advertise no supported bracket at all.
                        // Preserve shutter usability by falling through to a single capture.
                        bracketFrames = []
                        lastCaptureNotice = "Photon HDR unavailable: \(error.localizedDescription). Captured a single photo instead."
                        showToast(lastCaptureNotice ?? "Photon HDR unavailable. Captured a single photo instead.")
                    }
                    let midIdx = bracketFrames.count / 2
                    if !bracketFrames.isEmpty {
                        primaryCaptured = bracketFrames[midIdx]
                    }

                    if let fused = photonHDREngine.fuseRAWBracket(bracketFrames, level: config.hdrLevel) {
                        hdrFusedCI = fused.image
                        hdrCountLabel = " · Photon RAW HDR \(fused.fusedFrameCount)f"
                        if fused.usedBayerMosaicMerge {
                            hdrGroupLabel = "Photon HDR · Bayer RAW mosaic (\(fused.fusedFrameCount) frames)"
                        } else {
                            hdrGroupLabel = "Photon HDR · RAW-developed compatibility fallback (\(fused.fusedFrameCount) frames)"
                            showToast("This camera path did not provide a supported Bayer pixel buffer; Photon HDR developed the DNG frames before fusion.")
                        }
                    } else {
                        // Some lenses/front-camera configurations expose no Bayer RAW bracket.
                        // Fall back explicitly to processed-frame fusion, never label it RAW HDR.
                        let processedFrames = bracketFrames.compactMap {
                            $0.processedData.flatMap { CIImage(data: $0, options: [.applyOrientationProperty: true]) }
                        }
                        if processedFrames.count >= 2,
                           let fused = hdrEngine.fuseFrames(processedFrames, options: AGHDRFusionOptions(level: config.hdrLevel)) {
                            hdrFusedCI = fused.image
                            hdrCountLabel = " · Processed HDR fallback \(fused.fusedFrameCount)f"
                            hdrGroupLabel = "Processed HDR fallback (Bayer RAW unavailable)"
                            showToast("Bayer RAW unavailable on this camera path; used processed-frame HDR instead.")
                        } else {
                            showToast("Photon HDR could not develop a RAW burst. Saving the centre exposure.")
                        }
                    }
                }
            } else if selectedHDREngine == .opcamera && config.hdrLevel != .off && !shouldThrottleBracket && !cap.format.isRAW && !wantsPortrait && !cap.livePhotoEnabled {
                // Existing OPcamera processed-frame HDR path, retained as a separate choice.
                // Limit 48MP brackets to 24MP to avoid multi-frame memory spikes.
                let bracketRes: AGResolutionPreference = (cap.resolution == .max48MP) ? .balanced24MP : cap.resolution
                if cap.resolution == .max48MP {
                    showToast("OPcamera HDR bracket capped at 24MP for memory safety.")
                }
                let bracketFrames = try await captureEngine.captureExposureBracket(
                    frameCount: cap.exposureBracketCount,
                    spreadEV: config.hdrLevel.bracketSpreadEV,
                    preferRAW: false,
                    resolution: bracketRes,
                    supportedDimensions: supportedDims
                )
                let midIdx = bracketFrames.count / 2
                if !bracketFrames.isEmpty {
                    primaryCaptured = bracketFrames[midIdx]
                }
                let ciFrames = bracketFrames.compactMap { $0.processedData.flatMap { CIImage(data: $0, options: [.applyOrientationProperty: true]) } }
                if ciFrames.count >= 2,
                   let fused = hdrEngine.fuseFrames(ciFrames, options: AGHDRFusionOptions(level: config.hdrLevel)) {
                    hdrFusedCI = fused.image
                    hdrCountLabel = " · HDR \(fused.fusedFrameCount)f"
                    hdrGroupLabel = "OPcamera HDR (\(fused.fusedFrameCount) frames)"
                }
            }

            if primaryCaptured == nil {
                primaryCaptured = try await captureEngine.capturePhoto(
                    format: captureFormat,
                    resolution: cap.resolution,
                    flashMode: cap.flashMode,
                    livePhoto: cap.livePhotoEnabled,
                    zeroShutterLag: cap.zeroShutterLag,
                    enableDepth: wantsPortrait,
                    embedSemanticMattes: wantsStyles3 || wantsAppleSoftSkin || config.beauty.hasActiveEffect || config.style.texturePreset == .softSkin,
                    supportedDimensions: supportedDims
                )
            }

            guard let captured = primaryCaptured else {
                showToast("No image data returned by camera.")
                return
            }

            if captured.wasFallbackFromRAW, let note = captured.fallbackExplanation {
                lastCaptureNotice = note
                showToast(note)
            }

            let originalData = captured.rawDNGData ?? captured.processedData ?? Data()

            // Stage 2: Native unbaked HEIC fast path (preserves REAL HDR gain map, depth/PortraitEffectsMatte
            // for Apple Photos editable Depth `ƒ` slider, AND native Styles 2/3 metadata!)
            let nonPortraitSoftwareEdits =
                (config.processingMode != .stockOff) ||
                config.dynamicRangeLevel != .off ||
                abs(config.toneFusionRecoverHighlights) > 0.005 ||
                abs(config.toneFusionLiftShadows) > 0.005 ||
                abs(config.dualExposureHighlights) > 0.005 ||
                abs(config.dualExposureShadows) > 0.005 ||
                config.style.hasActiveEffect ||
                config.grading.hasActiveEffect ||
                config.beauty.hasActiveEffect ||
                !config.activeLUTs.isEmpty

            // Native Portrait remains unbaked: aperture/focus editing belongs to Apple Photos'
            // AVFoundation depth data. This flag stays false until a real, separately tested
            // software Portrait renderer exists; never infer that a saved recipe blurred pixels.
            let portraitCustomEffects = wantsPortrait && AGPortraitEngine.requiresSoftwareRender(for: config.portrait)

            // Round-6 fix: inspect ACTUAL EXIF-oriented captured still photo dimensions (NOT video preview size!)
            let actualPhotoSize: CGSize? = captured.processedData.flatMap { AGCaptureEngine.imageDimensions(from: $0) }
                ?? captured.rawDNGData.flatMap { AGCaptureEngine.imageDimensions(from: $0) }
            let cropNeedsSoftware: Bool
            if let sz = actualPhotoSize, sz.height > 0 {
                cropNeedsSoftware = abs(Double(sz.width / sz.height) - cap.aspectRatio.ratio) > 0.025
            } else {
                cropNeedsSoftware = false
            }

            let needsSoftwarePixelPipeline =
                hdrFusedCI != nil ||
                nonPortraitSoftwareEdits ||
                portraitCustomEffects ||
                cropNeedsSoftware ||
                captured.rawDNGData != nil ||
                cap.mode == .nightSight ||
                cap.mode == .actionPan ||
                (camera.activePosition == .front && cap.upscaleFrontTo24MP) ||
                captured.formatUsed == .tiff ||
                captured.formatUsed == .jpeg

            if !needsSoftwarePixelPipeline, let nativeHEIC = captured.processedData {
                var saveData = nativeHEIC
                var s3Note = ""
                var grpLabel: String? = wantsPortrait ? "Native Portrait (Depth)" : nil
                if wantsStyles3 {
                    do {
                        let patched = try styles3Bridge.unlockStyles3(
                            heicData: nativeHEIC,
                            analyzePhoto: true,
                            detectPeople: true,
                            allowSDR: true
                        )
                        saveData = patched.data
                        grpLabel = wantsAppleSoftSkin
                            ? "Apple Soft Skin (Photos)"
                            : (wantsPortrait ? "Portrait + Styles 3" : "Styles 3 (\(patched.modeLabel))")
                        s3Note = wantsAppleSoftSkin ? " · Apple Soft Skin" : " · Styles 3"
                        lastStyles3Status = wantsAppleSoftSkin
                            ? "Apple Soft Skin metadata ready. Open Photos → Edit → Styles → Customize → Texture → Soft Skin."
                            : "OK (\(patched.modeLabel)): \(patched.textureSummary)"
                    } catch {
                        s3Note = " · S3 failed"
                        lastStyles3Status = "Styles 3 error: \(error.localizedDescription)"
                    }
                }
                let metaSummary = AGRAWEngine.inspectMetadata(data: nativeHEIC)
                let saved = try await library.saveCapture(
                    renderedData: saveData,
                    originalData: nativeHEIC,
                    rawData: nil,
                    format: .heif,
                    livePhotoMovieURL: captured.livePhotoMovieURL,
                    lensLabel: camera.activePhysicalCameraName,
                    metadata: metaSummary,
                    recipe: config,
                    groupLabel: grpLabel
                )
                let label = wantsAppleSoftSkin
                    ? "Saved Apple Soft Skin HEIF"
                    : (wantsPortrait ? "Saved Portrait HEIF (Depth intact)" : "Saved Native HEIF")
                let vaultSuffix = vaultStatusSuffix(for: saved, separator: " ", wrapParens: true)
                let editHint = wantsAppleSoftSkin ? " · Photos → Edit → Styles → Texture → Soft Skin" : ""
                showToast("\(label)\(s3Note)\(editHint)\(vaultSuffix)")
                AGHaptics.success()
                return
            }

            // Stage 3: Unified software pipeline for pixel-changing operations (HDR+, Night Sight,
            // Action Pan, Beauty, Styles, LUTs, RAW/ProRAW, aspect crop and front upscale).
            // Portrait depth is retained as auxiliary data; this pipeline does not bake simulated bokeh.
            let sourceCI: CIImage?
            if let fused = hdrFusedCI {
                sourceCI = fused
            } else if let raw = captured.rawDNGData {
                let rawSettings = config.processingMode == .pure
                    ? AGRAWDevelopmentSettings.forPure(intensity: config.processingIntensity, lensCorrection: config.lensCorrectionEnabled)
                    : AGRAWDevelopmentSettings.forNatural(intensity: config.processingIntensity, lensCorrection: config.lensCorrectionEnabled)
                sourceCI = rawEngine.developRAW(data: raw, settings: rawSettings)
                    ?? captured.processedData.flatMap { CIImage(data: $0, options: [.applyOrientationProperty: true]) }
            } else {
                sourceCI = captured.processedData.flatMap { CIImage(data: $0, options: [.applyOrientationProperty: true]) }
            }

            guard let inputCI = sourceCI else {
                showToast("Unable to decode captured image.")
                return
            }

            var skinMask = captured.skinMatteCIImage
            var personMask = captured.portraitMatteCIImage
            let hairMask = captured.hairMatteCIImage
            if (config.beauty.hasActiveEffect || config.style.texturePreset == .softSkin || wantsPortrait),
               let srcCG = renderer.renderToCGImage(inputCI) {
                let regions = skinEngine.buildSkinRegions(
                    for: srcCG,
                    semanticSkinMatte: captured.skinMatteCIImage,
                    includePersonSegmentation: wantsPortrait && personMask == nil,
                    renderer: renderer
                )
                skinMask = regions.skinMask ?? skinMask
                personMask = personMask ?? regions.personMask
            }

            let depthCI = captured.depthData.flatMap { AGPortraitEngine.depthImage(from: $0, targetSize: inputCI.extent.size) }
            let normDepthCI = captured.depthData.flatMap { AGPortraitEngine.normalizedDisparityImage(from: $0, targetSize: inputCI.extent.size) }
            var finalCI = pipeline.process(
                inputCI,
                configuration: config,
                skinMask: skinMask,
                depthMap: depthCI,
                normalizedDepthMap: normDepthCI,
                personMask: personMask,
                hairMask: hairMask,
                isFinalCapture: true
            )

            // Night Sight adaptive brightness gain + shadow lift + chroma denoise + halo-free Portrait bokeh
            if cap.mode == .nightSight {
                let nightBoost: Float = (camera.activePosition == .front) ? 1.28 : 1.05
                finalCI = renderer.applyNightSightEnhanceGPU(finalCI, boostStrength: nightBoost) ?? finalCI
                finalCI = renderer.applyChromaDenoiseGPU(finalCI, strength: max(cap.nightDenoiseStrength, 0.55)) ?? finalCI
                if wantsPortrait, let mergedCG = renderer.renderToCGImage(finalCI) {
                    let mergedRegions = skinEngine.buildSkinRegions(
                        for: mergedCG,
                        semanticSkinMatte: nil,
                        includePersonSegmentation: true,
                        renderer: renderer
                    )
                    if let mergedPersonMask = mergedRegions.personMask ?? personMask {
                        var nightPortrait = config.portrait
                        nightPortrait.isEnabled = true
                        finalCI = AGPortraitEngine(renderer: renderer).apply(
                            finalCI,
                            settings: nightPortrait,
                            depthMap: nil,
                            normalizedDepthMap: nil,
                            personMask: mergedPersonMask,
                            hairMask: hairMask,
                            skinMask: mergedRegions.skinMask ?? skinMask
                        )
                    }
                }
            }

            // Action Pan directional background blur
            if cap.mode == .actionPan {
                finalCI = actionPanEngine.apply(finalCI, strength: 0.72, angleDegrees: 0.0)
            }

            // Optional honest 24MP front-sensor upscale when hardware caps native output below 24MP
            var didUpscaleFront = false
            if camera.activePosition == .front && cap.upscaleFrontTo24MP {
                let sr = IGSuperResEngine.upscaleTo24MPIfNeeded(finalCI)
                finalCI = sr.image
                didUpscaleFront = sr.wasUpscaled
                lastFrontResolutionNote = sr.label
            } else if camera.activePosition == .front {
                let mp = Double(finalCI.extent.width * finalCI.extent.height) / 1_000_000.0
                lastFrontResolutionNote = String(format: "Native %.0fMP", mp.rounded())
            }

            let outputFormat: AGCaptureFormat = (captured.formatUsed == .tiff || captured.formatUsed == .jpeg) ? captured.formatUsed : .heif
            // No software Portrait blur stage runs in the current pipeline. Preserve the original
            // depth and Portrait Effects Matte only when no geometry-changing stage misaligns them.
            let portraitStageDidRun = (cap.mode == .nightSight && wantsPortrait)
            let geometryChanged = (hdrFusedCI != nil) || cropNeedsSoftware || didUpscaleFront
            let embedDepthOnOutput = !portraitStageDidRun && !geometryChanged
            guard let finalCG = renderer.renderToCGImage(finalCI),
                  var finalData = AGCaptureEngine.encodeImage(
                      finalCG,
                      as: outputFormat,
                      metadata: captured.metadata,
                      depthData: embedDepthOnOutput ? captured.depthData : nil,
                      portraitEffectsMatte: embedDepthOnOutput ? captured.portraitEffectsMatte : nil
                  ) else {
                showToast("Failed to encode image.")
                return
            }

            var s3Toast = ""
            var groupLbl: String? = hdrGroupLabel ?? (hdrCountLabel.isEmpty ? nil : "Smart HDR\(hdrCountLabel)")
            if wantsStyles3 && outputFormat == .heif {
                do {
                    // Prefer direct HEIC patching when depth was embedded so we don't re-render and strip depth!
                    let patched: IGStyles3BridgeResult
                    if embedDepthOnOutput, let direct = try? styles3Bridge.unlockStyles3(heicData: finalData, analyzePhoto: true, detectPeople: true, allowSDR: true) {
                        patched = direct
                    } else {
                        patched = try styles3Bridge.unlockStyles3FromImage(finalCI, renderer: renderer, metadata: captured.metadata)
                    }
                    finalData = patched.data
                    let stylesGroup = wantsAppleSoftSkin ? "Apple Soft Skin (Photos)" : "Styles 3 (\(patched.modeLabel))"
                    groupLbl = groupLbl.map { "\($0) + \(stylesGroup)" } ?? stylesGroup
                    s3Toast = wantsAppleSoftSkin ? " · Apple Soft Skin" : " · S3"
                    lastStyles3Status = wantsAppleSoftSkin
                        ? "Apple Soft Skin metadata ready. Open Photos → Edit → Styles → Customize → Texture → Soft Skin."
                        : "OK (\(patched.modeLabel)): \(patched.textureSummary)"
                } catch {
                    s3Toast = " · S3 err"
                    lastStyles3Status = "Styles 3 error: \(error.localizedDescription)"
                }
            }

            let metaSummary = AGRAWEngine.inspectMetadata(data: originalData)
            let saved = try await library.saveCapture(
                renderedData: finalData,
                originalData: originalData,
                rawData: captured.rawDNGData,
                format: captured.formatUsed,
                livePhotoMovieURL: captured.livePhotoMovieURL,
                lensLabel: camera.activePhysicalCameraName,
                metadata: metaSummary,
                recipe: config,
                groupLabel: groupLbl
            )
            let badge = captured.rawDNGData != nil ? "DNG + \(outputFormat.rawValue)" : outputFormat.rawValue
            let vaultSuffix = vaultStatusSuffix(for: saved, separator: " ", wrapParens: true)
            let editHint = wantsAppleSoftSkin ? " · Photos → Edit → Styles → Texture → Soft Skin" : ""
            showToast("Saved \(badge)\(hdrCountLabel)\(s3Toast)\(editHint)\(vaultSuffix)")
            AGHaptics.success()
        } catch {
            AGHaptics.error()
            showToast("Capture failed: \(error.localizedDescription)")
        }
    }

    // MARK: Focus Bracketing & Stacking

    public func performFocusStackCapture() async {
        guard activeCaptureOperation == .idle else {
            showToast("Wait for current capture to finish.")
            return
        }
        activeCaptureOperation = .focusStack
        isCapturing = true
        showToast("Capturing \(settings.focusBracketCount) focus frames...")
        let steps = settings.focusBracketCount
        let lensName = camera.activePhysicalCameraName
        let recipe = settings.renderConfig

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.focusStackTask = nil
                self.isCapturing = false
                if self.activeCaptureOperation == .focusStack {
                    self.activeCaptureOperation = .idle
                }
            }
            do {
                let frames = try await self.captureEngine.captureFocusBracket(
                    cameraEngine: self.camera,
                    steps: steps,
                    supportedDimensions: self.camera.currentSupportedMaxPhotoDimensions()
                )
                let ciFrames = frames.compactMap { $0.processedData.flatMap { CIImage(data: $0, options: [.applyOrientationProperty: true]) } }
                guard ciFrames.count >= 2 else {
                    self.showToast("Focus stacking needs at least 2 sharp frames.")
                    return
                }
                let encoded = await Task.detached(priority: .userInitiated) { [panoramaEngine = self.panoramaEngine, renderer = self.renderer] () -> (data: Data, count: Int, downscaled: Bool, width: Int, height: Int)? in
                    guard let stacked = panoramaEngine.focusStack(ciFrames),
                          let cg = renderer.renderToCGImage(stacked.image),
                          let data = AGCaptureEngine.encodeImage(cg, as: .heif) else { return nil }
                    return (
                        data,
                        stacked.sourceFrameCount,
                        stacked.wasDownscaledForMemoryBudget,
                        stacked.outputWidth,
                        stacked.outputHeight
                    )
                }.value
                guard let encoded else {
                    self.showToast("Focus stacking failed.")
                    return
                }
                let saved = try await self.library.saveCapture(
                    renderedData: encoded.data,
                    originalData: encoded.data,
                    rawData: nil,
                    format: .heif,
                    livePhotoMovieURL: nil,
                    lensLabel: lensName,
                    metadata: nil,
                    recipe: recipe,
                    groupLabel: "Focus Stack (\(encoded.count))"
                )
                let vaultSuffix = self.vaultStatusSuffix(for: saved, separator: " · ", wrapParens: false)
                let memoryNote = encoded.downscaled
                    ? " · memory-safe output \(encoded.width)×\(encoded.height)"
                    : ""
                self.showToast("Focus stack saved (\(encoded.count) frames)\(memoryNote)\(vaultSuffix)")
                AGHaptics.success()
            } catch is CancellationError {
                self.showToast("Focus stack cancelled · AF restored")
            } catch {
                self.showToast("Focus stack failed: \(error.localizedDescription)")
            }
        }
        focusStackTask = task
        await task.value
    }

    public func cancelFocusStack() {
        guard activeCaptureOperation == .focusStack else { return }
        focusStackTask?.cancel()
        showToast("Cancelling focus stack…")
    }

    // MARK: Long Exposure (Computational Multi-Frame Stack)

    public func toggleLongExposureCapture() {
        if isLongExposureActive {
            finalizeLongExposure()
        } else {
            guard activeCaptureOperation == .idle else { return }
            longExposureFrames.removeAll()
            longExposureStart = Date()
            longExposureToken = UUID()
            longExposureProgress = 0.0
            isLongExposureActive = true
            activeCaptureOperation = .longExposure
            syncSubsystemPowerStates()
            AGHaptics.detent()
            showToast("Stacking \(settings.longExposureMode.rawValue) (\(Int(settings.longExposureDurationSeconds))s)")
        }
    }

    private func handleLongExposureFrame(_ image: CIImage, token: UUID) {
        guard isLongExposureActive, longExposureToken == token, let start = longExposureStart else { return }
        if longExposureFrames.count < 24 {
            longExposureFrames.append(image)
        }
        let elapsed = Date().timeIntervalSince(start)
        let target = max(1.0, settings.longExposureDurationSeconds)
        longExposureProgress = AGMath.clamp(elapsed / target, min: 0.0, max: 1.0)
        if elapsed >= target {
            finalizeLongExposure()
        }
    }

    private func finalizeLongExposure() {
        guard isLongExposureActive else { return }
        isLongExposureActive = false
        if activeCaptureOperation == .longExposure { activeCaptureOperation = .idle }
        longExposureStart = nil
        longExposureToken = nil
        syncSubsystemPowerStates()
        let frames = longExposureFrames
        let mode = settings.longExposureMode
        let recipe = settings.renderConfig
        let lensName = camera.activePhysicalCameraName
        longExposureFrames.removeAll()
        longExposureProgress = 0.0
        guard !frames.isEmpty else { return }

        Task {
            let encoded = await Task.detached(priority: .userInitiated) { [longExposureEngine, renderer] () -> Data? in
                guard let stacked = longExposureEngine.stackFrames(frames, mode: mode),
                      let cg = renderer.renderToCGImage(stacked) else { return nil }
                return AGCaptureEngine.encodeImage(cg, as: .heif)
            }.value
            guard let data = encoded else {
                showToast("Long exposure stacking failed.")
                return
            }
            do {
                let saved = try await library.saveCapture(
                    renderedData: data,
                    originalData: data,
                    rawData: nil,
                    format: .heif,
                    livePhotoMovieURL: nil,
                    lensLabel: lensName,
                    metadata: nil,
                    recipe: recipe,
                    groupLabel: "Stacked \(mode.rawValue) (\(frames.count)f)"
                )
                let vaultSuffix = vaultStatusSuffix(for: saved, separator: " ", wrapParens: true)
                showToast("Saved \(mode.rawValue) · \(frames.count) stacked frames\(vaultSuffix)")
                AGHaptics.success()
            } catch {
                showToast("Long exposure save failed: \(error.localizedDescription)")
                AGHaptics.error()
            }
        }
    }

    // MARK: Astrophotography (Computational Multi-Frame Stack)

    public func toggleAstroCapture() {
        if isAstroCapturing {
            finalizeAstroCapture()
        } else {
            guard activeCaptureOperation == .idle else { return }
            astroFrames.removeAll()
            astroFramesCount = 0
            astroProgress = 0.0
            astroStart = Date()
            astroToken = UUID()
            isAstroCapturing = true
            activeCaptureOperation = .astro
            syncSubsystemPowerStates()
            AGHaptics.detent()
            showToast("Astrophotography stacking (\(Int(settings.astroMaxSeconds))s)")
        }
    }

    private func handleAstroFrame(_ image: CIImage, token: UUID) {
        guard isAstroCapturing, astroToken == token, let start = astroStart else { return }
        if astroFrames.count < 36 {
            astroFrames.append(image)
            astroFramesCount = astroFrames.count
        }
        let elapsed = Date().timeIntervalSince(start)
        let target = max(4.0, settings.astroMaxSeconds)
        astroProgress = AGMath.clamp(elapsed / target, min: 0.0, max: 1.0)
        if elapsed >= target {
            finalizeAstroCapture()
        }
    }

    private func finalizeAstroCapture() {
        guard isAstroCapturing else { return }
        isAstroCapturing = false
        if activeCaptureOperation == .astro { activeCaptureOperation = .idle }
        astroStart = nil
        astroToken = nil
        syncSubsystemPowerStates()
        let frames = astroFrames
        let recipe = settings.renderConfig
        let lensName = camera.activePhysicalCameraName
        astroFrames.removeAll()
        astroFramesCount = 0
        astroProgress = 0.0
        guard !frames.isEmpty else { return }

        Task {
            let encoded = await Task.detached(priority: .userInitiated) { [astroEngine, renderer] () -> Data? in
                guard let stacked = astroEngine.stackAndDenoise(frames: frames, isAstro: true, denoiseStrength: 0.6),
                      let cg = renderer.renderToCGImage(stacked) else { return nil }
                return AGCaptureEngine.encodeImage(cg, as: .heif)
            }.value
            guard let data = encoded else {
                showToast("Astro stack failed.")
                return
            }
            do {
                let saved = try await library.saveCapture(
                    renderedData: data,
                    originalData: data,
                    rawData: nil,
                    format: .heif,
                    livePhotoMovieURL: nil,
                    lensLabel: lensName,
                    metadata: nil,
                    recipe: recipe,
                    groupLabel: "Astro (\(frames.count)f)"
                )
                let vaultSuffix = vaultStatusSuffix(for: saved, separator: " ", wrapParens: true)
                showToast("Saved Astro stack · \(frames.count) frames\(vaultSuffix)")
                AGHaptics.success()
            } catch {
                showToast("Astro save failed: \(error.localizedDescription)")
                AGHaptics.error()
            }
        }
    }

    /// Runs `StylePortCore` (from nathanatgit/Shalielie) on a vault item so iOS 27 Photos
    /// unlocks native Photographic Styles 3 (Soft Skin, Glow, Film, Grain) controls.
    public func unlockStyles3ForVaultItem(_ item: AGVaultItem) async -> String {
        // Shalielie's still-image HEIC port must not be applied to only the still
        // component of a Live Photo. Photos can crash when its paired MOV lacks
        // the matching style tracks/timed metadata.
        guard !item.isLivePhoto else {
            return "Styles 3 is currently supported for still photos only. Live Photos are left unchanged."
        }

        let origURL = library.urlForOriginal(item)
        let rawURL = library.urlForRAW(item)
        do {
            let result: IGStyles3BridgeResult
            if let rawURL,
               let dev = rawEngine.developRAW(url: rawURL, settings: .forNatural(intensity: item.recipe.processingIntensity)) {
                result = try styles3Bridge.unlockStyles3FromImage(dev, renderer: renderer, detectPeople: true)
            } else if let data = try? Data(contentsOf: origURL) {
                let elig = styles3Bridge.eligibility(of: data, allowSDR: true)
                if elig == .alreadyHasStyles3 {
                    return "This photo already has Styles 3 and Texture/Grain. No duplicate was saved."
                }
                if elig == .unsupported, let ci = CIImage(data: data, options: [.applyOrientationProperty: true]) {
                    result = try styles3Bridge.unlockStyles3FromImage(ci, renderer: renderer, detectPeople: true)
                } else {
                    result = try styles3Bridge.unlockStyles3(heicData: data, detectPeople: true, allowSDR: true)
                }
            } else {
                return "Could not read original photo."
            }

            let saved = try await library.saveCapture(
                renderedData: result.data,
                originalData: result.data,
                rawData: nil,
                format: .heif,
                livePhotoMovieURL: nil,
                lensLabel: item.lensLabel,
                metadata: nil,
                recipe: item.recipe,
                groupLabel: "Styles 3 Unlocked (\(result.modeLabel))"
            )
            if saved.photoKitLocalIdentifier != nil {
                if library.lastSaveError != nil {
                    AGHaptics.warning()
                    return "Saved Styles 3 HEIC to Photos (vault index link failed)."
                }
                AGHaptics.success()
                return "Saved Styles 3 HEIC to Photos (\(result.textureSummary))"
            } else {
                AGHaptics.warning()
                return "Saved Styles 3 HEIC to OPcamera vault; Photos export failed (check permission)."
            }
        } catch {
            AGHaptics.error()
            return "Styles 3 patch error: \(error.localizedDescription)"
        }
    }

    // MARK: Panorama

    public func togglePanoramaCapture() {
        if isPanoramaCapturing {
            stopPanoramaCapture(preserveExistingToast: false)
        } else {
            guard activeCaptureOperation == .idle else { return }
            panoramaFramesCount = 0
            let newID = panoramaTracker.beginSession(maxFrames: Self.maxPanoramaFrames)
            activePanoramaSessionID = newID
            isPanoramaCapturing = true
            activeCaptureOperation = .panorama
            syncSubsystemPowerStates()
            addPanoramaSampleFrame()
        }
    }

    private func stopPanoramaCapture(preserveExistingToast: Bool) {
        guard isPanoramaCapturing, let sid = activePanoramaSessionID else { return }
        activePanoramaSessionID = nil
        isPanoramaCapturing = false
        panoramaFramesCount = 0
        syncSubsystemPowerStates()
        let recipe = settings.renderConfig
        let lensName = camera.activePhysicalCameraName

        Task {
            // Wait up to 2.0s for already-claimed in-flight renders to finish before finalizing!
            guard let frames = await panoramaTracker.waitForInFlightAndFinalize(
                sessionID: sid,
                as: CIImage.self,
                timeoutSeconds: 2.0
            ) else {
                if self.activeCaptureOperation == .panorama { self.activeCaptureOperation = .idle }
                return
            }
            if self.activeCaptureOperation == .panorama { self.activeCaptureOperation = .idle }
            self.syncSubsystemPowerStates()
            guard frames.count >= 2 else {
                if !preserveExistingToast {
                    self.showToast("Pan slowly to capture at least 2 frames.")
                }
                return
            }
            let stitched = await Task.detached(priority: .userInitiated) { [panoramaEngine, renderer] () -> (data: Data, w: Int, h: Int)? in
                guard let result = panoramaEngine.stitchPanorama(frames),
                      let cg = renderer.renderToCGImage(result.image),
                      let data = AGCaptureEngine.encodeImage(cg, as: .heif) else { return nil }
                return (data, result.width, result.height)
            }.value
            guard let stitched else {
                if !preserveExistingToast {
                    self.showToast("Panorama stitch failed.")
                }
                return
            }
            do {
                let saved = try await self.library.saveCapture(
                    renderedData: stitched.data,
                    originalData: stitched.data,
                    rawData: nil,
                    format: .heif,
                    livePhotoMovieURL: nil,
                    lensLabel: lensName,
                    metadata: nil,
                    recipe: recipe,
                    groupLabel: "Pano \(stitched.w)×\(stitched.h)"
                )
                if !preserveExistingToast {
                    let vaultSuffix = self.vaultStatusSuffix(for: saved, separator: " · ", wrapParens: false)
                    self.showToast("Panorama saved (\(stitched.w)×\(stitched.h))\(vaultSuffix)")
                    AGHaptics.success()
                }
            } catch {
                if !preserveExistingToast {
                    AGHaptics.error()
                    self.showToast("Panorama save failed: \(error.localizedDescription)")
                }
            }
        }
    }

    public func addPanoramaSampleFrame() {
        guard isPanoramaCapturing, let sid = activePanoramaSessionID else { return }
        if !panoramaTracker.requestFrame(sessionID: sid) {
            showToast("Panorama max \(Self.maxPanoramaFrames) frames reached.")
        }
    }

    private func vaultStatusSuffix(for saved: AGVaultItem, separator: String, wrapParens: Bool) -> String {
        if saved.photoKitLocalIdentifier == nil {
            return wrapParens ? "\(separator)(Vault only)" : "\(separator)Vault only"
        }
        if library.lastSaveError != nil {
            return wrapParens ? "\(separator)(Photos link unindexed)" : "\(separator)Photos link unindexed"
        }
        return ""
    }

    private func flushVideoBakeQueue() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            videoBakeQueue.async { cont.resume() }
        }
    }

    // MARK: Video

    private func stopActiveVideoRecording() {
        guard videoEngine.isRecording else { return }
        activeCaptureOperation = .videoFinishing
        withPipelineState { $0.activeVideoRecording = false }
        Task {
            await flushVideoBakeQueue()
            let url = await videoEngine.stopRecording()
            camera.setVideoDataOutputRotationSuppressed(false)
            if activeCaptureOperation == .videoFinishing { activeCaptureOperation = .idle }
            syncSubsystemPowerStates()
            let stats = videoEngine.currentStats()
            let dropSuffix = (stats.totalVideoDrops + stats.totalAudioDrops > 0)
                ? " · \(stats.totalVideoDrops)v/\(stats.totalAudioDrops)a dropped"
                : ""
            if let url {
                let ok = await library.saveVideoToPhotos(url: url)
                showToast((ok ? "Video saved to Photos" : "Video saved locally: \(url.lastPathComponent)") + dropSuffix)
            } else {
                showToast(videoEngine.lastError ?? "Recording stopped with error.")
            }
        }
    }

    public func toggleVideoRecording() {
        if videoEngine.isRecording {
            stopActiveVideoRecording()
        } else {
            guard activeCaptureOperation == .idle && !videoEngine.isFinishing && !camera.isConfiguringVideoFormat else {
                showToast(camera.isConfiguringVideoFormat ? "Applying video format…" : "Finishing previous capture…")
                return
            }
            let startID = pendingVideoStart.begin()
            activeCaptureOperation = .videoRecording
            let useMetadataRotation = !settings.applyEffectsToVideo && !settings.needsGPUViewfinder
            Task {
                // Verify microphone authorization independently so video doesn't silently record silence!
                let micGranted = await camera.ensureMicrophonePermission()
                // Confirm video format synchronously on sessionQueue BEFORE starting writer!
                let check = await camera.applyVideoColorProfileAndWait(
                    settings.videoColorProfile,
                    resolution: settings.videoResolution,
                    fps: settings.videoFPS,
                    stabilizationEnabled: settings.videoStabilizationEnabled,
                    suppressVideoDataRotation: useMetadataRotation
                )
                // Abort cleanly if an interruption/background cancelled this pending start while awaiting!
                guard self.pendingVideoStart.consumeIfValid(startID), self.activeCaptureOperation == .videoRecording else {
                    camera.setVideoDataOutputRotationSuppressed(false)
                    return
                }
                guard check.ok else {
                    camera.setVideoDataOutputRotationSuppressed(false)
                    self.activeCaptureOperation = .idle
                    showToast(check.warning ?? "Requested video format is unavailable.")
                    AGHaptics.error()
                    return
                }
                do {
                    let extResult = settings.resolveExternalStorageURL()
                    if let warn = extResult.warning {
                        showToast(warn)
                    }
                    let isPortrait = AGVideoEngine.isPortraitOrientation(
                        imageSize: camera.activePreviewImageSize,
                        deviceOrientation: UIDevice.current.orientation
                    )
                    let rotCfg = useMetadataRotation
                        ? AGVideoEngine.writerRotationConfig(captureAngleDegrees: camera.activeVideoRotationAngle, targetPortrait: isPortrait)
                        : (writerPortrait: isPortrait, transform: CGAffineTransform.identity)
                    let didPromote = try videoEngine.startRecording(
                        resolution: settings.videoResolution,
                        fps: settings.videoFPS,
                        codec: settings.videoCodec,
                        colorProfile: settings.videoColorProfile,
                        portrait: rotCfg.writerPortrait,
                        rotationTransform: rotCfg.transform,
                        externalStorageDirectory: extResult.url
                    )
                    if !videoEngine.isRecording {
                        camera.setVideoDataOutputRotationSuppressed(false)
                        activeCaptureOperation = .idle
                    }
                    syncSubsystemPowerStates()
                    let micSuffix = micGranted ? "" : " · No mic audio"
                    if didPromote {
                        showToast("HEVC Main10 used for 10-bit \(settings.videoColorProfile.rawValue)\(micSuffix)")
                    } else {
                        showToast("Recording \(settings.videoResolution.rawValue) \(settings.videoFPS)fps · \(settings.videoCodec.rawValue)\(micSuffix)")
                    }
                } catch {
                    camera.setVideoDataOutputRotationSuppressed(false)
                    if activeCaptureOperation == .videoRecording { activeCaptureOperation = .idle }
                    syncSubsystemPowerStates()
                    showToast("Video error: \(error.localizedDescription)")
                }
            }
        }
    }

    public func reloadLUTLibrary() {
        availableLUTs = lutEngine.loadLibrary()
    }

    public func showToast(_ message: String) {
        statusToast = message
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if !Task.isCancelled {
                self.statusToast = nil
            }
        }
    }
}

public enum AGDrawerType: String, Identifiable {
    case styles
    case beauty
    case pro

    public var id: String { rawValue }
}
