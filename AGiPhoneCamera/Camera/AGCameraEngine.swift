import Foundation
import AVFoundation
import CoreImage
import CoreMedia
import Combine
import UIKit

private struct AGNotificationObserverToken: @unchecked Sendable {
    let token: NSObjectProtocol
}

@MainActor
public final class AGCameraEngine: NSObject, ObservableObject {
    // MARK: Published State
    @Published public private(set) var isRunning = false
    @Published public private(set) var isAuthorized = false
    @Published public private(set) var isMicrophoneAuthorized = false
    @Published public private(set) var authorizationMessage: String? = nil
    @Published public private(set) var capabilityReport: AGDeviceCapabilityReport
    @Published public private(set) var activeLens: AGLensDescriptor?
    @Published public private(set) var activePhysicalCameraName: String = "24mm Main"
    @Published public private(set) var activePosition: AVCaptureDevice.Position = .back
    @Published public private(set) var activeVideoRotationAngle: CGFloat = 90.0
    @Published public private(set) var activeIsMirrored: Bool = false
    @Published public private(set) var frontMaxNativeMegapixels: Int = 12
    @Published public private(set) var frontSupportsDynamicAspectRatio: Bool = false
    @Published public private(set) var frontSupportsSmartFraming: Bool = false
    @Published public private(set) var activeDynamicAspectRatioLabel: String = "Default"
    @Published public private(set) var activePreviewImageSize: CGSize = CGSize(width: 3, height: 4)
    @Published public private(set) var activeVideoDimensions: CGSize = CGSize(width: 1920, height: 1080)
    @Published public private(set) var zoomFactor: CGFloat = 1.0
    @Published public private(set) var minZoomFactor: CGFloat = 1.0
    @Published public private(set) var maxZoomFactor: CGFloat = 10.0
    @Published public private(set) var isLensLocked: Bool = false

    // Live Exposure / Focus / WB Readouts
    @Published public private(set) var currentISO: Float = 100
    @Published public private(set) var minISO: Float = 32
    @Published public private(set) var maxISO: Float = 3200
    @Published public private(set) var currentShutterSeconds: Double = 1.0 / 125.0
    @Published public private(set) var minShutterSeconds: Double = 1.0 / 12000.0
    @Published public private(set) var maxShutterSeconds: Double = 1.0
    @Published public private(set) var exposureBias: Float = 0.0
    @Published public private(set) var minExposureBias: Float = -3.0
    @Published public private(set) var maxExposureBias: Float = 3.0
    @Published public private(set) var currentWhiteBalanceKelvin: Double = 5500
    @Published public private(set) var currentWhiteBalanceTint: Double = 0
    @Published public private(set) var currentLensPosition: Float = 0.5
    @Published public private(set) var exposureMode: AGExposureMode = .auto
    @Published public private(set) var whiteBalancePreset: AGWhiteBalancePreset = .auto
    @Published public private(set) var isManualFocusActive = false
    @Published public private(set) var isAELocked = false
    @Published public private(set) var isAFLocked = false
    @Published public private(set) var flashMode: AGFlashMode = .off
    @Published public private(set) var thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    @Published public private(set) var systemPressureLevel: AVCaptureDevice.SystemPressureState.Level = .nominal
    @Published public private(set) var activePixelFormatName: String = "YUV 420f"
    @Published public private(set) var liveHistogram: AGHistogramData = .empty()
    @Published public private(set) var previewFPS: Double = 0.0
    @Published public private(set) var droppedFrames: Int = 0
    @Published public private(set) var lastFrameError: String? = nil
    @Published public private(set) var availableVideoFPSOptions: [Int] = [24, 30, 60, 120]
    @Published public private(set) var lastVideoFormatWarning: String? = nil
    @Published public private(set) var isConfiguringVideoFormat: Bool = false

    // Reticles (normalized 0...1 view coordinates)
    @Published public var focusPoint: CGPoint? = nil
    @Published public var exposurePoint: CGPoint? = nil

    // Public capture outputs (accessed carefully on sessionQueue by AGCaptureEngine/AGVideoEngine)
    public let session = AVCaptureSession()
    public let photoOutput = AVCapturePhotoOutput()
    public let videoDataOutput = AVCaptureVideoDataOutput()
    public let depthDataOutput = AVCaptureDepthDataOutput()
    public let audioDataOutput = AVCaptureAudioDataOutput()
    public let sessionQueue = DispatchQueue(label: "com.mindgrind.agiphonecamera.session", qos: .userInitiated)
    public let videoDataQueue = DispatchQueue(label: "com.mindgrind.agiphonecamera.videodata", qos: .userInteractive)

    // Thread-safe lock-protected callback registry (zero `nonisolated(unsafe)` callbacks; invoked outside lock!)
    public let callbacks = IGCameraCallbackRegistry()

    /// Dedicated Sendable lock-protected state box so `nonisolated` delegates read/update
    /// gate flags and FPS counters safely without touching `@MainActor`-isolated stored properties!
    private final class FrameGate: @unchecked Sendable {
        private let lock = NSLock()
        private var histogramEnabled = false
        private var liveFrameProcessingEnabled = false
        private var videoFrameDeliveryEnabled = false
        private var frameCounter = 0
        private var fpsWindowStart: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()

        func getHistogram() -> Bool { lock.lock(); defer { lock.unlock() }; return histogramEnabled }
        func setHistogram(_ v: Bool) { lock.lock(); histogramEnabled = v; lock.unlock() }
        func getLive() -> Bool { lock.lock(); defer { lock.unlock() }; return liveFrameProcessingEnabled }
        func setLive(_ v: Bool) { lock.lock(); liveFrameProcessingEnabled = v; lock.unlock() }
        func getVideo() -> Bool { lock.lock(); defer { lock.unlock() }; return videoFrameDeliveryEnabled }
        func setVideo(_ v: Bool) { lock.lock(); videoFrameDeliveryEnabled = v; lock.unlock() }

        func snapshot() -> (deliverRaw: Bool, processLive: Bool, runHist: Bool) {
            lock.lock()
            defer { lock.unlock() }
            return (videoFrameDeliveryEnabled, liveFrameProcessingEnabled, histogramEnabled)
        }

        func tickHistogramFPS(now: CFAbsoluteTime) -> Double? {
            lock.lock()
            defer { lock.unlock() }
            frameCounter += 1
            let elapsed = now - fpsWindowStart
            guard elapsed >= 0.5 else { return nil }
            let fps = Double(frameCounter) / elapsed
            frameCounter = 0
            fpsWindowStart = now
            return fps
        }
    }
    private let frameGate = FrameGate()

    private final class RuntimeRecoveryBox: @unchecked Sendable {
        private let lock = NSLock()
        private var lastErrorCode: Int?
        private var budget = IGRuntimeRecoveryBudget(maxAttempts: 2, windowSeconds: 10.0)

        func recordError(code: Int?) {
            lock.lock(); lastErrorCode = code; lock.unlock()
        }

        func consumeRecoveryDecision(now: CFAbsoluteTime) -> (decision: IGRuntimeErrorDecision, allowed: Bool) {
            lock.lock()
            defer { lock.unlock() }
            let decision = IGRuntimeErrorDecision.classify(errorCode: lastErrorCode)
            lastErrorCode = nil
            guard decision.recoverable else { return (decision, false) }
            return (decision, budget.consumeIfAllowed(now: now))
        }
    }
    private let runtimeRecovery = RuntimeRecoveryBox()

    /// Lock-synchronized gate flags read by `videoDataQueue` and updated by `MainActor` (zero data races!).
    nonisolated public var isHistogramEnabled: Bool {
        get { frameGate.getHistogram() }
        set { frameGate.setHistogram(newValue) }
    }
    nonisolated public var isLiveFrameProcessingEnabled: Bool {
        get { frameGate.getLive() }
        set { frameGate.setLive(newValue) }
    }
    nonisolated public var isVideoFrameDeliveryEnabled: Bool {
        get { frameGate.getVideo() }
        set { frameGate.setVideo(newValue) }
    }
    /// Hardware preview layer (bound directly to `RotationCoordinator` for 0%-GPU-heat stock preview!).
    public weak var attachedPreviewLayer: AVCaptureVideoPreviewLayer? {
        didSet {
            // RotationCoordinator and preview-layer connections are UI-facing objects. Install
            // and own their observers on the main actor; session/device mutations stay on sessionQueue.
            Task { @MainActor [weak self] in
                guard let self, let device = self.currentDevice else { return }
                self.configureRotationCoordinatorOnMainActor(for: device, position: device.position)
            }
        }
    }

