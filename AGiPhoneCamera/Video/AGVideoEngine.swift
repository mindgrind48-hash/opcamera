import Foundation
import AVFoundation
import CoreMedia
import CoreImage
import CoreVideo
import Combine
import VideoToolbox
import UIKit

// CoreMedia/CoreVideo buffers are reference-counted and retained by these boxes while
// writerQueue processes them. The boxes cross the @Sendable queue boundary; their
// contained buffers are only read/appended within that serialized writer operation.
private final class IGVideoSendablePixelBuffer: @unchecked Sendable {
    let value: CVPixelBuffer
    init(_ value: CVPixelBuffer) { self.value = value }
}

private final class IGVideoSendableSampleBuffer: @unchecked Sendable {
    let value: CMSampleBuffer
    init(_ value: CMSampleBuffer) { self.value = value }
}

public enum IGVideoError: LocalizedError {
    case cannotAddVideoInput
    case cannotAddAudioInput
    case failedToStartWriter(String)

    public var errorDescription: String? {
        switch self {
        case .cannotAddVideoInput: return "Unable to add video encoder input to AVAssetWriter."
        case .cannotAddAudioInput: return "Unable to add audio encoder input to AVAssetWriter."
        case .failedToStartWriter(let msg): return "Failed to start video recording: \(msg)"
        }
    }
}

private final class IGWriterFinishContext: @unchecked Sendable {
    // AVFoundation writer objects are not declared Sendable by Apple. This context is
    // created while the submission gate is locked and consumed only by the serial writerQueue
    // after closeAndEnqueue has placed a barrier behind all accepted append operations.
    let writer: AVAssetWriter
    let videoInput: AVAssetWriterInput
    let audioInput: AVAssetWriterInput
    let adaptor: AVAssetWriterInputPixelBufferAdaptor

    init(
        writer: AVAssetWriter,
        videoInput: AVAssetWriterInput,
        audioInput: AVAssetWriterInput,
        adaptor: AVAssetWriterInputPixelBufferAdaptor
    ) {
        self.writer = writer
        self.videoInput = videoInput
        self.audioInput = audioInput
        self.adaptor = adaptor
    }
}

@MainActor
public final class AGVideoEngine: ObservableObject {
    @Published public private(set) var isRecording = false
    @Published public private(set) var isFinishing = false
    @Published public private(set) var recordedDurationSeconds: Double = 0.0
    @Published public private(set) var lastRecordedURL: URL? = nil
    @Published public private(set) var lastError: String? = nil
    @Published public private(set) var recordingStats = IGVideoBackpressureSnapshot()
    public var onWriterFailure: ((String) -> Void)?

    private struct WriterSessionConfig: @unchecked Sendable {
        let width: Int
        let height: Int
        let pixelFormat: OSType
        let colorProfile: AGVideoColorProfile
        let colorSpace: CGColorSpace?
        let requestedFPS: Int
    }

    private final class SubmissionGate: @unchecked Sendable {
        private let lock = NSLock()
        private var accepting = false
        private var didReportFailure = false
        private var writer: AVAssetWriter?
        private var videoInput: AVAssetWriterInput?
        private var audioInput: AVAssetWriterInput?
        private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
        private var config: WriterSessionConfig?
        private var startPTS: CMTime?

        func begin(writer: AVAssetWriter, videoInput: AVAssetWriterInput, audioInput: AVAssetWriterInput, adaptor: AVAssetWriterInputPixelBufferAdaptor, config: WriterSessionConfig) {
            lock.lock()
            self.writer = writer
            self.videoInput = videoInput
            self.audioInput = audioInput
            self.adaptor = adaptor
            self.config = config
            self.startPTS = nil
            self.accepting = true
            self.didReportFailure = false
            lock.unlock()
        }

        func ensureSessionStarted(writer: AVAssetWriter, at pts: CMTime) {
            lock.lock()
            let needStart = (startPTS == nil)
            if needStart { startPTS = pts }
            lock.unlock()
            if needStart {
                writer.startSession(atSourceTime: pts)
            }
        }

        func hasStartedSession() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return startPTS != nil
        }

        func snapshotIfAccepting() -> (writer: AVAssetWriter, vIn: AVAssetWriterInput, aIn: AVAssetWriterInput, adaptor: AVAssetWriterInputPixelBufferAdaptor, config: WriterSessionConfig)? {
            lock.lock()
            defer { lock.unlock() }
            guard accepting, let w = writer, let v = videoInput, let a = audioInput, let ad = adaptor, let c = config else {
                return nil
            }
            return (w, v, a, ad, c)
        }

