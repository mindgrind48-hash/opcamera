import Foundation
import CoreImage

public final class AGTextureEngine: @unchecked Sendable {
    private let filmEngine = AGFilmEngine()

    public init() {}

    /// Original AG Texture Presets inspired by modern photographic texture rendering:
    /// Standard, Soft Skin, Glow, Film, Fine Detail, Natural Texture.
    /// (Note: Soft Skin's face-aware smoothing runs in `AGBeautyEngine` with Vision exclusion masks.)
    public func applyTexture(
        _ input: CIImage,
        preset: AGTexturePreset,
        intensity: Double,
        glowIntensity: Double,
        glowSoftness: Double,
        glowThreshold: Double,
        glowWarmth: Double,
        grainSize: AGGrainSize,
        grainStrength: Double,
        grainChroma: Double,
        fade: Double,
        halation: Double
    ) -> CIImage {
        let t = AGMath.clamp(intensity, min: 0.0, max: 1.0)
        var image = input
        var extraGlow = 0.0
        var extraGrain = 0.0
        var extraFade = 0.0
        var extraHalation = 0.0

        switch preset {
        case .standard:
            break
        case .softSkin:
            // Global micro-contrast gentleness paired with AGSkinSegmentation + AGBeautyEngine
            if t > 0.01, let cc = CIFilter(name: "CIColorControls") {
                cc.setValue(image, forKey: kCIInputImageKey)
                cc.setValue(1.0 - 0.05 * t, forKey: kCIInputContrastKey)
                cc.setValue(0.012 * t, forKey: kCIInputBrightnessKey)
                if let out = cc.outputImage { image = out }
            }
            extraGlow = 0.14 * t
        case .glow:
            extraGlow = 0.55 * t
        case .film:
            extraGrain = 0.36 * t
            extraFade = 0.28 * t
            extraHalation = 0.24 * t
        case .fineDetail:
            if t > 0.01, let shp = CIFilter(name: "CIUnsharpMask") {
                shp.setValue(image, forKey: kCIInputImageKey)
                shp.setValue(1.6, forKey: kCIInputRadiusKey)
                shp.setValue(0.32 * t, forKey: kCIInputIntensityKey)
                if let out = shp.outputImage { image = out }
            }
        case .naturalTexture:
            if t > 0.01, let shp = CIFilter(name: "CISharpenLuminance") {
                shp.setValue(image, forKey: kCIInputImageKey)
                shp.setValue(0.18 * t, forKey: kCIInputSharpnessKey)
                shp.setValue(0.85, forKey: "inputRadius")
                if let out = shp.outputImage { image = out }
            }
        }

        // Glow highlight bloom (independent of film grain)
        let totalGlow = AGMath.clamp(glowIntensity + extraGlow, min: 0.0, max: 1.0)
        if totalGlow > 0.005 {
            image = applyGlowBloom(
                image,
                intensity: totalGlow,
                softness: glowSoftness,
                threshold: glowThreshold,
                warmth: glowWarmth
            )
        }

        // Film grain / fade / halation
        image = filmEngine.applyFilmTexture(
            image,
            grainSize: grainSize,
            grainStrength: AGMath.clamp(grainStrength + extraGrain, min: 0.0, max: 1.0),
            grainChroma: grainChroma,
            fade: AGMath.clamp(fade + extraFade, min: 0.0, max: 1.0),
            halation: AGMath.clamp(halation + extraHalation, min: 0.0, max: 1.0)
        )

        return image
    }

    /// Subtle highlight diffusion / bloom preserving shadow depth and crisp midtones.
    public func applyGlowBloom(
        _ input: CIImage,
        intensity: Double,
        softness: Double,
        threshold: Double,
        warmth: Double
    ) -> CIImage {
        let extent = input.extent
        let thr = AGMath.clamp(threshold, min: 0.3, max: 0.96)
        let soft = AGMath.clamp(softness, min: 0.05, max: 1.0)
        let amp = AGMath.clamp(intensity, min: 0.0, max: 1.0)

        let bias = CGFloat(-thr * 2.1)
        let gain: CGFloat = 2.2
        let w = AGMath.clamp(warmth, min: -1.0, max: 1.0)
        let rMul = CGFloat(1.0 + max(0.0, w) * 0.22)
        let gMul = CGFloat(1.0)
        let bMul = CGFloat(1.0 + max(0.0, -w) * 0.24)

        guard let mat = CIFilter(name: "CIColorMatrix") else { return input }
        mat.setValue(input, forKey: kCIInputImageKey)
        mat.setValue(CIVector(x: gain * rMul, y: 0, z: 0, w: 0), forKey: "inputRVector")
        mat.setValue(CIVector(x: 0, y: gain * gMul, z: 0, w: 0), forKey: "inputGVector")
        mat.setValue(CIVector(x: 0, y: 0, z: gain * bMul, w: 0), forKey: "inputBVector")
        mat.setValue(CIVector(x: bias, y: bias, z: bias, w: 0), forKey: "inputBiasVector")
        guard let hi = mat.outputImage?.clampedToExtent() else { return input }

        let radius = max(3.0, min(42.0, Double(min(extent.width, extent.height)) * (0.01 + soft * 0.045)))
        guard let blur = CIFilter(name: "CIGaussianBlur") else { return input }
        blur.setValue(hi, forKey: kCIInputImageKey)
        blur.setValue(radius, forKey: kCIInputRadiusKey)
        guard let glowLayer = blur.outputImage?.cropped(to: extent) else { return input }

        // Core Image uses premultiplied alpha. Scale RGB and alpha together before blending,
        // otherwise the screen blend can receive full-strength glow RGB at a reduced alpha.
        guard let atten = CIFilter(name: "CIColorMatrix") else { return input }
        atten.setValue(glowLayer, forKey: kCIInputImageKey)
        let glowOpacity = CGFloat(amp * 0.42)
        atten.setValue(CIVector(x: glowOpacity, y: 0, z: 0, w: 0), forKey: "inputRVector")
        atten.setValue(CIVector(x: 0, y: glowOpacity, z: 0, w: 0), forKey: "inputGVector")
        atten.setValue(CIVector(x: 0, y: 0, z: glowOpacity, w: 0), forKey: "inputBVector")
        atten.setValue(CIVector(x: 0, y: 0, z: 0, w: glowOpacity), forKey: "inputAVector")
        guard let scaledGlow = atten.outputImage,
              let screen = CIFilter(name: "CIScreenBlendMode") else { return input }
        screen.setValue(scaledGlow, forKey: kCIInputImageKey)
        screen.setValue(input, forKey: kCIInputBackgroundImageKey)
        return screen.outputImage?.cropped(to: extent) ?? input
    }
}
