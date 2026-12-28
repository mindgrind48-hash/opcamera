import Foundation
import CoreImage

/// Natural, pore-preserving live & post-capture beauty engine.
/// Uses frequency separation (low-frequency tone evening + high-frequency texture restoration)
/// strictly masked to skin areas while protecting eyes, eyebrows, eyelashes, lips, and hair.
public final class AGBeautyEngine: @unchecked Sendable {
    private let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private let textureEngine = AGTextureEngine()
    private let renderer: AGMetalRenderer?

    public init(renderer: AGMetalRenderer? = nil) {
        self.renderer = renderer
    }

    public func apply(
        _ input: CIImage,
        settings: AGBeautySettings,
        skinMask: CIImage?,
        hairMask: CIImage? = nil,
        isLivePreview: Bool = false
    ) -> CIImage {
        guard settings.hasActiveEffect else { return input }
        let extent = input.extent

        // Align incoming masks to the exact image extent; semantic mattes can be lower
        // resolution than the captured image and can carry non-zero Core Image origins.
        var mask: CIImage
        if let provided = skinMask {
            mask = alignedMask(provided, to: extent)
        } else if isLivePreview {
            return input
        } else {
            guard let chromaMask = AGSkinSegmentationEngine.buildChromaSkinProbabilityMask(from: input, renderer: renderer) else {
                return input
            }
            mask = alignedMask(chromaMask, to: extent)
        }

        // Hair is an unconditional exclusion, even when the skin matte overlaps hair strands.
        if let hairMask,
           let invert = CIFilter(name: "CIColorInvert"),
           let blend = CIFilter(name: "CIBlendWithMask") {
            let alignedHair = alignedMask(hairMask, to: extent)
            invert.setValue(alignedHair, forKey: kCIInputImageKey)
            if let hairExclusion = invert.outputImage {
                blend.setValue(mask, forKey: kCIInputImageKey)
                blend.setValue(CIImage(color: .black).cropped(to: extent), forKey: kCIInputBackgroundImageKey)
                blend.setValue(hairExclusion, forKey: kCIInputMaskImageKey)
                mask = blend.outputImage?.cropped(to: extent) ?? mask
            }
        }

        // 1. Frequency-separation smoothing + blemish softening
        let smoothAmt = AGMath.clamp(settings.skinSmoothing * 0.72 + settings.blemishSoftening * 0.45, min: 0.0, max: 1.0)
        var treated = input
        if smoothAmt > 0.005 {
            let keepHigh = AGMath.clamp(
                settings.skinTexture * 0.65 + settings.detailRestoration * 0.35,
                min: 0.0,
                max: 0.95
            )
            if let gpuResult = renderer?.applySkinSmoothingGPU(
                input,
                skinMask: mask,
                smoothStrength: Float(smoothAmt),
                textureRetention: Float(keepHigh)
            ) {
                treated = gpuResult
            } else {
                // Core Image remains a safe fallback when Metal is unavailable.
                treated = frequencySeparationSmooth(
                    input,
                    extent: extent,
                    smoothAmount: smoothAmt,
                    textureRetention: settings.skinTexture,
                    detailRestoration: settings.detailRestoration
                )
            }
        }

        // 2. Gentle redness correction (reduces localized excess R-G inside skin only)
        if settings.rednessCorrection > 0.005 {
            treated = applyRednessCorrection(treated, amount: settings.rednessCorrection)
        }

        // 3. Natural skin tone / brightness / warmth balance
        if abs(settings.skinToneBalance) > 0.005 || abs(settings.warmth) > 0.005 || abs(settings.skinBrightness) > 0.005 {
            if let cc = CIFilter(name: "CIColorControls") {
                cc.setValue(treated, forKey: kCIInputImageKey)
                cc.setValue(settings.skinBrightness * 0.16, forKey: kCIInputBrightnessKey)
                cc.setValue(1.0 + settings.skinToneBalance * 0.08, forKey: kCIInputSaturationKey)
                cc.setValue(1.0, forKey: kCIInputContrastKey)
                if let out = cc.outputImage { treated = out }
            }
            if abs(settings.warmth) > 0.005, let wb = CIFilter(name: "CITemperatureAndTint") {
                wb.setValue(treated, forKey: kCIInputImageKey)
                wb.setValue(CIVector(x: 6500, y: 0), forKey: "inputNeutral")
                wb.setValue(CIVector(x: CGFloat(6500.0 + settings.warmth * 950.0), y: CGFloat(settings.skinToneBalance * 10.0)), forKey: "inputTargetNeutral")
                if let out = wb.outputImage { treated = out }
            }
        }

        // 4. Subtle skin highlight glow (reuses cached AGTextureEngine; lighter radius on live preview)
        if settings.glow > 0.005 && !isLivePreview {
            treated = textureEngine.applyGlowBloom(treated, intensity: settings.glow * 0.55, softness: 0.45, threshold: 0.65, warmth: 0.3)
        }

        // Blend strictly inside the skin mask so eyes/eyebrows/lips/hair/background stay 100% untouched
        guard let blend = CIFilter(name: "CIBlendWithMask") else { return input }
        blend.setValue(treated.cropped(to: extent), forKey: kCIInputImageKey)
        blend.setValue(input, forKey: kCIInputBackgroundImageKey)
        blend.setValue(mask, forKey: kCIInputMaskImageKey)
        return blend.outputImage?.cropped(to: extent) ?? input
    }

