import Foundation
import CoreImage

public final class AGFilmEngine: @unchecked Sendable {
    private let colourEngine = AGColourScienceEngine()

    public init() {}

    /// Applies organic film grain (Fine/Medium/Coarse, luminance & chroma), film fade, and highlight halation.
    /// Kept strictly independent of skin smoothing so film texture never destroys natural portrait fidelity.
    public func applyFilmTexture(
        _ input: CIImage,
        grainSize: AGGrainSize,
        grainStrength: Double,
        grainChroma: Double,
        fade: Double,
        halation: Double
    ) -> CIImage {
        var image = input
        let extent = input.extent

        // 1. Halation glow (warm red-orange bleed around high-luminance edges)
        if halation > 0.005 {
            image = applyHalation(image, extent: extent, strength: halation)
        }

        // 2. Film Fade (lifted blacks)
        if fade > 0.005 {
            image = colourEngine.applyFade(image, amount: fade)
        }

        // 3. Organic luminance/chroma grain
        if grainStrength > 0.005 {
            image = applyGrain(image, extent: extent, size: grainSize, strength: grainStrength, chroma: grainChroma)
        }

        return image.cropped(to: extent)
    }

    private func applyHalation(_ input: CIImage, extent: CGRect, strength: Double) -> CIImage {
        let s = AGMath.clamp(strength, min: 0.0, max: 1.0)
        // Extract high-luminance region via bias/scale matrix
        guard let threshold = CIFilter(name: "CIColorMatrix") else { return input }
        threshold.setValue(input, forKey: kCIInputImageKey)
        let gain: CGFloat = 3.2
        threshold.setValue(CIVector(x: gain, y: 0, z: 0, w: 0), forKey: "inputRVector")
        threshold.setValue(CIVector(x: 0, y: gain * 0.42, z: 0, w: 0), forKey: "inputGVector")
        threshold.setValue(CIVector(x: 0, y: 0, z: gain * 0.16, w: 0), forKey: "inputBVector")
        threshold.setValue(CIVector(x: -2.4, y: -1.0, z: -0.4, w: 0), forKey: "inputBiasVector")
        guard let hi = threshold.outputImage?.clampedToExtent() else { return input }

        let radius = max(4.0, min(28.0, Double(min(extent.width, extent.height)) * 0.014))
        guard let blur = CIFilter(name: "CIGaussianBlur") else { return input }
        blur.setValue(hi, forKey: kCIInputImageKey)
        blur.setValue(radius, forKey: kCIInputRadiusKey)
        guard let blurred = blur.outputImage?.cropped(to: extent) else { return input }

        guard let scale = CIFilter(name: "CIColorMatrix") else { return input }
        scale.setValue(blurred, forKey: kCIInputImageKey)
        let amp = CGFloat(s * 0.55)
        scale.setValue(CIVector(x: amp, y: 0, z: 0, w: 0), forKey: "inputRVector")
        scale.setValue(CIVector(x: 0, y: amp, z: 0, w: 0), forKey: "inputGVector")
        scale.setValue(CIVector(x: 0, y: 0, z: amp, w: 0), forKey: "inputBVector")
        guard let scaled = scale.outputImage,
              let add = CIFilter(name: "CIAdditionCompositing") else { return input }
        add.setValue(scaled, forKey: kCIInputImageKey)
        add.setValue(input, forKey: kCIInputBackgroundImageKey)
        return add.outputImage ?? input
    }

    private func applyGrain(_ input: CIImage, extent: CGRect, size: AGGrainSize, strength: Double, chroma: Double) -> CIImage {
        let s = AGMath.clamp(strength, min: 0.0, max: 1.0)
        guard let random = CIFilter(name: "CIRandomGenerator"),
              var noise = random.outputImage else { return input }

        // Scale noise to match Fine / Medium / Coarse grain cell size
        let scale = CGFloat(size.scale)
        if abs(scale - 1.0) > 0.05 {
            noise = noise.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        noise = noise.cropped(to: extent)

        // Blend between monochrome luminance grain and subtle RGB chroma grain
        let cAmt = AGMath.clamp(chroma, min: 0.0, max: 1.0)
        if let desat = CIFilter(name: "CIColorControls") {
            desat.setValue(noise, forKey: kCIInputImageKey)
            desat.setValue(cAmt * 0.65, forKey: kCIInputSaturationKey)
            desat.setValue(1.15, forKey: kCIInputContrastKey)
            if let out = desat.outputImage { noise = out }
        }

        // Control grain opacity so strength 0..1 stays photographic (never snowy digital static)
        let alpha = CGFloat(s * 0.24)
        if let mat = CIFilter(name: "CIColorMatrix") {
            mat.setValue(noise, forKey: kCIInputImageKey)
            mat.setValue(CIVector(x: alpha, y: 0, z: 0, w: 0), forKey: "inputRVector")
            mat.setValue(CIVector(x: 0, y: alpha, z: 0, w: 0), forKey: "inputGVector")
            mat.setValue(CIVector(x: 0, y: 0, z: alpha, w: 0), forKey: "inputBVector")
            mat.setValue(CIVector(x: 0, y: 0, z: 0, w: alpha), forKey: "inputAVector")
            if let out = mat.outputImage { noise = out }
        }

        guard let overlay = CIFilter(name: "CISoftLightBlendMode") else { return input }
        overlay.setValue(noise, forKey: kCIInputImageKey)
        overlay.setValue(input, forKey: kCIInputBackgroundImageKey)
        return overlay.outputImage?.cropped(to: extent) ?? input
    }
}
