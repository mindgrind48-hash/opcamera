import Foundation
import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import UIKit
import CoreVideo

public struct AGCapturedFrameData: @unchecked Sendable {
    public let processedData: Data?
    public let rawDNGData: Data?
    public let bayerRawBuffer: AGBayerRAWBuffer?
    public let livePhotoMovieURL: URL?
    public let depthData: AVDepthData?
    public let portraitEffectsMatte: AVPortraitEffectsMatte?
    public let skinMatteCIImage: CIImage?
    public let hairMatteCIImage: CIImage?
    public let portraitMatteCIImage: CIImage?
    public let metadata: [String: Any]
    public let formatUsed: AGCaptureFormat
    public let wasFallbackFromRAW: Bool
    public let fallbackExplanation: String?
    public let exposureBiasUsed: Float
}

public enum AGCaptureError: LocalizedError {
    case noActiveOutput
    case captureCancelled
    case formatUnavailable(String)
    case focusLockTimedOut(Float)
    case encodingFailed
    case bracketUnsupported
    case bracketTimedOut
    case bracketIncomplete(expected: Int, received: Int)

    public var errorDescription: String? {
        switch self {
        case .noActiveOutput: return "Camera output is not ready."
        case .captureCancelled: return "Capture was cancelled."
        case .formatUnavailable(let msg): return msg
        case .focusLockTimedOut(let pos): return String(format: "Lens failed to confirm focus lock at %.2f.", pos)
        case .encodingFailed: return "Failed to encode image file."
        case .bracketUnsupported: return "This camera format does not support a multi-frame exposure bracket."
        case .bracketTimedOut: return "Exposure bracket timed out. The shutter has been released."
        case .bracketIncomplete(let expected, let received): return "Exposure bracket incomplete: expected \(expected) frames, received \(received)."
        }
    }
}

public final class AGCaptureEngine: NSObject, @unchecked Sendable {
    private let photoOutput: AVCapturePhotoOutput
    private var activeDelegates: [Int64: AGPhotoCaptureDelegateProxy] = [:]
    private let lock = NSLock()
    private var timerTask: Task<Void, Never>?

    public init(photoOutput: AVCapturePhotoOutput) {
        self.photoOutput = photoOutput
        super.init()
    }

