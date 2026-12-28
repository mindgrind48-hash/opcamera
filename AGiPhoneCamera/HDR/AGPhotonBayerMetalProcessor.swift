import Foundation
import Metal
import CoreImage
import ImageIO

/// Clean-room Bayer-mosaic burst merger. It operates on the uncompressed Bayer samples
/// returned by AVCapturePhoto.pixelBuffer, before demosaicing. The implementation is
/// deliberately format-gated and keeps CIRAWFilter as the compatibility fallback.
public final class AGPhotonBayerMetalProcessor: @unchecked Sendable {
    private let renderer: AGMetalRenderer

    public init(renderer: AGMetalRenderer) {
        self.renderer = renderer
    }

    public func fuse(_ frames: [AGCapturedFrameData], level: AGHDRLevel) -> AGHDRFusionResult? {
        let buffers = frames.compactMap(\.bayerRawBuffer)
        guard frames.count >= 2,
              frames.count <= OPCameraTuningConfig.PhotonHDR.maximumBracketFrames,
              buffers.count == frames.count else {
            return nil
        }
        guard let first = buffers.first,
              first.width > 1, first.height > 1,
              first.width <= 48_000_000 / max(first.height, 1),
              first.width * first.height <= OPCameraTuningConfig.PhotonHDR.maximumPixelCount,
              buffers.allSatisfy({
                  $0.width == first.width &&
                  $0.height == first.height &&
                  $0.pattern == first.pattern &&
                  $0.bytesPerRow >= $0.width * 2 &&
                  $0.bytes.count >= $0.bytesPerRow * $0.height
              }) else {
            AGLogger.hdr.warning("Photon Bayer RAW rejected incompatible or over-budget Bayer buffers.")
            return nil
        }

        guard let device = renderer.device,
              let queue = renderer.commandQueue,
              let library = device.makeDefaultLibrary(),
              let mergeFunction = library.makeFunction(name: "agPhotonBayerMerge"),
              let demosaicFunction = library.makeFunction(name: "agPhotonBayerDemosaic"),
              let mergePipeline = try? device.makeComputePipelineState(function: mergeFunction),
              let demosaicPipeline = try? device.makeComputePipelineState(function: demosaicFunction) else {
            AGLogger.metal.warning("Photon Bayer Metal pipelines unavailable; using RAW-developed fallback.")
            return nil
        }

        let referenceIndex = frames.indices.min {
            abs(Double(frames[$0].exposureBiasUsed)) < abs(Double(frames[$1].exposureBiasUsed))
        } ?? (frames.count / 2)
        let reference = frames[referenceIndex]
        let calibration = AGBayerRAWCalibration.read(from: reference.rawDNGData, cfaPattern: first.pattern)
        guard calibration.hasDNGColourCalibration else {
            AGLogger.hdr.warning("Photon Bayer merge skipped because the DNG has no valid colour matrix; using the RAW-developed compatibility fallback.")
            return nil
        }

        let exposureScales = frames.map {
            Self.exposureScale(frame: $0, reference: reference)
        }
        guard exposureScales.allSatisfy({ $0.isFinite && $0 >= OPCameraTuningConfig.PhotonHDR.minimumExposureNormalization && $0 <= OPCameraTuningConfig.PhotonHDR.maximumExposureNormalization }) else {
            return nil
        }

        var translations = [(x: Int32, y: Int32)](repeating: (0, 0), count: frames.count)
        for index in frames.indices where index != referenceIndex {
            guard let estimate = Self.estimateTranslation(
                reference: buffers[referenceIndex],
                candidate: buffers[index],
                referenceScale: exposureScales[referenceIndex],
                candidateScale: exposureScales[index],
                blackLevel: calibration.blackLevelByColor.y,
                whiteLevel: calibration.whiteLevelByColor.y
            ) else {
                AGLogger.hdr.warning("Photon Bayer alignment confidence was insufficient; using the RAW-developed fallback.")
                return nil
            }
            translations[index] = estimate
        }

        var inputBuffers: [MTLBuffer] = []
        inputBuffers.reserveCapacity(buffers.count)
        for raw in buffers {
            guard let buffer = raw.bytes.withUnsafeBytes({ bytes -> MTLBuffer? in
                guard let baseAddress = bytes.baseAddress, bytes.count > 0 else { return nil }
                return device.makeBuffer(
                    bytes: baseAddress,
                    length: bytes.count,
                    options: .storageModeShared
                )
            }) else {
                return nil
            }
            inputBuffers.append(buffer)
        }

        let width = first.width
        let height = first.height
        let mergeDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        mergeDescriptor.usage = [.shaderRead, .shaderWrite]
        mergeDescriptor.storageMode = .private

        let outputDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        outputDescriptor.usage = [.shaderRead, .shaderWrite]
        outputDescriptor.storageMode = .private

        guard let mergedTexture = device.makeTexture(descriptor: mergeDescriptor),
              let outputTexture = device.makeTexture(descriptor: outputDescriptor),
              let commandBuffer = queue.makeCommandBuffer(),
              let mergeEncoder = commandBuffer.makeComputeCommandEncoder() else {
            return nil
        }

        guard let ghostCounterBuffer = device.makeBuffer(
            length: MemoryLayout<UInt32>.stride,
            options: .storageModeShared
        ) else {
            return nil
        }
        ghostCounterBuffer.contents().assumingMemoryBound(to: UInt32.self).pointee = 0

        var mergeParameters = AGPhotonBayerMergeParameters(
            width: UInt32(width),
            height: UInt32(height),
            frameCount: UInt32(frames.count),
            cfaPattern: first.pattern.rawValue,
            rowBytes0: UInt32(buffers[0].bytesPerRow),
            rowBytes1: UInt32(buffers.count > 1 ? buffers[1].bytesPerRow : buffers[0].bytesPerRow),
            rowBytes2: UInt32(buffers.count > 2 ? buffers[2].bytesPerRow : buffers[0].bytesPerRow),
            rowBytes3: UInt32(buffers.count > 3 ? buffers[3].bytesPerRow : buffers[0].bytesPerRow),
            rowBytes4: UInt32(buffers.count > 4 ? buffers[4].bytesPerRow : buffers[0].bytesPerRow),
            shiftX0: translations[0].x, shiftX1: frames.count > 1 ? translations[1].x : 0,
            shiftX2: frames.count > 2 ? translations[2].x : 0, shiftX3: frames.count > 3 ? translations[3].x : 0,
            shiftX4: frames.count > 4 ? translations[4].x : 0,
            shiftY0: translations[0].y, shiftY1: frames.count > 1 ? translations[1].y : 0,
            shiftY2: frames.count > 2 ? translations[2].y : 0, shiftY3: frames.count > 3 ? translations[3].y : 0,
            shiftY4: frames.count > 4 ? translations[4].y : 0,
            exposureScale0: exposureScales[0],
            exposureScale1: frames.count > 1 ? exposureScales[1] : 1,
            exposureScale2: frames.count > 2 ? exposureScales[2] : 1,
            exposureScale3: frames.count > 3 ? exposureScales[3] : 1,
            exposureScale4: frames.count > 4 ? exposureScales[4] : 1,
            referenceIndex: UInt32(referenceIndex),
            blackLevel: calibration.blackLevel,
            whiteLevel: calibration.whiteLevel,
            blackLevelRed: calibration.blackLevelByColor.x,
            blackLevelGreen: calibration.blackLevelByColor.y,
            blackLevelBlue: calibration.blackLevelByColor.z,
            whiteLevelRed: calibration.whiteLevelByColor.x,
            whiteLevelGreen: calibration.whiteLevelByColor.y,
            whiteLevelBlue: calibration.whiteLevelByColor.z,
            ghostThreshold: OPCameraTuningConfig.PhotonHDR.ghostThreshold
        )

        mergeEncoder.setComputePipelineState(mergePipeline)
        for index in 0..<5 {
            let buffer = index < inputBuffers.count ? inputBuffers[index] : inputBuffers[0]
            mergeEncoder.setBuffer(buffer, offset: 0, index: index)
        }
        mergeEncoder.setTexture(mergedTexture, index: 0)
        mergeEncoder.setBytes(&mergeParameters, length: MemoryLayout<AGPhotonBayerMergeParameters>.stride, index: 5)
        mergeEncoder.setBuffer(ghostCounterBuffer, offset: 0, index: 6)
        Self.dispatch(mergeEncoder, pipeline: mergePipeline, width: width, height: height)
        mergeEncoder.endEncoding()

        guard let demosaicEncoder = commandBuffer.makeComputeCommandEncoder() else { return nil }
        var demosaicParameters = AGPhotonBayerDemosaicParameters(
            width: UInt32(width),
            height: UInt32(height),
            cfaPattern: first.pattern.rawValue,
            highlightCeiling: (exposureScales.max() ?? 1.0) * 0.96,
            whiteBalanceR: calibration.whiteBalanceGains.x,
            whiteBalanceG: calibration.whiteBalanceGains.y,
            whiteBalanceB: calibration.whiteBalanceGains.z,
            matrix00: calibration.cameraToDisplayP3[0],
            matrix01: calibration.cameraToDisplayP3[1],
            matrix02: calibration.cameraToDisplayP3[2],
            matrix10: calibration.cameraToDisplayP3[3],
            matrix11: calibration.cameraToDisplayP3[4],
            matrix12: calibration.cameraToDisplayP3[5],
            matrix20: calibration.cameraToDisplayP3[6],
            matrix21: calibration.cameraToDisplayP3[7],
            matrix22: calibration.cameraToDisplayP3[8]
        )
        demosaicEncoder.setComputePipelineState(demosaicPipeline)
        demosaicEncoder.setTexture(mergedTexture, index: 0)
        demosaicEncoder.setTexture(outputTexture, index: 1)
        demosaicEncoder.setBytes(&demosaicParameters, length: MemoryLayout<AGPhotonBayerDemosaicParameters>.stride, index: 0)
        Self.dispatch(demosaicEncoder, pipeline: demosaicPipeline, width: width, height: height)
        demosaicEncoder.endEncoding()

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        guard commandBuffer.status == .completed,
              let sensorLinearImage = CIImage(mtlTexture: outputTexture, options: [.colorSpace: renderer.workingColourSpace]) else {
            AGLogger.metal.warning("Photon Bayer compute failed: \(commandBuffer.error?.localizedDescription ?? "unknown Metal error")")
            return nil
        }

        // Pixel buffers are sensor-oriented. Apply the captured EXIF orientation after
        // CFA processing (never rotate the Bayer mosaic, which would change its CFA phase).
        let image = Self.applyingCaptureOrientation(to: sensorLinearImage, metadata: reference.metadata)

        // Keep the merged sensor-linear headroom, then reuse OPcamera's natural HDR
        // rendering stage so highlights roll off before conversion to the display colour space.
        let toneOptions = AGHDRFusionOptions(level: level)
        let toneMapped = AGNaturalProcessingEngine().processPhotonHDR(
            image,
            strength: toneOptions.naturalToneMappingStrength
        )
        let aligned = translations.enumerated().filter {
            $0.offset != referenceIndex && ($0.element.x != 0 || $0.element.y != 0)
        }.count
        return AGHDRFusionResult(
            image: toneMapped.cropped(to: image.extent),
            fusedFrameCount: frames.count,
            alignedFrames: aligned,
            ghostRejectedPixelRatio: Self.ghostRejectedRatio(
                rejectedSamples: UInt64(ghostCounterBuffer.contents().assumingMemoryBound(to: UInt32.self).pointee),
                width: width,
                height: height,
                candidateFrameCount: frames.count - 1
            ),
            usedBayerMosaicMerge: true
        )
    }

