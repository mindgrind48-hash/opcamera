import Foundation
import CoreImage
import ImageIO

/// Clean-room iOS RAW-burst HDR implementation informed by public computational-photography
/// architecture research. This file does not contain or port PhotonCamera GPL source code.
///
/// Pipeline:
/// 1. Develop each Bayer DNG with CIRAWFilter while keeping sharpening/denoising conservative.
/// 2. Compensate each developed image by the inverse of its capture exposure-bias delta.
/// 3. Put the frame closest to 0 EV in the centre for stable reference-based registration.
/// 4. Reuse OPcamera's Vision translational registration and 16-bit Metal exposure/ghost fusion.
///
/// This is a RAW-developed image fusion pipeline, not a Bayer-mosaic-domain merger or a direct
/// port of PhotonCamera's Android Halide/Vulkan implementation.
public final class AGPhotonHDRFusionEngine: @unchecked Sendable {
    private let rawEngine: AGRAWEngine
    private let fusionEngine: AGHDRFusionEngine

    public init(renderer: AGMetalRenderer) {
        self.rawEngine = AGRAWEngine()
        self.fusionEngine = AGHDRFusionEngine(renderer: renderer)
    }

    /// EV adjustment required to map one bracket frame onto the reference exposure.
    /// Example: a +2EV capture is moved down by 2EV when the reference is 0EV.
    public static func exposureCompensationEV(
        frameExposureBias: Float,
        referenceExposureBias: Float
    ) -> Double {
        AGMath.clamp(
            Double(referenceExposureBias - frameExposureBias),
            min: -4.0,
            max: 4.0
        )
    }

    /// Exposure time × ISO gives a better measure of the actual exposure delivered by the
    /// camera than the requested target bias alone. The result maps one capture onto another.
    public static func exposureCompensationEV(
        frameExposureTimeSeconds: Double,
        frameISO: Double,
        referenceExposureTimeSeconds: Double,
        referenceISO: Double
    ) -> Double? {
        let frameProduct = frameExposureTimeSeconds * frameISO
        let referenceProduct = referenceExposureTimeSeconds * referenceISO
        guard frameProduct.isFinite, referenceProduct.isFinite,
              frameProduct > 0, referenceProduct > 0 else {
            return nil
        }
        return AGMath.clamp(log2(referenceProduct / frameProduct), min: -4.0, max: 4.0)
    }

    private static func exposureParameters(from frame: AGCapturedFrameData) -> (shutter: Double, iso: Double)? {
        guard let exif = frame.metadata[kCGImagePropertyExifDictionary as String] as? [String: Any],
              let shutter = (exif[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue,
              let isoValues = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber],
              let iso = isoValues.first?.doubleValue,
              shutter.isFinite, iso.isFinite, shutter > 0, iso > 0 else {
            return nil
        }
        return (shutter, iso)
    }

    /// Develops and fuses a RAW bracket. Returns nil if any frame lacks Bayer RAW data
    /// or RAW development fails, allowing the caller to select an explicitly labelled fallback.
    public func fuseRAWBracket(
        _ frames: [AGCapturedFrameData],
        level: AGHDRLevel
    ) -> AGHDRFusionResult? {
        guard frames.count >= 2,
              frames.allSatisfy({ $0.rawDNGData != nil }),
              level != .off else {
            return nil
        }

        // Use the exposure closest to zero EV as the registration/ghost-rejection reference.
        let referenceIndex = frames.indices.min {
            abs(Double(frames[$0].exposureBiasUsed)) < abs(Double(frames[$1].exposureBiasUsed))
        } ?? (frames.count / 2)
        let referenceBias = frames[referenceIndex].exposureBiasUsed

        // Keep a sorted exposure bracket, but force the reference frame to the centre slot
        // because AGHDRFusionEngine uses the centre frame as its alignment reference.
        var orderedIndices = frames.indices.sorted {
            frames[$0].exposureBiasUsed < frames[$1].exposureBiasUsed
        }
        orderedIndices.removeAll { $0 == referenceIndex }
        orderedIndices.insert(referenceIndex, at: frames.count / 2)

        var developedFrames: [CIImage] = []
        developedFrames.reserveCapacity(orderedIndices.count)

        var rawSettings = AGRAWDevelopmentSettings.forPure(intensity: 0.0, lensCorrection: true)
        rawSettings.highlightRecoveryBoost = 0.72
        rawSettings.luminanceNoiseReduction = 0.08
        rawSettings.colorNoiseReduction = 0.12
        rawSettings.sharpness = 0.0

        for index in orderedIndices {
            guard let dng = frames[index].rawDNGData,
                  let developed = rawEngine.developRAW(data: dng, settings: rawSettings) else {
                AGLogger.hdr.warning("Photon HDR RAW development failed for bracket frame \(index).")
                return nil
            }

            let compensationEV: Double
            if let frameExposure = Self.exposureParameters(from: frames[index]),
               let referenceExposure = Self.exposureParameters(from: frames[referenceIndex]),
               let measuredEV = Self.exposureCompensationEV(
                    frameExposureTimeSeconds: frameExposure.shutter,
                    frameISO: frameExposure.iso,
                    referenceExposureTimeSeconds: referenceExposure.shutter,
                    referenceISO: referenceExposure.iso
               ) {
                compensationEV = measuredEV
            } else {
                // Some capture paths omit EXIF exposure metadata. Use the recorded bracket
                // target-bias delta as a safe, deterministic fallback.
                compensationEV = Self.exposureCompensationEV(
                    frameExposureBias: frames[index].exposureBiasUsed,
                    referenceExposureBias: referenceBias
                )
            }
            developedFrames.append(Self.normalizedToReferenceExposure(developed, compensationEV: compensationEV))
        }

        guard developedFrames.count >= 2 else { return nil }

        var options = AGHDRFusionOptions(level: level)
        options.enableAlignment = true
        options.enableGhostRejection = true
        options.ghostThreshold = 0.19
        options.wellExposedSigma = 0.24
        options.naturalToneMappingStrength = min(0.88, options.naturalToneMappingStrength + 0.08)

        guard let fused = fusionEngine.fuseFrames(developedFrames, options: options),
              fused.fusedFrameCount >= 2 else {
            return nil
        }
        return fused
    }

    private static func normalizedToReferenceExposure(_ image: CIImage, compensationEV: Double) -> CIImage {
        guard abs(compensationEV) > 0.001,
              let filter = CIFilter(name: "CIExposureAdjust") else {
            return image
        }
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(compensationEV, forKey: "inputEV")
        return filter.outputImage?.cropped(to: image.extent) ?? image
    }
}