    /// Captures a single photo respecting user format, resolution, flash, Live Photo, and zero-shutter-lag settings.
    /// Explicitly reports when Bayer RAW / ProRAW falls back to processed capture rather than substituting silently.
    public func capturePhoto(
        format: AGCaptureFormat,
        resolution: AGResolutionPreference,
        flashMode: AGFlashMode,
        livePhoto: Bool,
        zeroShutterLag: Bool,
        enableDepth: Bool,
        embedSemanticMattes: Bool = false,
        supportedDimensions: [CMVideoDimensions] = []
    ) async throws -> AGCapturedFrameData {
        var resolvedFormat = format
        var fellBack = false
        var fallbackNote: String?

        let settings: AVCapturePhotoSettings
        let availableRaw = photoOutput.availableRawPhotoPixelFormatTypes
        let bayerType = availableRaw.first { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }
        let proRAWType = availableRaw.first { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }

        switch format {
        case .bayerRAW:
            if let bayer = bayerType {
                settings = AVCapturePhotoSettings(rawPixelFormatType: bayer)
            } else if let pro = proRAWType {
                settings = AVCapturePhotoSettings(rawPixelFormatType: pro)
                resolvedFormat = .proRAW
                fellBack = true
                fallbackNote = "Bayer RAW unavailable on this lens/format; captured Apple ProRAW DNG instead."
            } else {
                settings = makeProcessedSettings(codec: .hevc)
                resolvedFormat = .heif
                fellBack = true
                fallbackNote = "RAW unavailable on this lens/format; captured processed HEIF."
            }
        case .proRAW:
            if let pro = proRAWType, photoOutput.isAppleProRAWEnabled {
                settings = AVCapturePhotoSettings(rawPixelFormatType: pro)
            } else if let bayer = bayerType {
                settings = AVCapturePhotoSettings(rawPixelFormatType: bayer)
                resolvedFormat = .bayerRAW
                fellBack = true
                fallbackNote = "Apple ProRAW unavailable; captured Bayer RAW DNG instead."
            } else {
                settings = makeProcessedSettings(codec: .hevc)
                resolvedFormat = .heif
                fellBack = true
                fallbackNote = "ProRAW unavailable on this lens/format; captured processed HEIF."
            }
        case .rawPlusHEIF:
            if let raw = bayerType ?? proRAWType {
                let processedFormat: [String: Any] = photoOutput.availablePhotoCodecTypes.contains(.hevc)
                    ? [AVVideoCodecKey: AVVideoCodecType.hevc]
                    : [AVVideoCodecKey: AVVideoCodecType.jpeg]
                settings = AVCapturePhotoSettings(rawPixelFormatType: raw, processedFormat: processedFormat)
            } else {
                settings = makeProcessedSettings(codec: .hevc)
                resolvedFormat = .heif
                fellBack = true
                fallbackNote = "RAW+HEIF unavailable on this lens; captured HEIF only."
            }
        case .jpeg:
            settings = makeProcessedSettings(codec: .jpeg)
        case .tiff:
            settings = makeProcessedSettings(codec: .hevc) // Re-encoded losslessly to TIFF via ImageIO in AGPhotoLibraryEngine
        case .heif:
            settings = makeProcessedSettings(codec: .hevc)
        }

        // Flash mapping
        switch flashMode {
        case .off, .torch: settings.flashMode = .off
        case .auto: settings.flashMode = photoOutput.supportedFlashModes.contains(.auto) ? .auto : .off
        case .on: settings.flashMode = photoOutput.supportedFlashModes.contains(.on) ? .on : .off
        }

        // Clamp genuine Bayer RAW to 12MP (Quad-Bayer 48MP sensors only expose 12MP native Bayer RAW).
        let effectiveResolution: AGResolutionPreference = (resolvedFormat == .bayerRAW) ? .standard12MP : resolution
        let ceiling = photoOutput.maxPhotoDimensions
        if let targetDims = AGCapabilityManager.bestPhotoDimensions(
            from: supportedDimensions,
            preference: effectiveResolution,
            outputCeiling: ceiling
        ) {
            settings.maxPhotoDimensions = targetDims
        } else if ceiling.width > 0 && ceiling.height > 0 {
            settings.maxPhotoDimensions = ceiling
        }

        // Bayer RAW doesn't benefit from the processed-photo fusion path; prioritize delivery speed.
        // Processed HEIF and ProRAW retain the configured quality preference.
        if resolvedFormat == .bayerRAW {
            settings.photoQualityPrioritization = .speed
        } else {
            settings.photoQualityPrioritization = zeroShutterLag && !format.isRAW ? .speed : photoOutput.maxPhotoQualityPrioritization
        }

        // AVFoundation validates these settings when capturePhoto is invoked. Request semantic
        // segmentation only when both depth and Portrait Effects Matte delivery are enabled.
        let allowMattes = !resolvedFormat.isRAW && resolvedFormat != .jpeg
        let canDeliverDepth = photoOutput.isDepthDataDeliverySupported && photoOutput.isDepthDataDeliveryEnabled
        let canDeliverPortraitMatte = canDeliverDepth && photoOutput.isPortraitEffectsMatteDeliverySupported && photoOutput.isPortraitEffectsMatteDeliveryEnabled
        if allowMattes && (enableDepth || embedSemanticMattes) && canDeliverDepth {
            settings.isDepthDataDeliveryEnabled = true
            settings.embedsDepthDataInPhoto = enableDepth
            if canDeliverPortraitMatte {
                settings.isPortraitEffectsMatteDeliveryEnabled = true
                settings.embedsPortraitEffectsMatteInPhoto = enableDepth
                let mattes = photoOutput.enabledSemanticSegmentationMatteTypes
                if !mattes.isEmpty {
                    settings.enabledSemanticSegmentationMatteTypes = mattes
                    // Preserve camera-generated semantic mattes in the HEIF so the Apple
                    // Photos Soft Skin / Styles 3 path can use the real capture mattes.
                    settings.embedsSemanticSegmentationMattesInPhoto = embedSemanticMattes
                }
            }
        }

        // Live Photo movie (only compatible with non-RAW single captures)
        if livePhoto && !format.isRAW && photoOutput.isLivePhotoCaptureEnabled {
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("ag_live_\(UUID().uuidString).mov")
            settings.livePhotoMovieFileURL = tempURL
        }

        let targetFormat = resolvedFormat
        let didFallback = fellBack
        let note = fallbackNote

        return try await withCheckedThrowingContinuation { continuation in
            let uniqueID = settings.uniqueID
            let proxy = AGPhotoCaptureDelegateProxy(
                expectedFormat: targetFormat,
                wasFallback: didFallback,
                fallbackNote: note,
                exposureBiasUsed: 0
            ) { [weak self] result in
                self?.removeDelegate(id: uniqueID)
                continuation.resume(with: result)
            }
            self.storeDelegate(proxy, id: uniqueID)
            self.photoOutput.capturePhoto(with: settings, delegate: proxy)
        }
    }