    public static func isConfidentAlignment(
        bestMeanAbsoluteError: Float,
        secondBestMeanAbsoluteError: Float,
        sampleCount: Int,
        referenceVariance: Float
    ) -> Bool {
        guard bestMeanAbsoluteError.isFinite,
              secondBestMeanAbsoluteError.isFinite,
              referenceVariance.isFinite,
              sampleCount >= OPCameraTuningConfig.PhotonHDR.alignmentMinimumSamples,
              bestMeanAbsoluteError <= OPCameraTuningConfig.PhotonHDR.alignmentMaximumMeanAbsoluteError,
              referenceVariance >= OPCameraTuningConfig.PhotonHDR.alignmentMinimumReferenceVariance else {
            return false
        }
        let separation = secondBestMeanAbsoluteError - bestMeanAbsoluteError
        let requiredSeparation = max(
            OPCameraTuningConfig.PhotonHDR.alignmentMinimumScoreSeparation,
            bestMeanAbsoluteError * 0.02
        )
        return separation.isFinite && separation >= requiredSeparation
    }

    public static func ghostRejectedRatio(
        rejectedSamples: UInt64,
        width: Int,
        height: Int,
        candidateFrameCount: Int
    ) -> Double {
        guard width > 0, height > 0, candidateFrameCount > 0 else { return 0 }
        let total = UInt64(width) * UInt64(height) * UInt64(candidateFrameCount)
        guard total > 0 else { return 0 }
        return min(1.0, Double(rejectedSamples) / Double(total))
    }

