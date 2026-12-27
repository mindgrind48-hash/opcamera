import Foundation
import CoreImage
import Vision

public struct AGHDRFusionOptions: Sendable, Equatable {
    public var level: AGHDRLevel = .medium
    public var enableAlignment: Bool = true
    public var enableGhostRejection: Bool = true
    public var ghostThreshold: Double = 0.22 // 0...1 normalized RGB distance
    public var wellExposedSigma: Double = 0.22
    public var naturalToneMappingStrength: Double = 0.55

    public init(level: AGHDRLevel = .medium) {
        self.level = level
        switch level {
        case .off:
            self.naturalToneMappingStrength = 0.0
        case .auto:
            self.naturalToneMappingStrength = 0.45
        case .light:
            self.naturalToneMappingStrength = 0.30
        case .medium:
            self.naturalToneMappingStrength = 0.55
        case .strong:
            self.naturalToneMappingStrength = 0.80
        }
    }
}

public struct AGHDRFusionResult: Sendable {
    public let image: CIImage
    public let fusedFrameCount: Int
    public let alignedFrames: Int
    public let ghostRejectedPixelRatio: Double
    public let usedBayerMosaicMerge: Bool

    public init(
        image: CIImage,
        fusedFrameCount: Int,
        alignedFrames: Int,
        ghostRejectedPixelRatio: Double,
        usedBayerMosaicMerge: Bool = false
    ) {
        self.image = image
        self.fusedFrameCount = fusedFrameCount
        self.alignedFrames = alignedFrames
        self.ghostRejectedPixelRatio = ghostRejectedPixelRatio
        self.usedBayerMosaicMerge = usedBayerMosaicMerge
    }
}

public final class AGHDRFusionEngine: @unchecked Sendable {
    private let renderer: AGMetalRenderer

    public init(renderer: AGMetalRenderer = AGMetalRenderer()) {
        self.renderer = renderer
    }

    /// Performs genuine multi-frame Mertens-style exposure fusion with Vision frame alignment
    /// and motion/ghost weighting across exposure-bracketed frames.
    /// Does NOT claim to exceed physical sensor capacity — fuses only information captured across frames.
    public func fuseFrames(_ frames: [CIImage], options: AGHDRFusionOptions = AGHDRFusionOptions()) -> AGHDRFusionResult? {
        guard let first = frames.first else { return nil }
        if frames.count == 1 || options.level == .off {
            return AGHDRFusionResult(image: first, fusedFrameCount: 1, alignedFrames: 0, ghostRejectedPixelRatio: 0)
        }

        // Reference frame is the middle exposure (usually EV 0)
        let refIndex = frames.count / 2
        let refImage = frames[refIndex]
        let bounds = refImage.extent.integral
        let w = Int(bounds.width)
        let h = Int(bounds.height)
        guard w > 0, h > 0 else { return nil }

        // Optional Vision translational alignment to reference frame
        var aligned: [CIImage] = []
        var alignedCount = 0
        for (idx, frame) in frames.enumerated() {
            if idx == refIndex || !options.enableAlignment {
                aligned.append(frame.cropped(to: bounds))
            } else {
                let reg = align(floating: frame, to: refImage)
                aligned.append(reg.image.cropped(to: bounds))
                if reg.didAlign { alignedCount += 1 }
            }
        }

        // Prefer GPU Metal 16-bit half-float (`RGBA16Float`) HDR+ merge on real iPhone hardware
        // (dramatically faster & cleaner dynamic range than 8-bit CPU fallback).
        if let gpuMerged = renderer.fuseFramesGPU(
            frames: aligned,
            referenceIndex: refIndex,
            ghostThreshold: Float(options.ghostThreshold),
            wellExposedSigma: Float(options.wellExposedSigma)
        ) {
            var output = gpuMerged
            if options.naturalToneMappingStrength > 0.01 {
                let natural = AGNaturalProcessingEngine()
                output = natural.process(
                    output,
                    mode: .smartHDR,
                    processingIntensity: options.naturalToneMappingStrength * 75.0,
                    dynamicRangeLevel: options.level == .strong ? .medium : .light
                )
            }
            return AGHDRFusionResult(
                image: output.cropped(to: bounds),
                fusedFrameCount: aligned.count,
                alignedFrames: alignedCount,
                ghostRejectedPixelRatio: 0.0
            )
        }

        // Deterministic CPU RGBA8 fallback (simulators / environments without Metal compute)
        var buffers: [[UInt8]] = []
        buffers.reserveCapacity(aligned.count)
        for img in aligned {
            guard let rendered = renderer.renderToRGBA8(img, extent: bounds) else { continue }
            buffers.append(rendered.bytes)
        }
        guard buffers.count >= 2 else {
            return AGHDRFusionResult(image: refImage, fusedFrameCount: 1, alignedFrames: alignedCount, ghostRejectedPixelRatio: 0)
        }

        let fused = Self.fuseRGBA8Buffers(buffers, referenceIndex: min(refIndex, buffers.count - 1), width: w, height: h, options: options)
        let colorSpace = renderer.colourSpace
        let data = Data(fused.bytes)
        guard let provider = CGDataProvider(data: data as CFData),
              let cg = CGImage(
                  width: w,
                  height: h,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: w * 4,
                  space: colorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ) else {
            return AGHDRFusionResult(image: refImage, fusedFrameCount: 1, alignedFrames: alignedCount, ghostRejectedPixelRatio: 0)
        }

        var output = CIImage(cgImage: cg)
        // Subtle natural contrast/highlight polish matching selected HDR strength
        if options.naturalToneMappingStrength > 0.01 {
            let natural = AGNaturalProcessingEngine()
            output = natural.process(
                output,
                mode: .smartHDR,
                processingIntensity: options.naturalToneMappingStrength * 75.0,
                dynamicRangeLevel: options.level == .strong ? .medium : .light
            )
        }

        return AGHDRFusionResult(
            image: output,
            fusedFrameCount: buffers.count,
            alignedFrames: alignedCount,
            ghostRejectedPixelRatio: fused.ghostRatio
        )
    }