    /// Pure capability-gated bracket planner, also used by simulator unit tests.
    /// RAW bursts keep an odd frame count so the centre slot is the EV-zero reference.
    public static func validatedExposureBracketOffsets(
        frameCount: Int,
        spreadEV: Double,
        maxBracketCount: Int,
        requireOddCount: Bool
    ) throws -> [Float] {
        let minimum = requireOddCount ? 3 : 2
        guard maxBracketCount >= minimum, spreadEV.isFinite else {
            throw AGCaptureError.bracketUnsupported
        }

        // Bound RAW bursts to five frames for predictable peak memory on mobile devices.
        var maximum = min(maxBracketCount, OPCameraTuningConfig.PhotonHDR.maximumBracketFrames)
        if requireOddCount && maximum.isMultiple(of: 2) {
            maximum -= 1
        }
        guard maximum >= minimum else { throw AGCaptureError.bracketUnsupported }

        let requested = min(max(frameCount, minimum), maximum)
        let count = requireOddCount && requested.isMultiple(of: 2) ? requested - 1 : requested
        guard count >= minimum else { throw AGCaptureError.bracketUnsupported }

        let safeSpread = min(max(abs(spreadEV), 0.5), 4.0)
        let generated = AGMath.bracketEVOffsets(count: count, spreadEV: safeSpread)
        // AGMath creates an odd, zero-centred sequence. When the hardware can only
        // deliver an even count, drop the centre exposure and retain symmetric endpoints;
        // never truncate one side of the highlight/shadow bracket.
        let planned: [Float]
        if count.isMultiple(of: 2) {
            let half = count / 2
            planned = Array(generated.prefix(half)) + Array(generated.suffix(half))
        } else {
            planned = generated
        }
        guard planned.count >= minimum,
              planned.count <= maximum,
              !requireOddCount || (!planned.count.isMultiple(of: 2) && abs(planned[planned.count / 2]) < 0.0001) else {
            throw AGCaptureError.bracketUnsupported
        }
        return planned
    }