    public static func normalizedSample(raw: UInt16, blackLevel: Float, whiteLevel: Float) -> Float {
        let range = max(whiteLevel - blackLevel, 1)
        let value = (Float(raw) - blackLevel) / range
        return value.isFinite ? min(max(value, 0), 1) : 0
    }

    public static func clampedExposureScale(_ frameExposure: Double, referenceExposure: Double) -> Float? {
        guard frameExposure.isFinite, referenceExposure.isFinite,
              frameExposure > 0, referenceExposure > 0 else { return nil }
        let scale = referenceExposure / frameExposure
        guard scale.isFinite, scale > 0 else { return nil }
        return Float(min(max(scale, Double(OPCameraTuningConfig.PhotonHDR.minimumExposureNormalization)), Double(OPCameraTuningConfig.PhotonHDR.maximumExposureNormalization)))
    }

    private static func exposureScale(frame: AGCapturedFrameData, reference: AGCapturedFrameData) -> Float {
        if let frameExposure = exposureProduct(frame),
           let referenceExposure = exposureProduct(reference),
           let measured = clampedExposureScale(frameExposure, referenceExposure: referenceExposure) {
            return measured
        }
        return Float(pow(2.0, AGMath.clamp(
            Double(reference.exposureBiasUsed - frame.exposureBiasUsed),
            min: -4, max: 4
        )))
    }