    /// Deterministic multi-frame Mertens well-exposedness + local contrast + saturation + ghost-rejection fusion.
    public static func fuseRGBA8Buffers(
        _ buffers: [[UInt8]],
        referenceIndex: Int,
        width: Int,
        height: Int,
        options: AGHDRFusionOptions
    ) -> (bytes: [UInt8], ghostRatio: Double) {
        guard width > 0, height > 0,
              width <= Int.max / height else {
            return ([], 0)
        }
        let count = width * height
        guard count <= Int.max / 4,
              !buffers.isEmpty,
              buffers.allSatisfy({ $0.count >= count * 4 }) else {
            return ([], 0)
        }
        let safeRef = AGMath.clamp(referenceIndex, min: 0, max: buffers.count - 1)
        let ref = buffers[safeRef]
        var out = [UInt8](repeating: 255, count: count * 4)
        // Publicly mutable fusion options must not allow zero/NaN sigma to inject Inf/NaN
        // into the weight calculation, which later becomes an invalid UInt8 conversion.
        let sigma = options.wellExposedSigma.isFinite
            ? AGMath.clamp(options.wellExposedSigma, min: 0.02, max: 1.0)
            : 0.22
        let twoSigma2 = max(2.0 * sigma * sigma, 1e-6)
        let ghostThreshold = options.ghostThreshold.isFinite
            ? AGMath.clamp(options.ghostThreshold, min: 0.01, max: 1.0)
            : 0.22
        var ghostPixels = 0

        // Estimate each frame's global exposure ratio relative to the reference frame via median sampling.
        // Static objects scale uniformly with the frame exposure ratio; moving ghosts deviate sharply.
        let sampleStride = max(1, count / 128)
        var frameScales = [Double](repeating: 1.0, count: buffers.count)
        for f in 0..<buffers.count where f != safeRef {
            let buf = buffers[f]
            var ratios: [Double] = []
            var p = 0
            while p < count {
                let off = p * 4
                let rLum = AGMath.luminance(r: Double(ref[off]) / 255.0, g: Double(ref[off + 1]) / 255.0, b: Double(ref[off + 2]) / 255.0)
                let fLum = AGMath.luminance(r: Double(buf[off]) / 255.0, g: Double(buf[off + 1]) / 255.0, b: Double(buf[off + 2]) / 255.0)
                if rLum > 0.08 && rLum < 0.90 && fLum > 0.05 && fLum < 0.95 {
                    ratios.append(fLum / rLum)
                }
                p += sampleStride
            }
            if !ratios.isEmpty {
                ratios.sort()
                frameScales[f] = ratios[ratios.count / 2]
            }
        }

        for y in 0..<height {
            for x in 0..<width {
                let p = y * width + x
                let off = p * 4
                let refLuma = AGMath.luminance(
                    r: Double(ref[off]) / 255.0,
                    g: Double(ref[off + 1]) / 255.0,
                    b: Double(ref[off + 2]) / 255.0
                )

                var sumR = 0.0, sumG = 0.0, sumB = 0.0, sumW = 0.0
                var pixelRejected = false

                for f in 0..<buffers.count {
                    let buf = buffers[f]
                    let r = Double(buf[off]) / 255.0
                    let g = Double(buf[off + 1]) / 255.0
                    let b = Double(buf[off + 2]) / 255.0
                    let lum = AGMath.luminance(r: r, g: g, b: b)

                    // Well-exposedness Gaussian peak at midtone 0.5 (penalizes clipped highlights & crushed shadows)
                    let dr = r - 0.5
                    let dg = g - 0.5
                    let db = b - 0.5
                    let wellExposed = exp(-(dr * dr) / twoSigma2) *
                                      exp(-(dg * dg) / twoSigma2) *
                                      exp(-(db * db) / twoSigma2)

                    // Saturation weight (small tie-breaker keeping colourful skies/foliage vibrant)
                    let meanC = (r + g + b) / 3.0
                    let sat = sqrt(((r - meanC) * (r - meanC) + (g - meanC) * (g - meanC) + (b - meanC) * (b - meanC)) / 3.0)

                    // Lightweight local gradient contrast proxy
                    var localContrast = 0.05
                    if x + 1 < width && y + 1 < height {
                        let rx = off + 4
                        let by = off + width * 4
                        let lumR = AGMath.luminance(r: Double(buf[rx]) / 255.0, g: Double(buf[rx + 1]) / 255.0, b: Double(buf[rx + 2]) / 255.0)
                        let lumB = AGMath.luminance(r: Double(buf[by]) / 255.0, g: Double(buf[by + 1]) / 255.0, b: Double(buf[by + 2]) / 255.0)
                        localContrast += abs(lum - lumR) + abs(lum - lumB)
                    }

                    var weight = max(wellExposed, 0.0005) * (0.85 + sat * 0.45) * (0.65 + localContrast * 1.4)

                    // Ghost rejection for moving objects deviating from exposure-normalized reference luminance
                    if options.enableGhostRejection && f != safeRef {
                        if refLuma > 0.06 && refLuma < 0.94 {
                            let predicted = AGMath.clamp(refLuma * frameScales[f], min: 0.0, max: 1.0)
                            if abs(lum - predicted) > ghostThreshold {
                                weight *= 0.02
                                pixelRejected = true
                            }
                        }
                    }

                    sumR += r * weight
                    sumG += g * weight
                    sumB += b * weight
                    sumW += weight
                }

                if pixelRejected { ghostPixels += 1 }
                let invW = sumW > 1e-6 ? (1.0 / sumW) : 0.0
                out[off]     = UInt8(AGMath.clamp((sumR * invW * 255.0).rounded(), min: 0, max: 255))
                out[off + 1] = UInt8(AGMath.clamp((sumG * invW * 255.0).rounded(), min: 0, max: 255))
                out[off + 2] = UInt8(AGMath.clamp((sumB * invW * 255.0).rounded(), min: 0, max: 255))
                out[off + 3] = 255
            }
        }

        let ghostRatio = Double(ghostPixels) / Double(max(1, count))
        return (out, ghostRatio)
    }

    private func align(floating: CIImage, to reference: CIImage) -> (image: CIImage, didAlign: Bool) {
        guard let refCG = renderer.renderToCGImage(reference),
              let floatCG = renderer.renderToCGImage(floating) else {
            return (floating, false)
        }
        let req = VNTranslationalImageRegistrationRequest(targetedCGImage: floatCG)
        let handler = VNImageRequestHandler(cgImage: refCG, options: [:])
        do {
            try handler.perform([req])
            if let obs = req.results?.first as? VNImageTranslationAlignmentObservation {
                let t = obs.alignmentTransform
                // Reject wild registration outliers (> 12% of frame)
                if abs(t.tx) < reference.extent.width * 0.12 && abs(t.ty) < reference.extent.height * 0.12 {
                    return (floating.transformed(by: t), true)
                }
            }
        } catch {
            AGLogger.hdr.warning("Alignment fallback: \(error.localizedDescription)")
        }
        return (floating, false)
    }
}