    /// Captures a genuine multi-frame exposure bracket for IG Smart HDR Fusion, honoring requested 12/24/48MP resolution.
    public func captureExposureBracket(
        frameCount: Int,
        spreadEV: Double,
        preferRAW: Bool,
        resolution: AGResolutionPreference = .balanced24MP,
        supportedDimensions: [CMVideoDimensions] = []
    ) async throws -> [AGCapturedFrameData] {
        let maxBracket = photoOutput.maxBracketedCapturePhotoCount
        let trimmedOffsets = try Self.validatedExposureBracketOffsets(
            frameCount: frameCount,
            spreadEV: spreadEV,
            maxBracketCount: maxBracket,
            requireOddCount: preferRAW
        )
        let bracketSettings: [AVCaptureAutoExposureBracketedStillImageSettings] = trimmedOffsets.map {
            AVCaptureAutoExposureBracketedStillImageSettings.autoExposureSettings(exposureTargetBias: $0)
        }

        // Bracket settings require Bayer RAW, not simply a non-ProRAW value.
        let rawType = preferRAW
            ? photoOutput.availableRawPhotoPixelFormatTypes.first { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }
            : nil
        let processedFmt: [String: Any]? = rawType == nil
            ? [AVVideoCodecKey: photoOutput.availablePhotoCodecTypes.contains(.hevc) ? AVVideoCodecType.hevc : AVVideoCodecType.jpeg]
            : nil

        let settings = AVCapturePhotoBracketSettings(
            rawPixelFormatType: rawType ?? 0,
            processedFormat: processedFmt,
            bracketedSettings: bracketSettings
        )
        // Genuine Bayer RAW brackets are hardware-limited to 12MP on 48MP Quad-Bayer sensors.
        let effectiveBracketRes: AGResolutionPreference = (rawType != nil) ? .standard12MP : resolution
        let ceiling = photoOutput.maxPhotoDimensions
        if let targetDims = AGCapabilityManager.bestPhotoDimensions(
            from: supportedDimensions,
            preference: effectiveBracketRes,
            outputCeiling: ceiling
        ) {
            settings.maxPhotoDimensions = targetDims
        } else if ceiling.width > 0 && ceiling.height > 0 {
            settings.maxPhotoDimensions = ceiling
        }
        if photoOutput.isLensStabilizationDuringBracketedCaptureSupported {
            settings.isLensStabilizationEnabled = true
        }

        let lifecycle = AGBracketCaptureLifecycleBox()
        let watchdog = AGBracketCaptureWatchdog(lifecycle: lifecycle)
        watchdog.schedule(after: 35)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let uniqueID = settings.uniqueID
                let proxy = AGBracketCaptureDelegateProxy(
                    offsets: trimmedOffsets,
                    format: rawType != nil ? .bayerRAW : .heif,
                    onCaptureFinished: { [weak self] in
                        self?.removeDelegate(id: uniqueID)
                    }
                ) { [weak lifecycle] result in
                    watchdog.cancel()
                    lifecycle?.markCompleted()
                    continuation.resume(with: result)
                }

                // Cancellation or timeout may arrive before the continuation installs its
                // delegate. In that case install() completes the continuation without starting
                // an AVFoundation request.
                guard lifecycle.install(proxy) else { return }
                self.storeDelegate(proxy, id: uniqueID)
                self.photoOutput.capturePhoto(with: settings, delegate: proxy)
            }
        } onCancel: {
            watchdog.cancel()
            lifecycle.cancel()
        }
    }

    /// Captures a multi-frame Night Sight burst (Bayer RAW bracket when supported on back cameras,
    /// processed bracket or rapid sequential burst fallback when hardware brackets are unavailable).
    public func captureNightSightBurst(
        preferRAW: Bool,
        supportedDimensions: [CMVideoDimensions] = []
    ) async throws -> [AGCapturedFrameData] {
        let maxBracket = photoOutput.maxBracketedCapturePhotoCount
        let hasBayer = preferRAW && photoOutput.availableRawPhotoPixelFormatTypes.contains {
            AVCapturePhotoOutput.isBayerRAWPixelFormat($0)
        }
        if maxBracket >= 3 {
            do {
                let batchA = try await captureExposureBracket(
                    frameCount: 3,
                    spreadEV: hasBayer ? 1.2 : 1.0,
                    preferRAW: hasBayer,
                    resolution: .standard12MP,
                    supportedDimensions: supportedDimensions
                )
                return batchA
            } catch {
                AGLogger.hdr.warning("Night Sight hardware bracket unavailable (\(error.localizedDescription)); using rapid sequential burst.")
            }
        }
        var frames: [AGCapturedFrameData] = []
        let targetFormat: AGCaptureFormat = hasBayer ? .bayerRAW : .heif
        for _ in 0..<4 {
            try Task.checkCancellation()
            let frame = try await capturePhoto(
                format: targetFormat,
                resolution: .standard12MP,
                flashMode: .off,
                livePhoto: false,
                zeroShutterLag: true,
                enableDepth: false,
                embedSemanticMattes: false,
                supportedDimensions: supportedDimensions
            )
            frames.append(frame)
        }
        return frames
    }

    /// Pure focus-bracket execution engine (unit-testable without real camera hardware).
    /// Retries focus lock once per step, throws `AGCaptureError.focusLockTimedOut` if unconfirmed,
    /// and ALWAYS calls `restoreAutoFocus()` on success, failure, or cancellation.
    public static func runFocusBracketSequence<Frame>(
        steps: Int,
        nearPosition: Float = 0.08,
        farPosition: Float = 0.92,
        dampingNanoseconds: UInt64 = 180_000_000,
        setFocus: (Float) async -> Bool,
        captureFrame: () async throws -> Frame,
        restoreAutoFocus: () async -> Void
    ) async throws -> [Frame] {
        let safeSteps = max(2, min(steps, 12))
        var results: [Frame] = []
        do {
            for i in 0..<safeSteps {
                try Task.checkCancellation()
                let t = Float(i) / Float(safeSteps - 1)
                let pos = nearPosition + (farPosition - nearPosition) * t
                var confirmed = await setFocus(pos)
                if !confirmed {
                    try Task.checkCancellation()
                    confirmed = await setFocus(pos)
                }
                guard confirmed else {
                    throw AGCaptureError.focusLockTimedOut(pos)
                }
                try Task.checkCancellation()
                if dampingNanoseconds > 0 {
                    try await Task.sleep(nanoseconds: dampingNanoseconds)
                }
                try Task.checkCancellation()
                results.append(try await captureFrame())
            }
            await restoreAutoFocus()
            return results
        } catch {
            await restoreAutoFocus()
            throw error
        }
    }

    /// Captures a focus-bracket sequence stepping `lensPosition` from `near` to `far`,
    /// honoring active-format `supportedDimensions` so frames stay at 12MP (avoiding 48MP Jetsam spikes)
    /// and always restoring autofocus even if any capture throws an error.
    public func captureFocusBracket(
        cameraEngine: AGCameraEngine,
        steps: Int,
        nearPosition: Float = 0.08,
        farPosition: Float = 0.92,
        supportedDimensions: [CMVideoDimensions] = []
    ) async throws -> [AGCapturedFrameData] {
        let resolvedDims = supportedDimensions.isEmpty
            ? await cameraEngine.currentSupportedMaxPhotoDimensions()
            : supportedDimensions
        return try await Self.runFocusBracketSequence(
            steps: steps,
            nearPosition: nearPosition,
            farPosition: farPosition,
            setFocus: { pos in await cameraEngine.setManualFocusAndWait(lensPosition: pos) },
            captureFrame: {
                try await self.capturePhoto(
                    format: .heif,
                    resolution: .standard12MP,
                    flashMode: .off,
                    livePhoto: false,
                    zeroShutterLag: false,
                    enableDepth: false,
                    supportedDimensions: resolvedDims
                )
            },
            restoreAutoFocus: { await cameraEngine.setAutoFocus() }
        )
    }

    /// Inspects actual EXIF-oriented pixel dimensions directly from encoded image bytes
    /// without decoding the full bitmap (used for exact crop/depth-alignment decisions!).
    public static func imageDimensions(from data: Data) -> CGSize? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              w > 0, h > 0 else {
            return nil
        }
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        // EXIF orientations 5, 6, 7, 8 rotate the pixel buffer by 90°/270°
        if orientation >= 5 && orientation <= 8 {
            return CGSize(width: h, height: w)
        }
        return CGSize(width: w, height: h)
    }

    /// Encodes a `CGImage` to TIFF / JPEG / HEIF bytes via `ImageIO`, preserving colour space, metadata,
    /// and (when provided on HEIC) `AVDepthData` + `AVPortraitEffectsMatte` auxiliary data so Apple Photos
    /// keeps editable Portrait Depth (`ƒ`) controls!
    public static func encodeImage(
        _ cgImage: CGImage,
        as format: AGCaptureFormat,
        metadata: [String: Any] = [:],
        quality: Double = 0.95,
        depthData: AVDepthData? = nil,
        portraitEffectsMatte: AVPortraitEffectsMatte? = nil
    ) -> Data? {
        let utType: UTType
        switch format {
        case .tiff: utType = .tiff
        case .jpeg: utType = .jpeg
        case .heif, .rawPlusHEIF, .bayerRAW, .proRAW: utType = .heic
        }
        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutable, utType.identifier as CFString, 1, nil) else {
            return nil
        }
        var props = metadata
        // Rendered CGImage pixels are already orientation-normalized by the CI pipeline.
        // Do not carry the source EXIF rotation forward or Photos will rotate them again.
        props[kCGImagePropertyOrientation as String] = 1
        var tiffProperties = (props[kCGImagePropertyTIFFDictionary as String] as? [String: Any]) ?? [:]
        tiffProperties[kCGImagePropertyTIFFOrientation as String] = 1
        props[kCGImagePropertyTIFFDictionary as String] = tiffProperties
        if format == .jpeg || format == .heif {
            props[kCGImageDestinationLossyCompressionQuality as String] = AGMath.clamp(quality, min: 0.4, max: 1.0)
        }
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)

        if utType == .heic {
            if let depthData {
                var auxType: NSString?
                if let info = depthData.dictionaryRepresentation(forAuxiliaryDataType: &auxType), let auxType {
                    CGImageDestinationAddAuxiliaryDataInfo(dest, auxType, info as CFDictionary)
                }
            }
            if let portraitEffectsMatte {
                var auxType: NSString?
                if let info = portraitEffectsMatte.dictionaryRepresentation(forAuxiliaryDataType: &auxType), let auxType {
                    CGImageDestinationAddAuxiliaryDataInfo(dest, auxType, info as CFDictionary)
                }
            }
        }

        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutable as Data
    }

    public func cancelPendingTimer() {
        timerTask?.cancel()
        timerTask = nil
    }

    private func makeProcessedSettings(codec: AVVideoCodecType) -> AVCapturePhotoSettings {
        if photoOutput.availablePhotoCodecTypes.contains(codec) {
            return AVCapturePhotoSettings(format: [AVVideoCodecKey: codec])
        }
        return AVCapturePhotoSettings()
    }

    private func storeDelegate(_ delegate: AGPhotoCaptureDelegateProxy, id: Int64) {
        lock.lock()
        activeDelegates[id] = delegate
        lock.unlock()
    }

    private func removeDelegate(id: Int64) {
        lock.lock()
        activeDelegates.removeValue(forKey: id)
        lock.unlock()
    }
}