    private static func exposureProduct(_ frame: AGCapturedFrameData) -> Double? {
        guard let exif = frame.metadata[kCGImagePropertyExifDictionary as String] as? [String: Any],
              let shutter = (exif[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue,
              let isoValues = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber],
              let iso = isoValues.first?.doubleValue,
              shutter.isFinite, iso.isFinite, shutter > 0, iso > 0 else {
            return nil
        }
        return shutter * iso
    }

    private static func estimateTranslation(
        reference: AGBayerRAWBuffer,
        candidate: AGBayerRAWBuffer,
        referenceScale: Float,
        candidateScale: Float,
        blackLevel: Float,
        whiteLevel: Float
    ) -> (x: Int32, y: Int32)? {
        let width = reference.width
        let height = reference.height
        let sampleStride = max(
            OPCameraTuningConfig.PhotonHDR.alignmentMinimumSampleSpacing,
            max(width, height) / OPCameraTuningConfig.PhotonHDR.alignmentTargetGridDimension
        )
        let margin = max(
            OPCameraTuningConfig.PhotonHDR.alignmentMinimumMargin,
            max(width, height) / OPCameraTuningConfig.PhotonHDR.alignmentMarginDivisor
        )
        guard width > margin * 2, height > margin * 2 else { return nil }

        return reference.bytes.withUnsafeBytes { referenceRaw in
            candidate.bytes.withUnsafeBytes { candidateRaw in
                let refBytes = referenceRaw.bindMemory(to: UInt8.self)
                let movingBytes = candidateRaw.bindMemory(to: UInt8.self)

                func sample(_ bytes: UnsafeBufferPointer<UInt8>, rowBytes: Int, x: Int, y: Int) -> UInt16 {
                    let offset = y * rowBytes + x * 2
                    return (UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)) & 0x3FFF
                }

                var best = (x: 0, y: 0)
                var bestError = Float.greatestFiniteMagnitude
                var secondBestError = Float.greatestFiniteMagnitude
                var bestSamples = 0
                var bestVariance: Float = 0

                let evenRadius = max(2, (OPCameraTuningConfig.PhotonHDR.alignmentSearchRadius / 2) * 2)
                let evenStep = max(2, (OPCameraTuningConfig.PhotonHDR.alignmentSearchStep / 2) * 2)
                var zeroShiftError = Float.greatestFiniteMagnitude
                var zeroShiftSamples = 0
                for dy in stride(from: -evenRadius, through: evenRadius, by: evenStep) {
                    for dx in stride(from: -evenRadius, through: evenRadius, by: evenStep) {
                        var error: Float = 0
                        var samples = 0
                        var refSum: Float = 0
                        var refSquaredSum: Float = 0

                        for y in stride(from: margin, to: height - margin, by: sampleStride) {
                            for x in stride(from: margin, to: width - margin, by: sampleStride) {
                                guard reference.pattern.colour(atX: x, y: y) == 1 else { continue }
                                let refRaw = sample(refBytes, rowBytes: reference.bytesPerRow, x: x, y: y)
                                let candidateRaw = sample(
                                    movingBytes,
                                    rowBytes: candidate.bytesPerRow,
                                    x: x + dx,
                                    y: y + dy
                                )
                                let ref = Self.normalizedSample(
                                    raw: refRaw,
                                    blackLevel: blackLevel,
                                    whiteLevel: whiteLevel
                                ) * referenceScale
                                let moving = Self.normalizedSample(
                                    raw: candidateRaw,
                                    blackLevel: blackLevel,
                                    whiteLevel: whiteLevel
                                ) * candidateScale
                                guard ref > 0.025, ref < 0.95, moving > 0.015, moving < 1.5 else {
                                    continue
                                }
                                error += min(abs(ref - moving), 1.0)
                                refSum += ref
                                refSquaredSum += ref * ref
                                samples += 1
                            }
                        }

                        guard samples >= OPCameraTuningConfig.PhotonHDR.alignmentMinimumSamples else {
                            continue
                        }
                        let score = error / Float(samples)
                        if dx == 0 && dy == 0 {
                            zeroShiftError = score
                            zeroShiftSamples = samples
                        }
                        let mean = refSum / Float(samples)
                        let variance = max(0, refSquaredSum / Float(samples) - mean * mean)
                        if score < bestError {
                            secondBestError = bestError
                            bestError = score
                            best = (dx, dy)
                            bestSamples = samples
                            bestVariance = variance
                        } else if score < secondBestError {
                            secondBestError = score
                        }
                    }
                }

                if Self.isConfidentAlignment(
                    bestMeanAbsoluteError: bestError,
                    secondBestMeanAbsoluteError: secondBestError,
                    sampleCount: bestSamples,
                    referenceVariance: bestVariance
                ) {
                    return (Int32(best.x & ~1), Int32(best.y & ~1))
                }
                // Static low-light / low-texture scenes (e.g. Night Sight) can have low variance
                // yet near-zero frame drift; preserve Bayer merge instead of aborting the burst.
                if zeroShiftSamples >= OPCameraTuningConfig.PhotonHDR.alignmentMinimumSamples &&
                   zeroShiftError <= 0.08 {
                    return (0, 0)
                }
                return nil
            }
        }
    }