    private func alignedMask(_ mask: CIImage, to extent: CGRect) -> CIImage {
        let source = mask.extent
        guard source.width > 0, source.height > 0,
              extent.width > 0, extent.height > 0 else {
            return mask.cropped(to: extent)
        }
        let sx = extent.width / source.width
        let sy = extent.height / source.height
        return mask.transformed(
            by: CGAffineTransform(
                a: sx, b: 0, c: 0, d: sy,
                tx: extent.minX - source.minX * sx,
                ty: extent.minY - source.minY * sy
            )
        ).cropped(to: extent)
    }

    /// Classical frequency separation:
    ///   lowFreq  = GaussianBlur(input, radius)
    ///   highFreq = input - lowFreq (fine pores & skin grain)
    ///   result   = lerp(input, lowFreq + highFreq * keepPores, smoothAmount)
    private func frequencySeparationSmooth(
        _ input: CIImage,
        extent: CGRect,
        smoothAmount: Double,
        textureRetention: Double,
        detailRestoration: Double
    ) -> CIImage {
        let radius = max(1.8, min(14.0, Double(min(extent.width, extent.height)) * (0.008 + smoothAmount * 0.014)))
        guard let blur = CIFilter(name: "CIGaussianBlur") else { return input }
        blur.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        blur.setValue(radius, forKey: kCIInputRadiusKey)
        guard let lowFrequency = blur.outputImage?.cropped(to: extent) else { return input }

        // True frequency separation: high = input - low; reconstruct low + high * retention,
        // then blend the reconstructed image against the untouched source by smoothAmount.
        let keepHigh = AGMath.clamp(
            textureRetention * 0.65 + detailRestoration * 0.35,
            min: 0.0,
            max: 1.0
        )
        let amount = AGMath.clamp(smoothAmount, min: 0.0, max: 0.88)
        let source = """
        kernel vec4 agFrequencySeparation(
            __sample source,
            __sample lowFrequency,
            float textureRetention,
            float smoothAmount
        ) {
            vec3 highFrequency = source.rgb - lowFrequency.rgb;
            vec3 reconstructed = lowFrequency.rgb + highFrequency * textureRetention;
            vec3 result = mix(source.rgb, reconstructed, smoothAmount);
            return vec4(result, source.a);
        }
        """
        guard let kernel = CIColorKernel(source: source),
              let separated = kernel.apply(
                extent: extent,
                arguments: [input, lowFrequency, NSNumber(value: keepHigh), NSNumber(value: amount)]
              ) else {
            return input
        }
        return separated.cropped(to: extent)
    }

    private func applyRednessCorrection(_ input: CIImage, amount: Double) -> CIImage {
        let dim = 17
        var floats = [Float](repeating: 0, count: dim * dim * dim * 4)
        let amt = AGMath.clamp(amount, min: 0.0, max: 1.0)
        let maxIdx = Float(dim - 1)
        var i = 0
        for bi in 0..<dim {
            let b = Double(Float(bi) / maxIdx)
            for gi in 0..<dim {
                let g = Double(Float(gi) / maxIdx)
                for ri in 0..<dim {
                    let r = Double(Float(ri) / maxIdx)
                    let skinW = AGMath.skinToneProbability(r: r, g: g, b: b)
                    let excessRed = max(0.0, r - max(g, b) * 1.15)
                    let nr = r - excessRed * amt * skinW * 0.58
                    let ng = g + excessRed * amt * skinW * 0.14
                    floats[i]     = Float(AGMath.clamp(nr, min: 0.0, max: 1.0))
                    floats[i + 1] = Float(AGMath.clamp(ng, min: 0.0, max: 1.0))
                    floats[i + 2] = Float(AGMath.clamp(b, min: 0.0, max: 1.0))
                    floats[i + 3] = 1.0
                    i += 4
                }
            }
        }
        let data = floats.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let cube = CIFilter(name: "CIColorCubeWithColorSpace") else { return input }
        cube.setValue(input, forKey: kCIInputImageKey)
        cube.setValue(dim, forKey: "inputCubeDimension")
        cube.setValue(data, forKey: "inputCubeData")
        cube.setValue(srgb, forKey: "inputColorSpace")
        return cube.outputImage ?? input
    }
}