// MARK: - Delegate Proxies

private class AGPhotoCaptureDelegateProxy: NSObject, AVCapturePhotoCaptureDelegate {
    let expectedFormat: AGCaptureFormat
    let wasFallback: Bool
    let fallbackNote: String?
    let exposureBiasUsed: Float
    private let completion: (Result<AGCapturedFrameData, Error>) -> Void
    private var processedData: Data?
    private var rawData: Data?
    private var bayerRawBuffer: AGBayerRAWBuffer?
    private var depthData: AVDepthData?
    private var portraitEffectsMatte: AVPortraitEffectsMatte?
    private var skinMatte: CIImage?
    private var hairMatte: CIImage?
    private var portraitMatteCI: CIImage?
    private var metadata: [String: Any] = [:]
    private var movieURL: URL?
    private var didFinish = false

    init(
        expectedFormat: AGCaptureFormat,
        wasFallback: Bool,
        fallbackNote: String?,
        exposureBiasUsed: Float,
        completion: @escaping (Result<AGCapturedFrameData, Error>) -> Void
    ) {
        self.expectedFormat = expectedFormat
        self.wasFallback = wasFallback
        self.fallbackNote = fallbackNote
        self.exposureBiasUsed = exposureBiasUsed
        self.completion = completion
    }

    private func orientedMatteImage(_ pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) -> CIImage {
        let oriented = CIImage(cvPixelBuffer: pixelBuffer).oriented(forExifOrientation: Int32(orientation.rawValue))
        let extent = oriented.extent
        return oriented.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error {
            finish(.failure(error))
            return
        }

        // RAW+HEIF invokes this callback for each resource. The RAW half can arrive after the
        // processed half and has no depth/mattes, so do not overwrite good data with nil values.
        if !photo.metadata.isEmpty && (!photo.isRawPhoto || metadata.isEmpty) {
            metadata = photo.metadata
        }
        let rawOrientation = (photo.metadata[kCGImagePropertyOrientation as String] as? NSNumber)?.uint32Value ?? 1
        let exifOrientation = CGImagePropertyOrientation(rawValue: rawOrientation) ?? .up

        if photo.isRawPhoto {
            rawData = photo.fileDataRepresentation() ?? rawData
            bayerRawBuffer = AGBayerRAWBuffer.copy(from: photo.pixelBuffer) ?? bayerRawBuffer
            return
        }

        processedData = photo.fileDataRepresentation() ?? processedData
        if let rawDepth = photo.depthData {
            depthData = rawDepth.applyingExifOrientation(exifOrientation)
        }
        if let rawPortraitMatte = photo.portraitEffectsMatte {
            let orientedMatte = rawPortraitMatte.applyingExifOrientation(exifOrientation)
            portraitEffectsMatte = orientedMatte
            portraitMatteCI = CIImage(cvPixelBuffer: orientedMatte.mattingImage)
        }
        if let rawSkin = photo.semanticSegmentationMatte(for: .skin) {
            skinMatte = orientedMatteImage(rawSkin.mattingImage, orientation: exifOrientation)
        }
        if let rawHair = photo.semanticSegmentationMatte(for: .hair) {
            hairMatte = orientedMatteImage(rawHair.mattingImage, orientation: exifOrientation)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingLivePhotoToMovieFileAt outputFileURL: URL, duration: CMTime, photoDisplayTime: CMTime, resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        if error == nil {
            movieURL = outputFileURL
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        if let error {
            finish(.failure(error))
            return
        }
        let frame = AGCapturedFrameData(
            processedData: processedData,
            rawDNGData: rawData,
            bayerRawBuffer: bayerRawBuffer,
            livePhotoMovieURL: movieURL,
            depthData: depthData,
            portraitEffectsMatte: portraitEffectsMatte,
            skinMatteCIImage: skinMatte,
            hairMatteCIImage: hairMatte,
            portraitMatteCIImage: portraitMatteCI,
            metadata: metadata,
            formatUsed: expectedFormat,
            wasFallbackFromRAW: wasFallback,
            fallbackExplanation: fallbackNote,
            exposureBiasUsed: exposureBiasUsed
        )
        finish(.success(frame))
    }

    fileprivate func finish(_ result: Result<AGCapturedFrameData, Error>) {
        guard !didFinish else { return }
        didFinish = true
        completion(result)
    }
}

private final class AGBracketCaptureDelegateProxy: AGPhotoCaptureDelegateProxy {
    private let offsets: [Float]
    private let bracketCompletion: (Result<[AGCapturedFrameData], Error>) -> Void
    private let onCaptureFinished: () -> Void
    private let stateLock = NSLock()
    private var framesByPhotoCount: [Int: AGCapturedFrameData] = [:]
    private var didCompleteRequest = false
    private var didFinishCapture = false

    init(
        offsets: [Float],
        format: AGCaptureFormat,
        onCaptureFinished: @escaping () -> Void,
        completion: @escaping (Result<[AGCapturedFrameData], Error>) -> Void
    ) {
        self.offsets = offsets
        self.onCaptureFinished = onCaptureFinished
        self.bracketCompletion = completion
        super.init(expectedFormat: format, wasFallback: false, fallbackNote: nil, exposureBiasUsed: 0) { _ in }
    }

    private func orientedMatteImage(_ pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) -> CIImage {
        let oriented = CIImage(cvPixelBuffer: pixelBuffer)
            .oriented(forExifOrientation: Int32(orientation.rawValue))
        let extent = oriented.extent
        return oriented.transformed(
            by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
        )
    }

    override func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error {
            complete(.failure(error))
            return
        }

        // AVCapturePhoto.photoCount is the 1-based result index for this request. Do not
        // infer an exposure slot from callback arrival count.
        let index = photo.photoCount - 1
        guard offsets.indices.contains(index) else {
            complete(.failure(AGCaptureError.formatUnavailable("Camera returned an out-of-range bracket photoCount.")))
            return
        }

        let rawBuffer = photo.isRawPhoto ? AGBayerRAWBuffer.copy(from: photo.pixelBuffer) : nil
        let rawData = photo.isRawPhoto ? photo.fileDataRepresentation() : nil
        let orientationRaw = (photo.metadata[kCGImagePropertyOrientation as String] as? NSNumber)?.uint32Value ?? 1
        let captureOrientation = CGImagePropertyOrientation(rawValue: orientationRaw) ?? .up
        let orientedPortraitMatte = photo.portraitEffectsMatte?.applyingExifOrientation(captureOrientation)
        let frame = AGCapturedFrameData(
            processedData: photo.isRawPhoto ? nil : photo.fileDataRepresentation(),
            rawDNGData: rawData,
            bayerRawBuffer: rawBuffer,
            livePhotoMovieURL: nil,
            depthData: photo.depthData?.applyingExifOrientation(captureOrientation),
            portraitEffectsMatte: orientedPortraitMatte,
            skinMatteCIImage: photo.semanticSegmentationMatte(for: .skin).map {
                orientedMatteImage($0.mattingImage, orientation: captureOrientation)
            },
            hairMatteCIImage: photo.semanticSegmentationMatte(for: .hair).map {
                orientedMatteImage($0.mattingImage, orientation: captureOrientation)
            },
            portraitMatteCIImage: orientedPortraitMatte.map { CIImage(cvPixelBuffer: $0.mattingImage) },
            metadata: photo.metadata,
            formatUsed: expectedFormat,
            wasFallbackFromRAW: false,
            fallbackExplanation: nil,
            exposureBiasUsed: offsets[index]
        )

        stateLock.lock()
        let duplicate = framesByPhotoCount[index] != nil
        if !duplicate && !didCompleteRequest {
            framesByPhotoCount[index] = frame
        }
        stateLock.unlock()

        if duplicate {
            complete(.failure(AGCaptureError.formatUnavailable("Camera returned a duplicate bracket photoCount.")))
        }
    }

    override func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        stateLock.lock()
        let shouldNotifyCaptureFinished = !didFinishCapture
        didFinishCapture = true
        let isAlreadyCompleted = didCompleteRequest
        let received = framesByPhotoCount.count
        let ordered = offsets.indices.compactMap { framesByPhotoCount[$0] }
        stateLock.unlock()

        if shouldNotifyCaptureFinished {
            onCaptureFinished()
        }
        guard !isAlreadyCompleted else { return }
        if let error {
            complete(.failure(error))
            return
        }

        let expected = resolvedSettings.expectedPhotoCount
        guard expected == offsets.count, ordered.count == expected, received == expected else {
            complete(.failure(AGCaptureError.bracketIncomplete(expected: expected, received: received)))
            return
        }

        // Keep every Bayer sample buffer for the mosaic merge, but retain the DNG container
        // only for the centre exposure. This preserves an original RAW asset while avoiding
        // holding three full DNG encodings in memory during the merge.
        let hasCompleteBayerBurst = ordered.allSatisfy { $0.bayerRawBuffer != nil && $0.rawDNGData != nil }
        let finalFrames: [AGCapturedFrameData]
        if hasCompleteBayerBurst {
            let centre = offsets.count / 2
            finalFrames = ordered.enumerated().map { index, frame in
                guard index != centre else { return frame }
                return AGCapturedFrameData(
                    processedData: frame.processedData,
                    rawDNGData: nil,
                    bayerRawBuffer: frame.bayerRawBuffer,
                    livePhotoMovieURL: frame.livePhotoMovieURL,
                    depthData: frame.depthData,
                    portraitEffectsMatte: frame.portraitEffectsMatte,
                    skinMatteCIImage: frame.skinMatteCIImage,
                    hairMatteCIImage: frame.hairMatteCIImage,
                    portraitMatteCIImage: frame.portraitMatteCIImage,
                    metadata: frame.metadata,
                    formatUsed: frame.formatUsed,
                    wasFallbackFromRAW: frame.wasFallbackFromRAW,
                    fallbackExplanation: frame.fallbackExplanation,
                    exposureBiasUsed: frame.exposureBiasUsed
                )
            }
        } else {
            finalFrames = ordered
        }
        complete(.success(finalFrames))
    }