        func enqueueIfAccepting(
            on queue: DispatchQueue,
            _ work: @escaping @Sendable (AVAssetWriter, AVAssetWriterInput, AVAssetWriterInput, AVAssetWriterInputPixelBufferAdaptor, WriterSessionConfig) -> Void
        ) -> Bool {
            lock.lock()
            guard accepting, let w = writer, let v = videoInput, let a = audioInput, let ad = adaptor, let c = config else {
                lock.unlock()
                return false
            }
            queue.async {
                work(w, v, a, ad, c)
            }
            lock.unlock()
            return true
        }

        func closeAndEnqueue(_ queue: DispatchQueue, barrier: @escaping @Sendable () -> Void) {
            lock.lock()
            accepting = false
            queue.async(execute: barrier)
            lock.unlock()
        }

        func markFailureReportedOnce() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !didReportFailure else { return false }
            didReportFailure = true
            accepting = false
            return true
        }

        func currentFinishContext() -> IGWriterFinishContext? {
            lock.lock()
            defer { lock.unlock() }
            guard let w = writer, let v = videoInput, let a = audioInput, let ad = adaptor else {
                return nil
            }
            return IGWriterFinishContext(writer: w, videoInput: v, audioInput: a, adaptor: ad)
        }

        func clear() {
            lock.lock()
            accepting = false
            writer = nil
            videoInput = nil
            audioInput = nil
            adaptor = nil
            config = nil
            startPTS = nil
            lock.unlock()
        }
    }

    private let gate = SubmissionGate()
    private let backpressure = IGVideoBackpressureTracker()
    private var assetWriter: AVAssetWriter?
    private let writerQueue = DispatchQueue(label: "com.mindgrind.igcam.videowriter", qos: .userInitiated)
    /// Strictly bounded FIFO retry rings accessed exclusively on `writerQueue`:
    /// - Audio: 32 × 1024-sample buffers (~130 KB, ~0.68 s at 48 kHz) absorbs keyframe/SSD flushes.
    /// - Video: 3 pixel buffers (~37–50 MB max at 4K) absorbs transient muxer stalls without starving camera buffer pools.
    /// On stop, `requestMediaDataWhenReady(on:)` drains both asynchronously (1.5 s bounded deadline),
    /// and any un-drained remainder is ALWAYS counted via `record*WriterBusyDrops` (never silently wiped).
    private final class RetryBuffers: @unchecked Sendable {
        var audio = IGBoundedRetryQueue<(sample: CMSampleBuffer, pts: CMTime)>(maxItems: 32)
        var video = IGBoundedRetryQueue<(buffer: CVPixelBuffer, pts: CMTime)>(maxItems: 3)

        func clearAll() {
            _ = audio.discardAll()
            _ = video.discardAll()
        }

        func drainAudio(
            into input: AVAssetWriterInput,
            writer: AVAssetWriter,
            backpressure: IGVideoBackpressureTracker,
            onFail: () -> Void
        ) {
            let res = audio.drain(
                isReady: { writer.status == .writing && input.isReadyForMoreMediaData },
                append: { next in
                    if input.append(next.sample) {
                        backpressure.recordAudioAppended(pts: next.pts)
                        return true
                    }
                    return false
                }
            )
            if res.failed {
                let dropped = audio.discardAll()
                backpressure.recordAudioWriterBusyDrops(dropped)
                onFail()
            }
        }

        func drainVideo(
            into input: AVAssetWriterInput,
            adaptor: AVAssetWriterInputPixelBufferAdaptor,
            writer: AVAssetWriter,
            gate: SubmissionGate,
            backpressure: IGVideoBackpressureTracker,
            onFail: () -> Void
        ) {
            let res = video.drain(
                isReady: { writer.status == .writing && input.isReadyForMoreMediaData },
                append: { next in
                    gate.ensureSessionStarted(writer: writer, at: next.pts)
                    if adaptor.append(next.buffer, withPresentationTime: next.pts) {
                        backpressure.recordVideoAppended(pts: next.pts)
                        return true
                    }
                    return false
                }
            )
            if res.failed {
                let dropped = video.discardAll()
                backpressure.recordVideoWriterBusyDrops(dropped)
                onFail()
            }
        }
    }
    private let retryBuffers = RetryBuffers()
    /// 16-bit half-float working CIContext preserves full 10-bit HDR HLG / Apple Log / Log 2 precision during resize/conversion!
    private let ciContext = CIContext(options: [
        .workingFormat: CIFormat.RGBAh,
        .cacheIntermediates: false
    ])
    private var durationTimer: Timer?
    private var recordingStartDate: Date?

    public init() {}

    /// Chooses native YUV 8-bit (`420f`) for SDR and true 10-bit (`x420`) for HDR HLG / Apple Log / Apple Log 2
    /// so we avoid destructive 10-bit -> 8-bit BGRA truncation!
    nonisolated public static func preferredWriterPixelFormat(for colorProfile: AGVideoColorProfile) -> OSType {
        switch colorProfile {
        case .sdr:
            return kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        case .hdrHLG, .appleLog, .appleLog2:
            return kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        }
    }

    /// Resolves output video dimensions respecting physical device orientation, including square
    /// 1:1 sensors (iPhone 17 Pro Max front Center Stage camera) where `width == height` cannot
    /// distinguish upright portrait from landscape!
    nonisolated public static func isPortraitOrientation(imageSize: CGSize, deviceOrientation: UIDeviceOrientation) -> Bool {
        if abs(imageSize.width - imageSize.height) > 4.0 {
            return imageSize.height > imageSize.width
        }
        if deviceOrientation.isLandscape {
            return false
        }
        return true
    }

    /// Resolves output video dimensions respecting device orientation so upright portrait recording
    /// does not center-crop ~68% of the frame and matches rotated `CVPixelBuffer`s for zero-copy passthrough.
    nonisolated public static func resolvedDimensions(for resolution: AGVideoResolution, portrait: Bool) -> (width: Int, height: Int) {
        portrait ? (resolution.height, resolution.width) : (resolution.width, resolution.height)
    }

    /// Maps an unrotated `videoDataOutput` sensor stream + `RotationCoordinator` horizon angle
    /// to writer dimensions and metadata `AVAssetWriterInput.transform` (avoids per-frame pixel rotation).
    nonisolated public static func writerRotationConfig(
        captureAngleDegrees: CGFloat,
        targetPortrait: Bool
    ) -> (writerPortrait: Bool, transform: CGAffineTransform) {
        let normalized = (Int((captureAngleDegrees / 90.0).rounded()) * 90 % 360 + 360) % 360
        switch normalized {
        case 90:
            return (writerPortrait: false, transform: CGAffineTransform(rotationAngle: .pi * 0.5))
        case 270:
            return (writerPortrait: false, transform: CGAffineTransform(rotationAngle: .pi * 1.5))
        case 180:
            return (writerPortrait: targetPortrait, transform: CGAffineTransform(rotationAngle: .pi))
        default:
            return (writerPortrait: targetPortrait, transform: .identity)
        }
    }

    /// Returns `true` for Apple Log and Apple Log 2 so Core Image skips Rec.709 color conversion
    /// and preserves raw logarithmic code values verbatim during any resize.
    nonisolated public static func shouldBypassColorConversion(for colorProfile: AGVideoColorProfile) -> Bool {
        colorProfile == .appleLog || colorProfile == .appleLog2
    }

    /// Promotes 8-bit H.264 to 10-bit HEVC Main10 for HDR HLG / Apple Log / Apple Log 2
    /// so we never feed 10-bit `x420` buffers into an incompatible encoder configuration.
    nonisolated public static func resolvedCodec(requested: AGVideoCodec, colorProfile: AGVideoColorProfile) -> (codec: AGVideoCodec, didPromote: Bool) {
        if colorProfile != .sdr && requested == .h264 {
            return (.hevc, true)
        }
        return (requested, false)
    }

    /// Explicit `AVVideoColorPropertiesKey` tagging.
    /// For Apple Log and Apple Log 2, writer leaves nclc unset (never mis-tagging Log as Rec.709
    /// or Apple Gamut as BT.2020) so hardware `CVBuffer` attachments propagated from capture stay authoritative.
    nonisolated public static func preferredColorProperties(for colorProfile: AGVideoColorProfile) -> [String: Any]? {
        switch colorProfile {
        case .sdr, .appleLog, .appleLog2:
            return nil
        case .hdrHLG:
            return [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020
            ]
        }
    }

    @discardableResult
    public func startRecording(
        resolution: AGVideoResolution,
        fps: Int,
        codec: AGVideoCodec,
        colorProfile: AGVideoColorProfile,
        portrait: Bool = false,
        rotationTransform: CGAffineTransform = .identity,
        externalStorageDirectory: URL? = nil
    ) throws -> Bool {
        guard !isRecording && !isFinishing else {
            lastError = isFinishing ? "Previous recording is still finalizing." : nil
            return false
        }

        let targetDir: URL
        if let ext = externalStorageDirectory, FileManager.default.isWritableFile(atPath: ext.path) {
            targetDir = ext
        } else {
            targetDir = FileManager.default.temporaryDirectory
        }
        let codecResult = Self.resolvedCodec(requested: codec, colorProfile: colorProfile)
        let effectiveCodec = codecResult.codec
        let extName = (effectiveCodec == .proRes422 || effectiveCodec == .proRes422HQ) ? "mov" : "mp4"
        let uniqueSuffix = UUID().uuidString.prefix(8)
        let outURL = targetDir.appendingPathComponent("IGCAM_VIDEO_\(Int(Date().timeIntervalSince1970))_\(uniqueSuffix).\(extName)")
        try? FileManager.default.removeItem(at: outURL)

        let fileType: AVFileType = (extName == "mov") ? .mov : .mp4
        // Note (iOS 27.0+ Beta API): AVAssetWriter.isProVideoStorageSupported / usesProVideoStorage
        // should be evaluated for ProRes on Xcode 27 / iOS 27 SDK (unavailable on iOS 26.5 SDK used in CI).
        let writer = try AVAssetWriter(outputURL: outURL, fileType: fileType)

        let avCodec: AVVideoCodecType
        switch effectiveCodec {
        case .hevc: avCodec = .hevc
        case .h264: avCodec = .h264
        case .proRes422: avCodec = .proRes422
        case .proRes422HQ: avCodec = .proRes422HQ
        }

        let dims = Self.resolvedDimensions(for: resolution, portrait: portrait)
        let w = dims.width
        let h = dims.height
        let chosenFmt = Self.preferredWriterPixelFormat(for: colorProfile)
        let colorSpace: CGColorSpace?
        if Self.shouldBypassColorConversion(for: colorProfile) {
            colorSpace = nil
        } else if colorProfile == .hdrHLG {
            colorSpace = CGColorSpace(name: CGColorSpace.itur_2100_HLG)
        } else {
            colorSpace = CGColorSpace(name: CGColorSpace.itur_709)
        }
        let sessionCfg = WriterSessionConfig(
            width: w,
            height: h,
            pixelFormat: chosenFmt,
            colorProfile: colorProfile,
            colorSpace: colorSpace,
            requestedFPS: fps
        )

        var videoSettings: [String: Any] = [
            AVVideoCodecKey: avCodec,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h
        ]

        if effectiveCodec == .hevc || effectiveCodec == .h264 {
            let bitsPerPixel = resolution == .k4 ? (fps >= 60 ? 0.14 : 0.11) : 0.12
            let bitrate = Int(Double(w * h * max(24, fps)) * bitsPerPixel)
            var compression: [String: Any] = [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoAllowFrameReorderingKey: true
            ]
            // Request Main10 profile for true 10-bit HEVC HDR HLG / Apple Log / Log 2 encoding
            if effectiveCodec == .hevc && colorProfile != .sdr {
                compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
            }
            videoSettings[AVVideoCompressionPropertiesKey] = compression
        }

        if let colorProps = Self.preferredColorProperties(for: colorProfile) {
            videoSettings[AVVideoColorPropertiesKey] = colorProps
        }

        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        vInput.transform = rotationTransform
        guard writer.canAdd(vInput) else {
            throw IGVideoError.cannotAddVideoInput
        }
        writer.add(vInput)

        let aSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 192_000
        ]
        let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: aSettings)
        aInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(aInput) else {
            throw IGVideoError.cannotAddAudioInput
        }
        writer.add(aInput)

        let pxAdaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: vInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: chosenFmt,
                kCVPixelBufferWidthKey as String: w,
                kCVPixelBufferHeightKey as String: h
            ]
        )

        guard writer.startWriting() else {
            let msg = writer.error?.localizedDescription ?? "Unknown AVAssetWriter error"
            lastError = msg
            throw IGVideoError.failedToStartWriter(msg)
        }

        self.assetWriter = writer
        self.recordedDurationSeconds = 0.0
        self.lastError = nil
        self.recordingStartDate = Date()
        writerQueue.async { [retryBuffers] in retryBuffers.clearAll() }
        backpressure.reset(requestedFPS: fps)
        recordingStats = backpressure.snapshot()
        gate.begin(writer: writer, videoInput: vInput, audioInput: aInput, adaptor: pxAdaptor, config: sessionCfg)
        isRecording = true
        AGHaptics.detent()

        durationTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let start = self.recordingStartDate else { return }
                self.recordedDurationSeconds = Date().timeIntervalSince(start)
                self.recordingStats = self.backpressure.snapshot()
            }
        }
        return codecResult.didPromote
    }

    public func recordBakeQueueDrop() {
        backpressure.recordBakeQueueFullDrop()
    }

    public func currentStats() -> IGVideoBackpressureSnapshot {
        backpressure.snapshot()
    }

    nonisolated private func reportWriterFailureIfNeeded(writer: AVAssetWriter, fallback: String) {
        guard writer.status == .failed || writer.status == .cancelled else { return }
        guard gate.markFailureReportedOnce() else { return }
        let msg = writer.error?.localizedDescription ?? fallback
        AGLogger.video.error("AVAssetWriter failed mid-recording: \(msg)")
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.lastError = msg
            self.recordingStats = self.backpressure.snapshot()
            self.onWriterFailure?(msg)
        }
    }

    /// Appends a raw video frame with lock-protected submission gate, monotonic PTS check,
    /// backpressure drop telemetry, zero-copy matching passthrough, and pre-render attachment propagation.
    public func appendVideoFrame(_ pixelBuffer: CVPixelBuffer, presentationTime: CMTime) {
        let sendablePixelBuffer = IGVideoSendablePixelBuffer(pixelBuffer)
        _ = gate.enqueueIfAccepting(on: writerQueue) { [weak self, sendablePixelBuffer] writer, vIn, aIn, adaptor, cfg in
            guard let self else { return }
            let pixelBuffer = sendablePixelBuffer.value
            if writer.status != .writing {
                self.reportWriterFailureIfNeeded(writer: writer, fallback: "Video writer stopped unexpectedly.")
                return
            }
            guard self.backpressure.acceptVideoTimestamp(presentationTime) else { return }
            if let lastQueued = self.retryBuffers.video.lastItem?.pts, CMTimeCompare(presentationTime, lastQueued) <= 0 {
                self.backpressure.recordVideoOutOfOrderDrop()
                return
            }

            // Drain any previously buffered video & audio samples in strict FIFO order first
            self.retryBuffers.drainVideo(into: vIn, adaptor: adaptor, writer: writer, gate: self.gate, backpressure: self.backpressure) {
                self.reportWriterFailureIfNeeded(writer: writer, fallback: "Failed draining buffered video frame.")
            }
            self.retryBuffers.drainAudio(into: aIn, writer: writer, backpressure: self.backpressure) {
                self.reportWriterFailureIfNeeded(writer: writer, fallback: "Failed draining buffered audio sample.")
            }
            guard writer.status == .writing else { return }

            let srcW = CVPixelBufferGetWidth(pixelBuffer)
            let srcH = CVPixelBufferGetHeight(pixelBuffer)
            let srcFmt = CVPixelBufferGetPixelFormatType(pixelBuffer)

            let bufferToAppend: CVPixelBuffer
            if srcW == cfg.width && srcH == cfg.height && srcFmt == cfg.pixelFormat {
                bufferToAppend = pixelBuffer
            } else {
                // Apple doc: adaptor.pixelBufferPool is nil until startSession(atSourceTime:) is called!
                self.gate.ensureSessionStarted(writer: writer, at: presentationTime)
                guard let pool = adaptor.pixelBufferPool else {
                    self.backpressure.recordVideoWriterBusyDrop()
                    return
                }
                var outBuf: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outBuf) == kCVReturnSuccess,
                      let dest = outBuf else {
                    self.backpressure.recordVideoWriterBusyDrop()
                    return
                }

                let bypassColor = Self.shouldBypassColorConversion(for: cfg.colorProfile)
                let srcCI: CIImage = bypassColor
                    ? CIImage(cvPixelBuffer: pixelBuffer, options: [.colorSpace: NSNull()])
                    : CIImage(cvPixelBuffer: pixelBuffer)

                let scaleX = CGFloat(cfg.width) / max(srcCI.extent.width, 1)
                let scaleY = CGFloat(cfg.height) / max(srcCI.extent.height, 1)
                let scale = max(scaleX, scaleY)
                let scaled = srcCI.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                let ox = (scaled.extent.width - CGFloat(cfg.width)) * 0.5
                let oy = (scaled.extent.height - CGFloat(cfg.height)) * 0.5
                let outBounds = CGRect(x: 0, y: 0, width: cfg.width, height: cfg.height)
                let cropped = scaled
                    .cropped(to: CGRect(x: ox, y: oy, width: CGFloat(cfg.width), height: CGFloat(cfg.height)))
                    .transformed(by: CGAffineTransform(translationX: -ox, y: -oy))

                CVBufferPropagateAttachments(pixelBuffer, dest)
                if bypassColor {
                    if cfg.colorProfile == .appleLog,
                       CVBufferCopyAttachment(dest, kCVImageBufferLogTransferFunctionKey, nil) == nil {
                        CVBufferSetAttachment(dest, kCVImageBufferLogTransferFunctionKey, kCVImageBufferLogTransferFunction_AppleLog, .shouldPropagate)
                    }
                    self.ciContext.render(cropped, to: dest, bounds: outBounds, colorSpace: nil)
                } else {
                    let cs = cfg.colorSpace ?? CGColorSpaceCreateDeviceRGB()
                    self.ciContext.render(cropped, to: dest, bounds: outBounds, colorSpace: cs)
                }
                bufferToAppend = dest
            }

            if self.retryBuffers.video.isEmpty && vIn.isReadyForMoreMediaData {
                self.gate.ensureSessionStarted(writer: writer, at: presentationTime)
                if adaptor.append(bufferToAppend, withPresentationTime: presentationTime) {
                    self.backpressure.recordVideoAppended(pts: presentationTime)
                } else {
                    self.reportWriterFailureIfNeeded(writer: writer, fallback: "Failed appending video frame.")
                }
            } else {
                // Bounded 3-frame retry ring absorbs short muxer flushes without starving camera pools
                if self.retryBuffers.video.enqueue((buffer: bufferToAppend, pts: presentationTime)) {
                    self.backpressure.recordVideoWriterBusyDrop()
                }
            }
        }
    }

    public func appendAudioSample(_ sampleBuffer: CMSampleBuffer) {
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let sendableSampleBuffer = IGVideoSendableSampleBuffer(sampleBuffer)
        _ = gate.enqueueIfAccepting(on: writerQueue) { [weak self, sendableSampleBuffer] writer, vIn, aIn, adaptor, _ in
            guard let self else { return }
            let sampleBuffer = sendableSampleBuffer.value
            if writer.status != .writing {
                self.reportWriterFailureIfNeeded(writer: writer, fallback: "Video writer stopped during audio append.")
                return
            }
            // Drain buffered video first so a deferred frame 0 can start the writer session promptly
            self.retryBuffers.drainVideo(into: vIn, adaptor: adaptor, writer: writer, gate: self.gate, backpressure: self.backpressure) {
                self.reportWriterFailureIfNeeded(writer: writer, fallback: "Failed draining buffered video frame.")
            }
            guard writer.status == .writing else { return }
            guard self.gate.hasStartedSession() else { return }
            guard self.backpressure.acceptAudioTimestamp(pts) else { return }
            if let lastQueued = self.retryBuffers.audio.lastItem?.pts, CMTimeCompare(pts, lastQueued) <= 0 {
                self.backpressure.recordAudioOutOfOrderDrop()
                return
            }

            // Drain older buffered audio first to preserve strict chronological order
            self.retryBuffers.drainAudio(into: aIn, writer: writer, backpressure: self.backpressure) {
                self.reportWriterFailureIfNeeded(writer: writer, fallback: "Failed draining buffered audio sample.")
            }
            guard writer.status == .writing else { return }

            if self.retryBuffers.audio.isEmpty && aIn.isReadyForMoreMediaData {
                if aIn.append(sampleBuffer) {
                    self.backpressure.recordAudioAppended(pts: pts)
                } else {
                    self.reportWriterFailureIfNeeded(writer: writer, fallback: "Failed appending audio sample.")
                }
            } else {
                // Bounded 32-sample retry buffer prevents micro-glitches during transient writer backpressure
                if self.retryBuffers.audio.enqueue((sample: sampleBuffer, pts: pts)) {
                    self.backpressure.recordAudioWriterBusyDrop()
                }
            }
        }
    }

    /// Appends a processed `CIImage` (opt-in baked video effects) using immutable `WriterSessionConfig`,
    /// monotonic PTS checking, drop tracking, and pre-render color/log attachment propagation.
    public func appendVideoCIImage(_ image: CIImage, sourceBuffer: CVPixelBuffer, presentationTime: CMTime) {
        let sendableSourceBuffer = IGVideoSendablePixelBuffer(sourceBuffer)
        _ = gate.enqueueIfAccepting(on: writerQueue) { [weak self, sendableSourceBuffer] writer, vIn, aIn, adaptor, cfg in
            guard let self else { return }
            let sourceBuffer = sendableSourceBuffer.value
            if writer.status != .writing {
                self.reportWriterFailureIfNeeded(writer: writer, fallback: "Video writer stopped during baked append.")
                return
            }
            guard self.backpressure.acceptVideoTimestamp(presentationTime) else { return }
            if let lastQueued = self.retryBuffers.video.lastItem?.pts, CMTimeCompare(presentationTime, lastQueued) <= 0 {
                self.backpressure.recordVideoOutOfOrderDrop()
                return
            }

            self.retryBuffers.drainVideo(into: vIn, adaptor: adaptor, writer: writer, gate: self.gate, backpressure: self.backpressure) {
                self.reportWriterFailureIfNeeded(writer: writer, fallback: "Failed draining buffered video frame.")
            }
            self.retryBuffers.drainAudio(into: aIn, writer: writer, backpressure: self.backpressure) {
                self.reportWriterFailureIfNeeded(writer: writer, fallback: "Failed draining buffered audio sample.")
            }
            guard writer.status == .writing else { return }
            // Apple doc: adaptor.pixelBufferPool is nil until startSession(atSourceTime:) is called!
            self.gate.ensureSessionStarted(writer: writer, at: presentationTime)
            guard let pool = adaptor.pixelBufferPool else {
                self.backpressure.recordVideoWriterBusyDrop()
                return
            }
            var outBuf: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outBuf) == kCVReturnSuccess,
                  let dest = outBuf else {
                self.backpressure.recordVideoWriterBusyDrop()
                return
            }

            let scaleX = CGFloat(cfg.width) / max(image.extent.width, 1)
            let scaleY = CGFloat(cfg.height) / max(image.extent.height, 1)
            let scale = max(scaleX, scaleY)
            let shifted = image.transformed(by: CGAffineTransform(translationX: -image.extent.origin.x, y: -image.extent.origin.y)
                .concatenating(CGAffineTransform(scaleX: scale, y: scale)))
            let ox = (shifted.extent.width - CGFloat(cfg.width)) * 0.5
            let oy = (shifted.extent.height - CGFloat(cfg.height)) * 0.5
            let outBounds = CGRect(x: 0, y: 0, width: cfg.width, height: cfg.height)
            let cropped = shifted
                .cropped(to: CGRect(x: ox, y: oy, width: CGFloat(cfg.width), height: CGFloat(cfg.height)))
                .transformed(by: CGAffineTransform(translationX: -ox, y: -oy))

            let bypassColor = Self.shouldBypassColorConversion(for: cfg.colorProfile)
            CVBufferPropagateAttachments(sourceBuffer, dest)
            if bypassColor && cfg.colorProfile == .appleLog,
               CVBufferCopyAttachment(dest, kCVImageBufferLogTransferFunctionKey, nil) == nil {
                CVBufferSetAttachment(dest, kCVImageBufferLogTransferFunctionKey, kCVImageBufferLogTransferFunction_AppleLog, .shouldPropagate)
            }
            self.ciContext.render(cropped, to: dest, bounds: outBounds, colorSpace: bypassColor ? nil : (cfg.colorSpace ?? CGColorSpaceCreateDeviceRGB()))
            if self.retryBuffers.video.isEmpty && vIn.isReadyForMoreMediaData {
                self.gate.ensureSessionStarted(writer: writer, at: presentationTime)
                if adaptor.append(dest, withPresentationTime: presentationTime) {
                    self.backpressure.recordVideoAppended(pts: presentationTime)
                } else {
                    self.reportWriterFailureIfNeeded(writer: writer, fallback: "Failed appending baked video frame.")
                }
            } else {
                if self.retryBuffers.video.enqueue((buffer: dest, pts: presentationTime)) {
                    self.backpressure.recordVideoWriterBusyDrop()
                }
            }
        }
    }

    public func stopRecording() async -> URL? {
        guard isRecording else { return nil }
        isRecording = false
        isFinishing = true
        durationTimer?.invalidate()
        durationTimer = nil
        AGHaptics.shutter()

        guard let writer = assetWriter else {
            gate.clear()
            isFinishing = false
            return nil
        }
        let outURL = writer.outputURL

        // Atomically close new submissions, asynchronously drain any buffered video/audio via
        // `requestMediaDataWhenReady(on: writerQueue)` (1.5 s bounded deadline), explicitly count
        // any un-drained remainder on timeout/failure, and mark each input finished exactly once!
        let finishContext = gate.currentFinishContext()
        let didStartSession = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            final class FinishDrainState: @unchecked Sendable {
                var videoDone = false
                var audioDone = false
                var resumed = false
                var timeoutItem: DispatchWorkItem?
            }
            let drainState = FinishDrainState()

            gate.closeAndEnqueue(writerQueue) { [weak self, finishContext] in
                guard let self else {
                    cont.resume(returning: false)
                    return
                }
                guard let finishContext else {
                    self.backpressure.recordVideoWriterBusyDrops(self.retryBuffers.video.discardAll())
                    self.backpressure.recordAudioWriterBusyDrops(self.retryBuffers.audio.discardAll())
                    cont.resume(returning: self.gate.hasStartedSession())
                    return
                }

                let resumeIfBothDone: @Sendable () -> Void = {
                    guard drainState.videoDone && drainState.audioDone && !drainState.resumed else { return }
                    drainState.resumed = true
                    drainState.timeoutItem?.cancel()
                    drainState.timeoutItem = nil
                    // Query live session-started state AFTER drainVideo so a deferred frame 0 is never discarded!
                    cont.resume(returning: self.gate.hasStartedSession())
                }

                let finishVideo: @Sendable () -> Void = {
                    guard !drainState.videoDone else { return }
                    drainState.videoDone = true
                    let dropped = self.retryBuffers.video.discardAll()
                    if dropped > 0 {
                        self.backpressure.recordVideoWriterBusyDrops(dropped)
                        AGLogger.video.warning("Stop drain dropped \(dropped) buffered video frame(s) after writer stall/failure.")
                    }
                    if finishContext.writer.status == .writing {
                        finishContext.videoInput.markAsFinished()
                    }
                    resumeIfBothDone()
                }

                let finishAudio: @Sendable () -> Void = {
                    guard !drainState.audioDone else { return }
                    drainState.audioDone = true
                    let dropped = self.retryBuffers.audio.discardAll()
                    if dropped > 0 {
                        self.backpressure.recordAudioWriterBusyDrops(dropped)
                        AGLogger.video.warning("Stop drain dropped \(dropped) buffered audio sample(s) after writer stall/failure.")
                    }
                    if finishContext.writer.status == .writing {
                        finishContext.audioInput.markAsFinished()
                    }
                    resumeIfBothDone()
                }

                // Initial immediate drain pass.
                self.retryBuffers.drainVideo(
                    into: finishContext.videoInput,
                    adaptor: finishContext.adaptor,
                    writer: finishContext.writer,
                    gate: self.gate,
                    backpressure: self.backpressure
                ) {
                    self.reportWriterFailureIfNeeded(
                        writer: finishContext.writer,
                        fallback: "Failed draining trailing video frame."
                    )
                }
                self.retryBuffers.drainAudio(
                    into: finishContext.audioInput,
                    writer: finishContext.writer,
                    backpressure: self.backpressure
                ) {
                    self.reportWriterFailureIfNeeded(
                        writer: finishContext.writer,
                        fallback: "Failed draining trailing audio sample."
                    )
                }

                if finishContext.writer.status != .writing || self.retryBuffers.video.isEmpty {
                    finishVideo()
                }
                if finishContext.writer.status != .writing || self.retryBuffers.audio.isEmpty {
                    finishAudio()
                }
                if drainState.resumed { return }

                // Bounded 1.5 s deadline guarantees recording stop can never deadlock on a wedged writer.
                let timeout = DispatchWorkItem { [finishVideo, finishAudio] in
                    finishVideo()
                    finishAudio()
                }
                drainState.timeoutItem = timeout
                self.writerQueue.asyncAfter(deadline: .now() + 1.5, execute: timeout)

                if !drainState.videoDone {
                    finishContext.videoInput.requestMediaDataWhenReady(on: self.writerQueue) { [weak self, finishContext, finishVideo, finishAudio] in
                        guard let self, !drainState.videoDone else { return }
                        self.retryBuffers.drainVideo(
                            into: finishContext.videoInput,
                            adaptor: finishContext.adaptor,
                            writer: finishContext.writer,
                            gate: self.gate,
                            backpressure: self.backpressure
                        ) {
                            self.reportWriterFailureIfNeeded(
                                writer: finishContext.writer,
                                fallback: "Failed draining trailing video frame."
                            )
                        }
                        if finishContext.writer.status != .writing {
                            finishVideo()
                            finishAudio()
                        } else if self.retryBuffers.video.isEmpty {
                            finishVideo()
                        }
                    }
                }
                if !drainState.audioDone {
                    finishContext.audioInput.requestMediaDataWhenReady(on: self.writerQueue) { [weak self, finishContext, finishVideo, finishAudio] in
                        guard let self, !drainState.audioDone else { return }
                        self.retryBuffers.drainAudio(
                            into: finishContext.audioInput,
                            writer: finishContext.writer,
                            backpressure: self.backpressure
                        ) {
                            self.reportWriterFailureIfNeeded(
                                writer: finishContext.writer,
                                fallback: "Failed draining trailing audio sample."
                            )
                        }
                        if finishContext.writer.status != .writing {
                            finishVideo()
                            finishAudio()
                        } else if self.retryBuffers.audio.isEmpty {
                            finishAudio()
                        }
                    }
                }
            }
        }

        if !didStartSession || writer.status != .writing {
            if writer.status == .writing {
                writer.cancelWriting()
            }
            let errMsg = writer.error?.localizedDescription ?? (!didStartSession ? "No frames were recorded." : "Recording failed before finish.")
            try? FileManager.default.removeItem(at: outURL)
            gate.clear()
            assetWriter = nil
            recordingStats = backpressure.snapshot()
            isFinishing = false
            lastError = errMsg
            return nil
        }

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            writer.finishWriting { cont.resume() }
        }

        gate.clear()
        assetWriter = nil
        recordingStats = backpressure.snapshot()
        isFinishing = false

        if writer.status == .completed {
            lastRecordedURL = outURL
            return outURL
        } else {
            lastError = writer.error?.localizedDescription ?? "Recording failed."
            return nil
        }
    }
}