    private static func applyingCaptureOrientation(
        to image: CIImage,
        metadata: [String: Any]
    ) -> CIImage {
        let rawValue = (metadata[kCGImagePropertyOrientation as String] as? NSNumber)?.uint32Value ?? 1
        let orientation = CGImagePropertyOrientation(rawValue: rawValue) ?? .up
        let oriented = image.oriented(forExifOrientation: Int32(orientation.rawValue))
        let extent = oriented.extent
        return oriented.transformed(
            by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
        )
    }

    private static func dispatch(
        _ encoder: MTLComputeCommandEncoder,
        pipeline: MTLComputePipelineState,
        width: Int,
        height: Int
    ) {
        let threadWidth = min(pipeline.threadExecutionWidth, 16)
        let threadHeight = max(1, min(pipeline.maxTotalThreadsPerThreadgroup / threadWidth, 16))
        encoder.dispatchThreads(
            MTLSize(width: width, height: height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: threadWidth, height: threadHeight, depth: 1)
        )
    }
}

private struct AGPhotonBayerMergeParameters {
    var width: UInt32
    var height: UInt32
    var frameCount: UInt32
    var cfaPattern: UInt32
    var rowBytes0: UInt32
    var rowBytes1: UInt32
    var rowBytes2: UInt32
    var rowBytes3: UInt32
    var rowBytes4: UInt32
    var shiftX0: Int32
    var shiftX1: Int32
    var shiftX2: Int32
    var shiftX3: Int32
    var shiftX4: Int32
    var shiftY0: Int32
    var shiftY1: Int32
    var shiftY2: Int32
    var shiftY3: Int32
    var shiftY4: Int32
    var exposureScale0: Float
    var exposureScale1: Float
    var exposureScale2: Float
    var exposureScale3: Float
    var exposureScale4: Float
    var referenceIndex: UInt32
    var blackLevel: Float
    var whiteLevel: Float
    var blackLevelRed: Float
    var blackLevelGreen: Float
    var blackLevelBlue: Float
    var whiteLevelRed: Float
    var whiteLevelGreen: Float
    var whiteLevelBlue: Float
    var ghostThreshold: Float
}

private struct AGPhotonBayerDemosaicParameters {
    var width: UInt32
    var height: UInt32
    var cfaPattern: UInt32
    var highlightCeiling: Float
    var whiteBalanceR: Float
    var whiteBalanceG: Float
    var whiteBalanceB: Float
    var matrix00: Float
    var matrix01: Float
    var matrix02: Float
    var matrix10: Float
    var matrix11: Float
    var matrix12: Float
    var matrix20: Float
    var matrix21: Float
    var matrix22: Float
}