    private var activeInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var currentDevice: AVCaptureDevice?
    private var isConfigured = false
    private var isSuspendedForOverlay = false
    private var activeDepthEnabled = false
    private var requestedLensID: String?
    private let histogramAnalyzer = AGMonitoringAnalyzer(binCount: 64)
    private var telemetryObservers: [NSKeyValueObservation] = []
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObserver: NSKeyValueObservation?
    private var previewRotationObserver: NSKeyValueObservation?
    private var smartFramingObserver: NSKeyValueObservation?
    private weak var smartFramingDevice: AVCaptureDevice?
    private var smartFramingEnabledPreference: Bool = false
    private var suppressVideoDataRotation: Bool = false
    private var thermalObserver: AGNotificationObserverToken?
    private var sessionObservers: [AGNotificationObserverToken] = []
    private var currentMirrorFrontPreference: Bool = true
    private var currentRotationAngle: CGFloat = 90.0
    private var currentIsMirrored: Bool = false
    private var targetExposureMode: AGExposureMode = .auto
    private var targetISO: Float = 100
    private var targetShutter: Double = 1.0 / 125.0

    public override init() {
        self.capabilityReport = AGCapabilityManager.shared.probeCapabilities()
        super.init()
        let thermalToken = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.thermalState = ProcessInfo.processInfo.thermalState
            }
        }
        thermalObserver = AGNotificationObserverToken(token: thermalToken)
        installSessionLifecycleObservers()
    }

    deinit {
        if let thermalObserver {
            NotificationCenter.default.removeObserver(thermalObserver.token)
        }
        for obs in sessionObservers {
            NotificationCenter.default.removeObserver(obs.token)
        }
        sessionObservers.removeAll()
        callbacks.clearAll()
        rotationObserver?.invalidate()
        previewRotationObserver?.invalidate()
        smartFramingObserver?.invalidate()
        telemetryObservers.removeAll()
    }

    private func installSessionLifecycleObservers() {
        let nc = NotificationCenter.default
        let interrupted = nc.addObserver(
            forName: AVCaptureSession.wasInterruptedNotification,
            object: session,
            queue: nil
        ) { [weak self] note in
            guard let self else { return }
            let reasonText: String
            if let raw = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int,
               let reason = AVCaptureSession.InterruptionReason(rawValue: raw) {
                switch reason {
                case .videoDeviceNotAvailableInBackground: reasonText = "App entered background"
                case .audioDeviceInUseByAnotherClient: reasonText = "Microphone in use by another app"
                case .videoDeviceInUseByAnotherClient: reasonText = "Camera in use by another app"
                case .videoDeviceNotAvailableWithMultipleForegroundApps: reasonText = "Camera unavailable in multitasking"
                case .videoDeviceNotAvailableDueToSystemPressure: reasonText = "System thermal/memory pressure"
                default: reasonText = "Camera session interrupted"
                }
            } else {
                reasonText = "Camera session interrupted"
            }
            Task { @MainActor [weak self] in self?.isRunning = false }
            self.callbacks.invokeLifecycleEvent(.interrupted(reasonText))
        }

        let ended = nc.addObserver(
            forName: AVCaptureSession.interruptionEndedNotification,
            object: session,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            let running = self.session.isRunning
            Task { @MainActor [weak self] in self?.isRunning = running }
            self.callbacks.invokeLifecycleEvent(.interruptionEnded)
        }

        let runtimeErr = nc.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: session,
            queue: nil
        ) { [weak self] note in
            guard let self else { return }
            let nsErr = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
            let err = nsErr?.localizedDescription ?? "Unknown camera runtime error"
            self.runtimeRecovery.recordError(code: nsErr?.code)
            let decision = IGRuntimeErrorDecision.classify(errorCode: nsErr?.code)
            if decision.needsReconfigure {
                self.sessionQueue.async { [weak self] in
                    self?.isConfigured = false
                }
            }
            AGLogger.camera.error("AVCaptureSession runtime error (code \(nsErr?.code ?? -1)): \(err)")
            Task { @MainActor [weak self] in self?.isRunning = false }
            self.callbacks.invokeLifecycleEvent(.runtimeError(err))
        }
        sessionObservers = [
            AGNotificationObserverToken(token: interrupted),
            AGNotificationObserverToken(token: ended),
            AGNotificationObserverToken(token: runtimeErr)
        ]
    }

    // MARK: Authorization & Startup

    public func requestPermissionsAndStart() async {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            isAuthorized = true
            _ = await ensureMicrophonePermission()
            startSession()
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            isAuthorized = granted
            if granted {
                _ = await ensureMicrophonePermission()
                startSession()
            } else {
                authorizationMessage = "Camera access denied. Enable it in Settings > Privacy > Camera."
            }
        default:
            isAuthorized = false
            authorizationMessage = "Camera access denied. Enable it in Settings > Privacy > Camera."
        }
    }

    /// Checks and requests microphone authorization independently from camera permission
    /// and attaches the audio input once granted so recordings never silently capture silence.
    @discardableResult
    public func ensureMicrophonePermission() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            isMicrophoneAuthorized = true
            sessionQueue.async { [weak self] in
                self?.attachAudioInputIfNeededLocked()
            }
            return true
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            isMicrophoneAuthorized = granted
            if granted {
                sessionQueue.async { [weak self] in
                    self?.attachAudioInputIfNeededLocked()
                }
            }
            return granted
        default:
            isMicrophoneAuthorized = false
            return false
        }
    }

    /// Queues initial hardware preferences on the serial `sessionQueue` BEFORE `startSession()`
    /// so iOS 26+ `AVCaptureSmartFramingMonitor.enabledFramings` is configured before `startRunning()`.
    public func primeStartupPreferences(mirrorFront: Bool, videoStabilization: Bool, smartFramingEnabled: Bool) {
        currentMirrorFrontPreference = mirrorFront
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.smartFramingEnabledPreference = smartFramingEnabled
            if let conn = self.videoDataOutput.connection(with: .video), conn.isVideoStabilizationSupported {
                conn.preferredVideoStabilizationMode = videoStabilization ? .auto : .off
            }
            if let device = self.currentDevice {
                self.configureSmartFramingLocked(for: device, enabled: smartFramingEnabled)
            }
        }
    }

    private func attachAudioInputIfNeededLocked() {
        guard audioInput == nil,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let mic = AVCaptureDevice.default(for: .audio),
              let micIn = try? AVCaptureDeviceInput(device: mic),
              session.canAddInput(micIn) else {
            return
        }
        session.beginConfiguration()
        if session.canAddInput(micIn) {
            session.addInput(micIn)
            audioInput = micIn
        }
        session.commitConfiguration()
    }

    public func startSession() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.isConfigured {
                self.configureSessionLocked(position: .back, lensID: nil)
            }
            if !self.isSuspendedForOverlay && !self.session.isRunning {
                self.session.startRunning()
            }
            let running = self.session.isRunning
            let supportsCtrl: Bool
            if #available(iOS 18.0, *) {
                supportsCtrl = self.session.supportsControls
            } else {
                supportsCtrl = false
            }
            let activeID = self.currentDevice?.uniqueID
            let report = AGCapabilityManager.shared.probeCapabilities(
                photoOutput: self.photoOutput,
                activeDeviceUniqueID: activeID,
                sessionSupportsControls: supportsCtrl
            )
            Task { @MainActor [weak self] in
                self?.isRunning = running
                self?.capabilityReport = report
            }
        }
    }

    /// Reconfigures (when media services reset or inputs disappeared) and restarts the session
    /// after recoverable runtime errors, capped by `IGRuntimeRecoveryBudget` to avoid restart loops.
    public func recoverFromRuntimeError(allowStart: Bool, onUnrecoverable: @escaping @Sendable (String) -> Void) {
        let outcome = runtimeRecovery.consumeRecoveryDecision(now: CFAbsoluteTimeGetCurrent())
        guard outcome.decision.recoverable else {
            if let guidance = outcome.decision.userGuidance {
                onUnrecoverable(guidance)
            }
            return
        }
        guard outcome.allowed else {
            onUnrecoverable("Camera paused after repeated errors. Reopen the camera to retry.")
            return
        }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if outcome.decision.needsReconfigure || self.session.inputs.isEmpty {
                let pos = self.currentDevice?.position ?? .back
                let lensID = self.currentDevice?.uniqueID
                if let oldAudio = self.audioInput {
                    self.session.removeInput(oldAudio)
                    self.audioInput = nil
                }
                self.isConfigured = false
                self.configureSessionLocked(position: pos, lensID: lensID)
            }
            if allowStart && !self.isSuspendedForOverlay && !self.session.isRunning {
                self.session.startRunning()
            }
            let running = self.session.isRunning
            Task { @MainActor [weak self] in
                self?.isRunning = running
            }
        }
    }

    public func stopSession() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
            Task { @MainActor [weak self] in
                self?.isRunning = false
            }
        }
    }

    /// Pauses camera hardware & frame delivery immediately while Library, Editor, Settings, or backgrounding is active.
    public func setSuspendedForOverlay(_ suspended: Bool) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.isSuspendedForOverlay = suspended
            if suspended {
                if self.session.isRunning {
                    self.session.stopRunning()
                }
                Task { @MainActor [weak self] in
                    self?.isRunning = false
                }
            } else {
                if self.isConfigured && !self.session.isRunning {
                    self.session.startRunning()
                    let running = self.session.isRunning
                    Task { @MainActor [weak self] in
                        self?.isRunning = running
                    }
                }
            }
        }
    }

    /// Enables or disables the depth data stream dynamically so non-Portrait modes burn zero extra ISP/GPU power.
    public func setDepthStreamEnabled(_ enabled: Bool) {
        sessionQueue.async { [weak self] in
            guard let self, self.activeDepthEnabled != enabled else { return }
            self.activeDepthEnabled = enabled
            // Depth mode changes the logical camera and active format, not just the stream connection.
            guard let device = self.currentDevice else { return }
            self.configureSessionLocked(position: device.position, lensID: self.requestedLensID)
        }
    }

    // MARK: Session Configuration (Serial Queue Only)

    private func configureSessionLocked(position: AVCaptureDevice.Position, lensID: String?) {
        requestedLensID = lensID
        session.beginConfiguration()
        var setupSucceeded = false
        defer {
            session.commitConfiguration()
            // Bug #5 fix: ONLY mark configured when essential camera discovery + input + outputs succeeded!
            // If setup failed, leave `isConfigured = false` so subsequent retries can recover cleanly.
            isConfigured = setupSucceeded
        }

        session.sessionPreset = .photo

        // Stop old device's Smart Framing monitor & KVO observers BEFORE replacing the input!
        stopSmartFramingLocked()
        telemetryObservers.removeAll()

        if let existing = activeInput {
            session.removeInput(existing)
            activeInput = nil
        }

        guard let device = selectDevice(position: position, lensID: lensID) else {
            AGLogger.camera.error("No suitable AVCaptureDevice found for position \(position.rawValue)")
            return
        }

        guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
            AGLogger.camera.error("Unable to create AVCaptureDeviceInput for \(device.localizedName)")
            return
        }
        session.addInput(input)
        activeInput = input
        currentDevice = device

        // Select the highest-resolution still-photo format exposed by Apple for this sensor.
        // On iPhone 17 Pro Max's square Center Stage front camera, this unlocks the full native
        // resolution (18MP, or up to 24MP if exposed in supportedMaxPhotoDimensions) instead of
        // letting the default `.photo` preset pick a smaller cropped mode.
        selectHighestResolutionPhotoFormatLocked(for: device)

        // Audio input for video mode (only attach when microphone permission is authorized)
        if audioInput == nil,
           AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
           let mic = AVCaptureDevice.default(for: .audio),
           let micIn = try? AVCaptureDeviceInput(device: mic),
           session.canAddInput(micIn) {
            session.addInput(micIn)
            audioInput = micIn
        }

        // Outputs
        if !session.outputs.contains(photoOutput), session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
        }
        photoOutput.maxPhotoQualityPrioritization = .quality
        photoOutput.isAppleProRAWEnabled = photoOutput.isAppleProRAWSupported
        photoOutput.isLivePhotoCaptureEnabled = photoOutput.isLivePhotoCaptureSupported
        // Enable auxiliary data only when the active camera/format has a compatible depth format.
        let canDeliverDepth = activeDepthEnabled && photoOutput.isDepthDataDeliverySupported
        photoOutput.isDepthDataDeliveryEnabled = canDeliverDepth
        let canDeliverPortraitMatte = canDeliverDepth && photoOutput.isPortraitEffectsMatteDeliverySupported
        photoOutput.isPortraitEffectsMatteDeliveryEnabled = canDeliverPortraitMatte
        photoOutput.isAutoDeferredPhotoDeliveryEnabled = false
        photoOutput.isResponsiveCaptureEnabled = photoOutput.isResponsiveCaptureSupported
        photoOutput.isFastCapturePrioritizationEnabled = photoOutput.isFastCapturePrioritizationSupported
        photoOutput.enabledSemanticSegmentationMatteTypes = canDeliverPortraitMatte
            ? photoOutput.availableSemanticSegmentationMatteTypes
            : []

        if !session.outputs.contains(videoDataOutput), session.canAddOutput(videoDataOutput) {
            session.addOutput(videoDataOutput)
            videoDataOutput.alwaysDiscardsLateVideoFrames = true
            videoDataOutput.setSampleBufferDelegate(self, queue: videoDataQueue)
        }
        applyPreferredPixelFormat(prefer10Bit: false)

        if !session.outputs.contains(audioDataOutput), session.canAddOutput(audioDataOutput) {
            session.addOutput(audioDataOutput)
            audioDataOutput.setSampleBufferDelegate(self, queue: videoDataQueue)
        }

        if !device.activeFormat.supportedDepthDataFormats.isEmpty {
            if !session.outputs.contains(depthDataOutput), session.canAddOutput(depthDataOutput) {
                session.addOutput(depthDataOutput)
                depthDataOutput.isFilteringEnabled = true
                depthDataOutput.setDelegate(self, callbackQueue: videoDataQueue)
            }
            if let depthConn = depthDataOutput.connection(with: .depthData) {
                // Start disabled so plain Photo mode burns zero depth/ISP power until Portrait mode turns it on!
                depthConn.isEnabled = activeDepthEnabled
            }
        }

        // Dynamic rotation via AVCaptureDevice.RotationCoordinator (fixes iPhone 17 Pro Max
        // square Center Stage front camera where portrait horizon angle is 0°, NOT 90°!).
        Task { @MainActor [weak self] in
            self?.configureRotationCoordinatorOnMainActor(for: device, position: position)
        }

        // Ensure zoom always resets to full uncropped FOV on camera switch (no stuck zoom crop!)
        do {
            try device.lockForConfiguration()
            device.cancelVideoZoomRamp()
            let baseZoom = max(1.0, device.minAvailableVideoZoomFactor)
            device.videoZoomFactor = baseZoom
            device.unlockForConfiguration()
        } catch {
            AGLogger.camera.error("Failed resetting zoom on camera switch: \(error.localizedDescription)")
        }

        // Physical Camera Control (iPhone 17 Pro Max side button) when supported
        if #available(iOS 18.0, *), session.supportsControls {
            configureCameraControls(for: device)
        }

        let maxDim = AGCapabilityManager.activeFormatMaxPhotoDimensions(for: device)
        if maxDim.width > 0 {
            photoOutput.maxPhotoDimensions = maxDim
        }

        // Essential camera input + photo & video outputs must all be attached to mark configured!
        setupSucceeded = (activeInput != nil && session.outputs.contains(photoOutput) && session.outputs.contains(videoDataOutput))

        // Configure Smart Framing BEFORE session.startRunning() per Apple's AVCaptureSmartFramingMonitor contract!
        configureSmartFramingLocked(for: device, enabled: smartFramingEnabledPreference)
        observeDeviceTelemetry(device)
        publishDeviceMetadata(device)
    }

    private func selectHighestResolutionPhotoFormatLocked(for device: AVCaptureDevice) {
        // Keep `.photo` preset untouched on physical rear cameras when depth is OFF.
        // Setting `device.activeFormat` silently switches `sessionPreset` to `.inputPriority`,
        // which hides genuine 14-bit Bayer RAW formats on iOS 26/27.
        if device.position == .back && !activeDepthEnabled {
            session.sessionPreset = .photo
            return
        }
        let depthFormats = device.formats.filter { !$0.supportedDepthDataFormats.isEmpty }
        let candidates = activeDepthEnabled && !depthFormats.isEmpty ? depthFormats : device.formats
        var bestFormat: AVCaptureDevice.Format?
        var bestPhotoPixels: Int64 = 0
        var bestVideoPixels: Int64 = 0
        var bestHasDynamicRatio = false
        for format in candidates {
            let maxDim = format.supportedMaxPhotoDimensions.max {
                Int64($0.width) * Int64($0.height) < Int64($1.width) * Int64($1.height)
            }
            let photoPixels = Int64(maxDim?.width ?? 0) * Int64(maxDim?.height ?? 0)
            let videoDim = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let videoPixels = Int64(videoDim.width) * Int64(videoDim.height)
            var hasDynamicRatio = false
            if #available(iOS 26.0, *) { hasDynamicRatio = !format.supportedDynamicAspectRatios.isEmpty }
            let better: Bool
            if photoPixels != bestPhotoPixels { better = photoPixels > bestPhotoPixels }
            else if hasDynamicRatio != bestHasDynamicRatio { better = hasDynamicRatio }
            else { better = videoPixels > bestVideoPixels }
            if better {
                bestFormat = format
                bestPhotoPixels = photoPixels
                bestVideoPixels = videoPixels
                bestHasDynamicRatio = hasDynamicRatio
            }
        }
        guard let bestFormat else { return }
        let depthFormat = activeDepthEnabled
            ? bestFormat.supportedDepthDataFormats.max {
                let x = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
                let y = CMVideoFormatDescriptionGetDimensions($1.formatDescription)
                return Int64(x.width) * Int64(x.height) < Int64(y.width) * Int64(y.height)
            }
            : nil
        do {
            try device.lockForConfiguration()
            device.activeFormat = bestFormat
            // activeDepthDataFormat must come from this active format's compatible list.
            device.activeDepthDataFormat = depthFormat
            device.unlockForConfiguration()
            if activeDepthEnabled && depthFormat == nil {
                AGLogger.camera.warning("Depth requested, but no compatible format is available on \\(device.localizedName).")
            }
        } catch {
            AGLogger.camera.error("Unable to apply max/depth-capable photo format: \\(error.localizedDescription)")
        }
    }

    @MainActor private func configureRotationCoordinatorOnMainActor(for device: AVCaptureDevice, position: AVCaptureDevice.Position) {
        rotationObserver?.invalidate()
        rotationObserver = nil
        previewRotationObserver?.invalidate()
        previewRotationObserver = nil

        let preview = attachedPreviewLayer
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: preview)
        rotationCoordinator = coordinator

        let applyAngle: (CGFloat, CGFloat) -> Void = { [weak self] captureAngle, previewAngle in
            guard let self else { return }
            let mirror = (position == .front) && self.currentMirrorFrontPreference
            self.currentRotationAngle = captureAngle
            self.currentIsMirrored = mirror

            if let conn = self.videoDataOutput.connection(with: .video) {
                let videoAngle: CGFloat = self.suppressVideoDataRotation ? 0 : captureAngle
                if conn.isVideoRotationAngleSupported(videoAngle) {
                    conn.videoRotationAngle = videoAngle
                }
                if conn.isVideoMirroringSupported {
                    conn.isVideoMirrored = mirror
                }
            }
            if let photoConn = self.photoOutput.connection(with: .video) {
                if photoConn.isVideoRotationAngleSupported(captureAngle) {
                    photoConn.videoRotationAngle = captureAngle
                }
                if photoConn.isVideoMirroringSupported {
                    photoConn.isVideoMirrored = mirror
                }
            }
            DispatchQueue.main.async { [weak self] in
                if let pConn = self?.attachedPreviewLayer?.connection {
                    if pConn.isVideoRotationAngleSupported(previewAngle) {
                        pConn.videoRotationAngle = previewAngle
                    }
                    if pConn.isVideoMirroringSupported {
                        pConn.automaticallyAdjustsVideoMirroring = false
                        pConn.isVideoMirrored = mirror
                    }
                }
            }
            Task { @MainActor [weak self] in
                self?.activeVideoRotationAngle = captureAngle
                self?.activeIsMirrored = mirror
            }
        }

        applyAngle(coordinator.videoRotationAngleForHorizonLevelCapture, coordinator.videoRotationAngleForHorizonLevelPreview)

        rotationObserver = coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.new]) { [weak self] coord, change in
            guard let self, let capAngle = change.newValue else { return }
            let prevAngle = coord.videoRotationAngleForHorizonLevelPreview
            self.sessionQueue.async {
                applyAngle(capAngle, prevAngle)
                if let dev = self.currentDevice {
                    self.publishDeviceMetadata(dev)
                }
            }
        }
        // Preview and capture angles differ because preview correction accounts for layer placement.
        // Apple delivers preview-angle KVO updates on the main queue.
        previewRotationObserver = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { [weak self] _, change in
            guard let self, let angle = change.newValue,
                  let connection = self.attachedPreviewLayer?.connection else { return }
            if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
            let mirror = (position == .front) && self.currentMirrorFrontPreference
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = mirror
            }
        }
    }

    public func setMirrorFrontCamera(_ mirror: Bool) {
        currentMirrorFrontPreference = mirror
        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentDevice else { return }
            let activeMirrored = (device.position == .front) && mirror
            self.currentIsMirrored = activeMirrored
            if let conn = self.videoDataOutput.connection(with: .video), conn.isVideoMirroringSupported {
                conn.isVideoMirrored = activeMirrored
            }
            if let photoConn = self.photoOutput.connection(with: .video), photoConn.isVideoMirroringSupported {
                photoConn.isVideoMirrored = activeMirrored
            }
            DispatchQueue.main.async { [weak self] in
                if let pConn = self?.attachedPreviewLayer?.connection, pConn.isVideoMirroringSupported {
                    pConn.automaticallyAdjustsVideoMirroring = false
                    pConn.isVideoMirrored = activeMirrored
                }
            }
            Task { @MainActor [weak self] in
                self?.activeIsMirrored = activeMirrored
            }
        }
    }

    /// Configures dynamic aspect ratio on square Center Stage sensors (iOS 26+) without tearing down the session.
    public func applyDynamicAspectRatio(_ aspect: AGAspectRatio) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentDevice else { return }
            if #available(iOS 26.0, *) {
                let supported = device.activeFormat.supportedDynamicAspectRatios
                guard !supported.isEmpty else {
                    Task { @MainActor [weak self] in self?.activeDynamicAspectRatioLabel = "Crop" }
                    return
                }
                let desired: AVCaptureDevice.AspectRatio
                switch aspect {
                case .oneOne: desired = .ratio1x1
                case .threeFour: desired = .ratio3x4
                case .fourThree: desired = .ratio4x3
                case .sixteenNine: desired = .ratio16x9
                default: desired = .ratio3x4
                }
                let chosen = supported.contains(desired) ? desired : (supported.first ?? desired)
                let resolvedLabel: String
                switch chosen {
                case .ratio1x1: resolvedLabel = "1:1"
                case .ratio3x4: resolvedLabel = "3:4"
                case .ratio4x3: resolvedLabel = "4:3"
                case .ratio9x16: resolvedLabel = "9:16"
                case .ratio16x9: resolvedLabel = "16:9"
                default: resolvedLabel = aspect.rawValue
                }
                do {
                    try device.lockForConfiguration()
                    device.setDynamicAspectRatio(chosen, completionHandler: nil)
                    device.unlockForConfiguration()
                    Task { @MainActor [weak self] in
                        self?.activeDynamicAspectRatioLabel = resolvedLabel
                    }
                } catch {
                    AGLogger.camera.error("Dynamic aspect ratio error: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Enables or disables unrotated `videoDataOutput` delivery so unbaked video recordings can write
    /// native sensor orientation and rotate via `AVAssetWriterInput.transform` with zero per-frame copy cost.
    public func setVideoDataOutputRotationSuppressed(_ suppressed: Bool) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.suppressVideoDataRotation = suppressed
            let angle: CGFloat = suppressed ? 0 : self.currentRotationAngle
            if let conn = self.videoDataOutput.connection(with: .video), conn.isVideoRotationAngleSupported(angle) {
                conn.videoRotationAngle = angle
            }
        }
    }

    private func stopSmartFramingLocked() {
        smartFramingObserver?.invalidate()
        smartFramingObserver = nil
        if #available(iOS 26.0, *), let oldDevice = smartFramingDevice, let monitor = oldDevice.smartFramingMonitor {
            if (try? oldDevice.lockForConfiguration()) != nil {
                monitor.stopMonitoring()
                oldDevice.unlockForConfiguration()
            }
        }
        smartFramingDevice = nil
    }

    private func configureSmartFramingLocked(for device: AVCaptureDevice, enabled: Bool) {
        stopSmartFramingLocked()
        guard #available(iOS 26.0, *), let monitor = device.smartFramingMonitor else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if enabled && !monitor.supportedFramings.isEmpty {
                monitor.enabledFramings = monitor.supportedFramings
                try monitor.startMonitoring()
                smartFramingDevice = device
                smartFramingObserver = monitor.observe(\.recommendedFraming, options: [.new]) { [weak self, weak device] mon, _ in
                    guard let self, let observedDevice = device, let rec = mon.recommendedFraming else { return }
                    self.sessionQueue.async {
                        guard let dev = self.currentDevice,
                              dev === observedDevice,
                              self.smartFramingDevice === observedDevice else { return }
                        do {
                            try dev.lockForConfiguration()
                            defer { dev.unlockForConfiguration() }
                            if dev.activeFormat.supportedDynamicAspectRatios.contains(rec.aspectRatio) {
                                dev.setDynamicAspectRatio(rec.aspectRatio, completionHandler: nil)
                            }
                            let clampedZ = AGMath.clamp(CGFloat(rec.zoomFactor), min: dev.minAvailableVideoZoomFactor, max: dev.maxAvailableVideoZoomFactor)
                            dev.ramp(toVideoZoomFactor: clampedZ, withRate: 6.0)
                            Task { @MainActor [weak self] in self?.zoomFactor = clampedZ }
                        } catch {
                            AGLogger.camera.error("Smart framing apply error: \(error.localizedDescription)")
                        }
                    }
                }
            } else {
                monitor.stopMonitoring()
            }
        } catch {
            AGLogger.camera.error("Smart framing toggle error: \(error.localizedDescription)")
        }
    }

    /// Enables or disables Center Stage auto-framing via `AVCaptureSmartFramingMonitor` (iOS 26+).
    public func setSmartFramingEnabled(_ enabled: Bool) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.smartFramingEnabledPreference = enabled
            guard let device = self.currentDevice else { return }
            self.configureSmartFramingLocked(for: device, enabled: enabled)
        }
    }

    @available(iOS 18.0, *)
    private func configureCameraControls(for device: AVCaptureDevice) {
        for ctrl in session.controls {
            session.removeControl(ctrl)
        }
        let zoomSlider = AVCaptureSystemZoomSlider(device: device)
        let biasSlider = AVCaptureSystemExposureBiasSlider(device: device)
        if session.canAddControl(zoomSlider) { session.addControl(zoomSlider) }
        if session.canAddControl(biasSlider) { session.addControl(biasSlider) }
    }

    private func applyPreferredPixelFormat(prefer10Bit: Bool) {
        let available = videoDataOutput.availableVideoPixelFormatTypes
        let chosen = AGCapabilityManager.preferredPixelFormat(from: available, prefer10Bit: prefer10Bit)
        videoDataOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: chosen
        ]
        let name: String
        switch chosen {
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange: name = "10-bit YUV (x420)"
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: name = "YUV 420f"
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: name = "YUV 420v"
        default: name = "32BGRA"
        }
        Task { @MainActor [weak self] in
            self?.activePixelFormatName = name
        }
    }

    private func selectDevice(position: AVCaptureDevice.Position, lensID: String?) -> AVCaptureDevice? {
        if let lensID {
            let cleanID = lensID.replacingOccurrences(of: "_2x_crop", with: "").replacingOccurrences(of: "_8x_crop", with: "")
            if let exact = AVCaptureDevice(uniqueID: cleanID) {
                if !activeDepthEnabled || deviceSupportsDepthCapture(exact) { return exact }
                AGLogger.camera.warning("Selected lens has no depth format; switching to a logical depth-capable camera for Portrait.")
            }
        }
        if activeDepthEnabled, let depthDevice = preferredDepthDevice(position: position) { return depthDevice }
        if position == .front {
            return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
                ?? AVCaptureDevice.default(.builtInTrueDepthCamera, for: .video, position: .front)
        }
        return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
    }

    private func deviceSupportsDepthCapture(_ device: AVCaptureDevice) -> Bool {
        device.formats.contains { !$0.supportedDepthDataFormats.isEmpty }
    }

    private func preferredDepthDevice(position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        if position == .front {
            let trueDepth = AVCaptureDevice.default(.builtInTrueDepthCamera, for: .video, position: .front)
            if let trueDepth, deviceSupportsDepthCapture(trueDepth) { return trueDepth }
            let discovery = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInTrueDepthCamera, .builtInWideAngleCamera],
                mediaType: .video,
                position: .front
            )
            return discovery.devices.first(where: deviceSupportsDepthCapture)
        }
        let preferredTypes: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInLiDARDepthCamera
        ]
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: preferredTypes, mediaType: .video, position: .back)
        for type in preferredTypes {
            if let device = discovery.devices.first(where: { $0.deviceType == type && deviceSupportsDepthCapture($0) }) {
                return device
            }
        }
        return nil
    }

    private func observeDeviceTelemetry(_ device: AVCaptureDevice) {
        telemetryObservers.removeAll()
        telemetryObservers.append(
            device.observe(\.iso, options: [.new]) { [weak self] dev, _ in
                let iso = dev.iso
                Task { @MainActor [weak self] in self?.currentISO = iso }
            }
        )
        telemetryObservers.append(
            device.observe(\.exposureDuration, options: [.new]) { [weak self] dev, _ in
                let sec = CMTimeGetSeconds(dev.exposureDuration)
                Task { @MainActor [weak self] in self?.currentShutterSeconds = sec }
            }
        )
        telemetryObservers.append(
            device.observe(\.lensPosition, options: [.new]) { [weak self] dev, _ in
                let pos = dev.lensPosition
                Task { @MainActor [weak self] in self?.currentLensPosition = pos }
            }
        )
        telemetryObservers.append(
            device.observe(\.systemPressureState, options: [.new, .initial]) { [weak self] dev, _ in
                let level = dev.systemPressureState.level
                Task { @MainActor [weak self] in self?.systemPressureLevel = level }
            }
        )
    }

    private func publishDeviceMetadata(_ device: AVCaptureDevice) {
        let minIso = device.activeFormat.minISO
        let maxIso = device.activeFormat.maxISO
        let minDur = CMTimeGetSeconds(device.activeFormat.minExposureDuration)
        let maxDur = CMTimeGetSeconds(device.activeFormat.maxExposureDuration)
        let minBias = device.minExposureTargetBias
        let maxBias = device.maxExposureTargetBias
        let minZ = device.minAvailableVideoZoomFactor
        let maxZ = min(device.maxAvailableVideoZoomFactor, 25.0)
        let name = device.localizedName
        let pos = device.position
        let maxDim = AGCapabilityManager.maxPhotoDimensions(for: device)
        let mp = Int((Double(maxDim.width) * Double(maxDim.height) / 1_000_000.0).rounded())
        let vDims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        let rawPreviewSize = CGSize(width: CGFloat(vDims.width), height: CGFloat(vDims.height))
        let snapped = (Int((currentRotationAngle / 90.0).rounded()) * 90 % 360 + 360) % 360
        let orientedSize = (snapped == 90 || snapped == 270)
            ? CGSize(width: rawPreviewSize.height, height: rawPreviewSize.width)
            : rawPreviewSize
        var dynSupported = false
        var smartSupported = false
        if #available(iOS 26.0, *) {
            dynSupported = !device.activeFormat.supportedDynamicAspectRatios.isEmpty
            smartSupported = (device.smartFramingMonitor != nil)
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            self.activePosition = pos
            self.activePhysicalCameraName = name
            self.activePreviewImageSize = orientedSize
            self.activeVideoDimensions = rawPreviewSize
            self.minISO = minIso
            self.maxISO = maxIso
            self.minShutterSeconds = max(1.0 / 64000.0, minDur)
            self.maxShutterSeconds = min(2.0, maxDur)
            self.minExposureBias = minBias
            self.maxExposureBias = maxBias
            self.minZoomFactor = minZ
            self.maxZoomFactor = maxZ
            self.zoomFactor = device.videoZoomFactor
            if pos == .front {
                self.frontMaxNativeMegapixels = max(12, mp)
                self.frontSupportsDynamicAspectRatio = dynSupported
                self.frontSupportsSmartFraming = smartSupported
            }
        }
    }

    // MARK: Lens Switching & Zoom

    public func selectLens(_ lens: AGLensDescriptor) {
        AGHaptics.detent()
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let targetPos = lens.position
            let samePhysical = (self.currentDevice?.uniqueID == lens.id.replacingOccurrences(of: "_2x_crop", with: "").replacingOccurrences(of: "_8x_crop", with: ""))
            if !samePhysical {
                self.configureSessionLocked(position: targetPos, lensID: lens.id)
            }
            if let device = self.currentDevice {
                do {
                    try device.lockForConfiguration()
                    let z = AGMath.clamp(lens.zoomFactor, min: device.minAvailableVideoZoomFactor, max: device.maxAvailableVideoZoomFactor)
                    device.videoZoomFactor = z
                    device.unlockForConfiguration()
                    Task { @MainActor [weak self] in
                        self?.activeLens = lens
                        self?.zoomFactor = z
                    }
                } catch {
                    AGLogger.camera.error("Failed to set lens zoom: \(error.localizedDescription)")
                }
            }
        }
    }

    public func toggleFrontRearCamera() {
        AGHaptics.detent()
        let nextPos: AVCaptureDevice.Position = (activePosition == .back) ? .front : .back
        activeLens = nil
        sessionQueue.async { [weak self] in
            self?.configureSessionLocked(position: nextPos, lensID: nil)
        }
    }

    public func setLensLocked(_ locked: Bool) {
        isLensLocked = locked
        AGHaptics.softTap()
    }

    public func setZoomFactor(_ factor: CGFloat, animated: Bool = false) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentDevice else { return }
            let clamped = AGMath.clamp(factor, min: device.minAvailableVideoZoomFactor, max: min(device.maxAvailableVideoZoomFactor, 25.0))
            do {
                try device.lockForConfiguration()
                if animated {
                    device.ramp(toVideoZoomFactor: clamped, withRate: 14.0)
                } else {
                    device.cancelVideoZoomRamp()
                    device.videoZoomFactor = clamped
                }
                device.unlockForConfiguration()
                Task { @MainActor [weak self] in self?.zoomFactor = clamped }
            } catch {
                AGLogger.camera.error("Zoom error: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Manual Exposure, Focus, WB, Flash

    public func setExposureMode(_ mode: AGExposureMode) {
        exposureMode = mode
        targetExposureMode = mode
        applyManualExposure(iso: currentISO, shutterSeconds: currentShutterSeconds)
    }

    public func applyManualExposure(iso: Float, shutterSeconds: Double) {
        targetISO = iso
        targetShutter = shutterSeconds
        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentDevice else { return }
            let clampedISO = AGMath.clamp(iso, min: device.activeFormat.minISO, max: device.activeFormat.maxISO)
            let clampedDur = AGMath.clamp(
                shutterSeconds,
                min: CMTimeGetSeconds(device.activeFormat.minExposureDuration),
                max: CMTimeGetSeconds(device.activeFormat.maxExposureDuration)
            )
            let cmDur = CMTimeMakeWithSeconds(clampedDur, preferredTimescale: 1_000_000)

            do {
                try device.lockForConfiguration()
                switch self.targetExposureMode {
                case .auto:
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
                case .manual:
                    if device.isExposureModeSupported(.custom) {
                        device.setExposureModeCustom(duration: cmDur, iso: clampedISO)
                    }
                case .shutterPriority:
                    if device.isExposureModeSupported(.custom) {
                        device.setExposureModeCustom(duration: cmDur, iso: AVCaptureDevice.currentISO)
                    }
                case .isoPriority:
                    if device.isExposureModeSupported(.custom) {
                        device.setExposureModeCustom(duration: AVCaptureDevice.currentExposureDuration, iso: clampedISO)
                    }
                }
                device.unlockForConfiguration()
            } catch {
                AGLogger.camera.error("Exposure config error: \(error.localizedDescription)")
            }
        }
    }

    public func setExposureBias(_ ev: Float) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentDevice else { return }
            let clamped = AGMath.clamp(ev, min: device.minExposureTargetBias, max: device.maxExposureTargetBias)
            do {
                try device.lockForConfiguration()
                device.setExposureTargetBias(clamped)
                device.unlockForConfiguration()
                Task { @MainActor [weak self] in self?.exposureBias = clamped }
            } catch {
                AGLogger.camera.error("EV bias error: \(error.localizedDescription)")
            }
        }
    }

    /// Sets `exposureTargetBias` on `sessionQueue`, waits for hardware confirmation (with timeout),
    /// and returns the prior bias so Night Sight can boost exposure on iOS 27 TrueDepth front cameras
    /// where `setExposureModeCustom` is ignored, then restore cleanly.
    public func setExposureBiasAndWait(_ ev: Float) async -> Float {
        let fallbackPrevious = exposureBias
        return await withCheckedContinuation { (cont: CheckedContinuation<Float, Never>) in
            final class BiasGate: @unchecked Sendable {
                private let lock = NSLock()
                private var finished = false
                private let cont: CheckedContinuation<Float, Never>
                init(_ cont: CheckedContinuation<Float, Never>) { self.cont = cont }
                func complete(_ value: Float) {
                    lock.lock()
                    guard !finished else {
                        lock.unlock()
                        return
                    }
                    finished = true
                    lock.unlock()
                    cont.resume(returning: value)
                }
            }
            let gate = BiasGate(cont)
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.75) {
                gate.complete(fallbackPrevious)
            }
            sessionQueue.async { [weak self] in
                guard let self, let device = self.currentDevice else {
                    gate.complete(fallbackPrevious)
                    return
                }
                let previousBias = device.exposureTargetBias
                let clamped = AGMath.clamp(ev, min: device.minExposureTargetBias, max: device.maxExposureTargetBias)
                do {
                    try device.lockForConfiguration()
                    device.setExposureTargetBias(clamped) { _ in
                        Task { @MainActor [weak self] in self?.exposureBias = clamped }
                        gate.complete(previousBias)
                    }
                    device.unlockForConfiguration()
                } catch {
                    AGLogger.camera.error("Night Sight EV bias error: \(error.localizedDescription)")
                    gate.complete(previousBias)
                }
            }
        }
    }

    /// Restores the sensor's highest-resolution still-photo format when leaving Video mode.
    public func restoreStillPhotoFormat() {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentDevice else { return }
            self.session.beginConfiguration()
            self.selectHighestResolutionPhotoFormatLocked(for: device)
            let maxDim = AGCapabilityManager.activeFormatMaxPhotoDimensions(for: device)
            if maxDim.width > 0 {
                self.photoOutput.maxPhotoDimensions = maxDim
            }
            self.applyPreferredPixelFormat(prefer10Bit: false)
            self.session.commitConfiguration()
            self.publishDeviceMetadata(device)
        }
    }

    /// Moves the physical focus actuator and genuinely awaits `setFocusModeLocked`'s completion handler.
    /// Returns `true` ONLY when hardware confirmed arrival; returns `false` on timeout or error (never lies!).
    @discardableResult
    public func setManualFocusAndWait(lensPosition: Float) async -> Bool {
        isManualFocusActive = true
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            final class ResumeGate: @unchecked Sendable {
                private let lock = NSLock()
                private var resumed = false
                private let cont: CheckedContinuation<Bool, Never>
                init(_ cont: CheckedContinuation<Bool, Never>) { self.cont = cont }
                func finish(confirmed: Bool) {
                    lock.lock()
                    guard !resumed else {
                        lock.unlock()
                        return
                    }
                    resumed = true
                    lock.unlock()
                    cont.resume(returning: confirmed)
                }
            }
            let gate = ResumeGate(cont)

            // Safety timeout fallback prevents deadlocks while honestly returning `false` (unconfirmed)
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 1.0) {
                gate.finish(confirmed: false)
            }

            sessionQueue.async { [weak self] in
                guard let self, let device = self.currentDevice,
                      device.isFocusModeSupported(.locked),
                      device.isLockingFocusWithCustomLensPositionSupported else {
                    AGLogger.camera.warning("Custom lens position focus unsupported on active camera.")
                    gate.finish(confirmed: false)
                    return
                }
                let clamped = AGMath.clamp(lensPosition, min: 0.0, max: 1.0)
                do {
                    try device.lockForConfiguration()
                    guard device.isLockingFocusWithCustomLensPositionSupported else {
                        device.unlockForConfiguration()
                        gate.finish(confirmed: false)
                        return
                    }
                    device.setFocusModeLocked(lensPosition: clamped) { _ in
                        Task { @MainActor [weak self] in self?.currentLensPosition = clamped }
                        gate.finish(confirmed: true)
                    }
                    device.unlockForConfiguration()
                } catch {
                    AGLogger.camera.error("Manual focus error: \(error.localizedDescription)")
                    gate.finish(confirmed: false)
                }
            }
        }
    }

    public func setManualFocus(lensPosition: Float) {
        isManualFocusActive = true
        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentDevice,
                  device.isFocusModeSupported(.locked),
                  device.isLockingFocusWithCustomLensPositionSupported else {
                AGLogger.camera.warning("Custom lens position focus unsupported on active camera.")
                return
            }
            let clamped = AGMath.clamp(lensPosition, min: 0.0, max: 1.0)
            do {
                try device.lockForConfiguration()
                guard device.isLockingFocusWithCustomLensPositionSupported else {
                    device.unlockForConfiguration()
                    return
                }
                device.setFocusModeLocked(lensPosition: clamped)
                device.unlockForConfiguration()
                Task { @MainActor [weak self] in self?.currentLensPosition = clamped }
            } catch {
                AGLogger.camera.error("Manual focus error: \(error.localizedDescription)")
            }
        }
    }

    public func setAutoFocus() {
        isManualFocusActive = false
        isAFLocked = false
        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentDevice else { return }
            do {
                try device.lockForConfiguration()
                if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
                device.unlockForConfiguration()
            } catch {
                AGLogger.camera.error("Autofocus error: \(error.localizedDescription)")
            }
        }
    }

    public func setFocusAndExposurePoint(_ point: CGPoint, lockAF: Bool = false, lockAE: Bool = false) {
        focusPoint = point
        exposurePoint = point
        setSeparateFocusPoint(point, lock: lockAF)
        setSeparateExposurePoint(point, lock: lockAE)
    }

    public func setSeparateFocusPoint(_ point: CGPoint, lock: Bool = false) {
        focusPoint = point
        isAFLocked = lock
        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentDevice,
                  device.isFocusPointOfInterestSupported else { return }
            let devPt = AGMath.devicePointForViewPoint(
                point,
                rotationAngle: self.currentRotationAngle,
                isMirrored: self.currentIsMirrored
            )
            do {
                try device.lockForConfiguration()
                device.focusPointOfInterest = devPt
                device.focusMode = lock ? .locked : (device.isFocusModeSupported(.autoFocus) ? .autoFocus : .continuousAutoFocus)
                device.unlockForConfiguration()
            } catch {
                AGLogger.camera.error("Focus POI error: \(error.localizedDescription)")
            }
        }
    }

    public func setSeparateExposurePoint(_ point: CGPoint, lock: Bool = false) {
        exposurePoint = point
        isAELocked = lock
        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentDevice,
                  device.isExposurePointOfInterestSupported else { return }
            let devPt = AGMath.devicePointForViewPoint(
                point,
                rotationAngle: self.currentRotationAngle,
                isMirrored: self.currentIsMirrored
            )
            do {
                try device.lockForConfiguration()
                device.exposurePointOfInterest = devPt
                device.exposureMode = lock ? .locked : (device.isExposureModeSupported(.continuousAutoExposure) ? .continuousAutoExposure : .autoExpose)
                device.unlockForConfiguration()
            } catch {
                AGLogger.camera.error("Exposure POI error: \(error.localizedDescription)")
            }
        }
    }

    public func setWhiteBalance(preset: AGWhiteBalancePreset, kelvin: Double? = nil, tint: Double? = nil) {
        whiteBalancePreset = preset
        let k = kelvin ?? preset.kelvin
        let t = tint ?? currentWhiteBalanceTint
        currentWhiteBalanceKelvin = k
        currentWhiteBalanceTint = t

        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentDevice else { return }
            do {
                try device.lockForConfiguration()
                if preset == .auto {
                    if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                        device.whiteBalanceMode = .continuousAutoWhiteBalance
                    }
                } else if device.isWhiteBalanceModeSupported(.locked) {
                    let tempAndTint = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(
                        temperature: Float(AGMath.clamp(k, min: 2000, max: 10000)),
                        tint: Float(AGMath.clamp(t, min: -150, max: 150))
                    )
                    let rawGains = device.deviceWhiteBalanceGains(for: tempAndTint)
                    let maxGain = device.maxWhiteBalanceGain
                    let clampedGains = AVCaptureDevice.WhiteBalanceGains(
                        redGain: AGMath.clamp(rawGains.redGain, min: 1.0, max: maxGain),
                        greenGain: AGMath.clamp(rawGains.greenGain, min: 1.0, max: maxGain),
                        blueGain: AGMath.clamp(rawGains.blueGain, min: 1.0, max: maxGain)
                    )
                    device.setWhiteBalanceModeLocked(with: clampedGains)
                }
                device.unlockForConfiguration()
            } catch {
                AGLogger.camera.error("WB config error: \(error.localizedDescription)")
            }
        }
    }

    /// Samples neutral grey-card white balance from current frame center region via device grey-world lock.
    public func calibrateGreyCardWhiteBalance() {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentDevice,
                  device.isWhiteBalanceModeSupported(.locked) else { return }
            let gains = device.grayWorldDeviceWhiteBalanceGains
            let maxGain = device.maxWhiteBalanceGain
            let clamped = AVCaptureDevice.WhiteBalanceGains(
                redGain: AGMath.clamp(gains.redGain, min: 1.0, max: maxGain),
                greenGain: AGMath.clamp(gains.greenGain, min: 1.0, max: maxGain),
                blueGain: AGMath.clamp(gains.blueGain, min: 1.0, max: maxGain)
            )
            let tt = device.temperatureAndTintValues(for: clamped)
            do {
                try device.lockForConfiguration()
                device.setWhiteBalanceModeLocked(with: clamped)
                device.unlockForConfiguration()
                Task { @MainActor [weak self] in
                    self?.whiteBalancePreset = .manual
                    self?.currentWhiteBalanceKelvin = Double(tt.temperature)
                    self?.currentWhiteBalanceTint = Double(tt.tint)
                    AGHaptics.success()
                }
            } catch {
                AGLogger.camera.error("Grey-card WB error: \(error.localizedDescription)")
            }
        }
    }

    public func setFlashMode(_ mode: AGFlashMode) {
        flashMode = mode
        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentDevice, device.hasTorch else { return }
            do {
                try device.lockForConfiguration()
                device.torchMode = (mode == .torch && device.isTorchModeSupported(.on)) ? .on : .off
                device.unlockForConfiguration()
            } catch {
                AGLogger.camera.error("Torch error: \(error.localizedDescription)")
            }
        }
    }

    public func setVideoStabilizationEnabled(_ enabled: Bool) {
        sessionQueue.async { [weak self] in
            guard let self, let conn = self.videoDataOutput.connection(with: .video), conn.isVideoStabilizationSupported else { return }
            conn.preferredVideoStabilizationMode = enabled ? .auto : .off
        }
    }

    public func applyVideoColorProfile(_ profile: AGVideoColorProfile, resolution: AGVideoResolution, fps: Int, stabilizationEnabled: Bool = true) {
        isConfiguringVideoFormat = true
        sessionQueue.async { [weak self] in
            guard let self else { return }
            _ = self.applyVideoColorProfileLocked(profile: profile, resolution: resolution, fps: fps, stabilizationEnabled: stabilizationEnabled)
        }
    }

    /// Configures and validates the requested video format synchronously on `sessionQueue`,
    /// returning only after hardware format switching and warning publication complete.
    public func applyVideoColorProfileAndWait(
        _ profile: AGVideoColorProfile,
        resolution: AGVideoResolution,
        fps: Int,
        stabilizationEnabled: Bool = true,
        suppressVideoDataRotation: Bool = false
    ) async -> (ok: Bool, warning: String?) {
        isConfiguringVideoFormat = true
        return await withCheckedContinuation { (cont: CheckedContinuation<(ok: Bool, warning: String?), Never>) in
            sessionQueue.async { [weak self] in
                guard let self else {
                    cont.resume(returning: (false, "Camera engine unavailable."))
                    return
                }
                self.suppressVideoDataRotation = suppressVideoDataRotation
                let result = self.applyVideoColorProfileLocked(profile: profile, resolution: resolution, fps: fps, stabilizationEnabled: stabilizationEnabled)
                let angle: CGFloat = suppressVideoDataRotation ? 0 : self.currentRotationAngle
                if let conn = self.videoDataOutput.connection(with: .video), conn.isVideoRotationAngleSupported(angle) {
                    conn.videoRotationAngle = angle
                }
                cont.resume(returning: result)
            }
        }
    }

    private func applyVideoColorProfileLocked(profile: AGVideoColorProfile, resolution: AGVideoResolution, fps: Int, stabilizationEnabled: Bool) -> (ok: Bool, warning: String?) {
        guard let device = self.currentDevice else {
            let msg = "Camera device not ready."
            Task { @MainActor [weak self] in
                self?.lastVideoFormatWarning = msg
                self?.isConfiguringVideoFormat = false
            }
            return (false, msg)
        }
        let prefer10Bit = (profile != .sdr)
        self.session.beginConfiguration()
        defer { self.session.commitConfiguration() }
        // This path explicitly selects activeColorSpace below; prevent automatic wide-color overrides.
        self.session.automaticallyConfiguresCaptureDeviceForWideColor = false

        // Compute actually supported FPS values for this camera + resolution + color profile
        // checking BOTH minFrameRate and maxFrameRate (so a 30-60fps format is NOT misreported as supporting 24fps!).
        let candidateFPS = [24, 30, 60, 120]
        let matchesRange: (AVCaptureDevice.Format, Int) -> Bool = { fmt, target in
            fmt.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= Double(target) + 0.01 && $0.maxFrameRate >= Double(target) - 0.01
            }
        }
        let matchesProfile: (AVCaptureDevice.Format) -> Bool = { fmt in
            if profile == .appleLog2 {
                if #available(iOS 26.0, *) { return fmt.supportedColorSpaces.contains(.appleLog2) }
                return false
            } else if profile == .appleLog {
                return fmt.supportedColorSpaces.contains(.appleLog)
            } else if profile == .hdrHLG {
                return fmt.supportedColorSpaces.contains(.HLG_BT2020)
            } else {
                let sub = CMFormatDescriptionGetMediaSubType(fmt.formatDescription)
                return sub == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
                       sub == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            }
        }
        let supportedFPS = candidateFPS.filter { target in
            device.formats.contains { fmt in
                let dims = CMVideoFormatDescriptionGetDimensions(fmt.formatDescription)
                guard Int(dims.width) >= resolution.width && Int(dims.height) >= resolution.height else { return false }
                return matchesRange(fmt, target) && matchesProfile(fmt)
            }
        }

        var bestFormat: AVCaptureDevice.Format?
        for fmt in device.formats {
            let dims = CMVideoFormatDescriptionGetDimensions(fmt.formatDescription)
            guard Int(dims.width) >= resolution.width && Int(dims.height) >= resolution.height else { continue }
            guard matchesRange(fmt, fps) && matchesProfile(fmt) else { continue }
            bestFormat = fmt
            break
        }

        let warning: String?
        if let fmt = bestFormat {
            do {
                try device.lockForConfiguration()
                device.activeFormat = fmt
                let photoDimensions = AGCapabilityManager.activeFormatMaxPhotoDimensions(for: device)
                if photoDimensions.width > 0 && photoDimensions.height > 0 {
                    self.photoOutput.maxPhotoDimensions = photoDimensions
                }
                let targetDuration = CMTime(value: 1, timescale: CMTimeScale(max(24, fps)))
                device.activeVideoMinFrameDuration = targetDuration
                device.activeVideoMaxFrameDuration = targetDuration

                if profile == .appleLog2 {
                    if #available(iOS 26.0, *), fmt.supportedColorSpaces.contains(.appleLog2) {
                        device.activeColorSpace = .appleLog2
                    }
                } else if profile == .appleLog, fmt.supportedColorSpaces.contains(.appleLog) {
                    device.activeColorSpace = .appleLog
                } else if profile == .hdrHLG, fmt.supportedColorSpaces.contains(.HLG_BT2020) {
                    device.activeColorSpace = .HLG_BT2020
                } else {
                    device.activeColorSpace = .sRGB
                }
                device.unlockForConfiguration()
                warning = nil
            } catch {
                AGLogger.video.error("Failed applying video format: \(error.localizedDescription)")
                warning = "Failed to switch format: \(error.localizedDescription)"
            }
        } else {
            let avail = supportedFPS.isEmpty ? "none for \(profile.rawValue)" : supportedFPS.map { "\($0)fps" }.joined(separator: "/")
            warning = "\(resolution.rawValue) \(fps)fps \(profile.rawValue) unavailable on this lens (supported: \(avail))."
            AGLogger.video.warning("\(warning ?? "")")
        }

        if let conn = self.videoDataOutput.connection(with: .video), conn.isVideoStabilizationSupported {
            conn.preferredVideoStabilizationMode = stabilizationEnabled ? .auto : .off
        }

        let finalOptions = supportedFPS.isEmpty ? [24, 30] : supportedFPS
        Task { @MainActor [weak self] in
            self?.availableVideoFPSOptions = finalOptions.contains(fps) ? finalOptions : (finalOptions + [fps]).sorted()
            self?.lastVideoFormatWarning = warning
            self?.isConfiguringVideoFormat = false
        }

        self.applyPreferredPixelFormat(prefer10Bit: prefer10Bit)
        self.publishDeviceMetadata(device)
        return (warning == nil, warning)
    }

    public func currentDeviceSnapshot() -> AVCaptureDevice? {
        currentDevice
    }

    public func currentSupportedMaxPhotoDimensions() -> [CMVideoDimensions] {
        currentDevice?.activeFormat.supportedMaxPhotoDimensions ?? []
    }

    /// Combines OS `ProcessInfo.ThermalState` with camera-specific `AVCaptureDevice.systemPressureState`
    /// so preview GPU/Vision work throttles proactively before the ISP interrupts capture.
    nonisolated public static func effectiveThermalState(
        thermal: ProcessInfo.ThermalState,
        pressure: AVCaptureDevice.SystemPressureState.Level
    ) -> ProcessInfo.ThermalState {
        let pressureMapped: ProcessInfo.ThermalState
        if pressure == .shutdown || pressure == .critical {
            pressureMapped = .critical
        } else if pressure == .serious {
            pressureMapped = .serious
        } else if pressure == .fair {
            pressureMapped = .fair
        } else {
            pressureMapped = .nominal
        }
        return pressureMapped.rawValue > thermal.rawValue ? pressureMapped : thermal
    }
}