    func cancel() {
        complete(.failure(AGCaptureError.captureCancelled))
    }

    func expire() {
        complete(.failure(AGCaptureError.bracketTimedOut))
    }

    private func complete(_ result: Result<[AGCapturedFrameData], Error>) {
        stateLock.lock()
        guard !didCompleteRequest else {
            stateLock.unlock()
            return
        }
        didCompleteRequest = true
        stateLock.unlock()
        bracketCompletion(result)
    }
}

private final class AGBracketCaptureWatchdog: @unchecked Sendable {
    private let workItem: DispatchWorkItem

    init(lifecycle: AGBracketCaptureLifecycleBox) {
        workItem = DispatchWorkItem { [weak lifecycle] in
            lifecycle?.expire()
        }
    }

    func schedule(after seconds: TimeInterval) {
        DispatchQueue.global(qos: .userInitiated).asyncAfter(
            deadline: .now() + seconds,
            execute: workItem
        )
    }

    func cancel() {
        workItem.cancel()
    }
}

private final class AGBracketCaptureLifecycleBox: @unchecked Sendable {
    private enum State {
        case pending
        case cancelled
        case timedOut
        case completed
    }

    private let lock = NSLock()
    private var state: State = .pending
    private var proxy: AGBracketCaptureDelegateProxy?

    func install(_ newProxy: AGBracketCaptureDelegateProxy) -> Bool {
        lock.lock()
        proxy = newProxy
        let current = state
        lock.unlock()

        switch current {
        case .pending:
            return true
        case .cancelled:
            newProxy.cancel()
            return false
        case .timedOut:
            newProxy.expire()
            return false
        case .completed:
            return false
        }
    }

    func cancel() {
        lock.lock()
        guard case .pending = state else {
            lock.unlock()
            return
        }
        state = .cancelled
        let currentProxy = proxy
        lock.unlock()
        currentProxy?.cancel()
    }

    func expire() {
        lock.lock()
        guard case .pending = state else {
            lock.unlock()
            return
        }
        state = .timedOut
        let currentProxy = proxy
        lock.unlock()
        currentProxy?.expire()
    }

    func markCompleted() {
        lock.lock()
        state = .completed
        proxy = nil
        lock.unlock()
    }
}