// MARK: - Sample Buffer & Depth Delegates

extension AGCameraEngine: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, AVCaptureDepthDataOutputDelegate {
    nonisolated public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output is AVCaptureAudioDataOutput {
            // Invoke directly on capture queue via lock-protected registry (zero MainActor audio jitter!)
            callbacks.invokeAudioSample(sampleBuffer)
            return
        }
        // Zero-overhead gate: read lock-synchronized flags once per sample buffer
        let flags = frameGate.snapshot()
        if !flags.deliverRaw && !flags.processLive && !flags.runHist {
            return
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        if flags.deliverRaw {
            callbacks.invokeRawVideoSample(pixelBuffer, pts: pts)
        }

        if flags.runHist {
            if let fps = frameGate.tickHistogramFPS(now: CFAbsoluteTimeGetCurrent()) {
                let hist = histogramAnalyzer.analyze(pixelBuffer: pixelBuffer, step: 12)
                Task { @MainActor [weak self] in
                    self?.previewFPS = fps
                    self?.liveHistogram = hist
                }
            }
        }

        if flags.processLive {
            callbacks.invokeVideoFrame(pixelBuffer, pts: pts)
        }
    }

    nonisolated public func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        Task { @MainActor [weak self] in
            self?.droppedFrames += 1
        }
    }

    nonisolated public func depthDataOutput(_ output: AVCaptureDepthDataOutput, didOutput depthData: AVDepthData, timestamp: CMTime, connection: AVCaptureConnection) {
        callbacks.invokeDepthFrame(depthData, pts: timestamp)
    }
}
