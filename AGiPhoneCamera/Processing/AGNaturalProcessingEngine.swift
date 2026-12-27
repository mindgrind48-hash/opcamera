import Foundation
import CoreImage

public final class AGNaturalProcessingEngine: @unchecked Sendable {
    private let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private var cachedFilmicCube: (key: String, data: Data)?
    private let cacheLock = NSLock()

    public init() {}

    /// Applies AG Pure / Natural / Smart HDR baseline tone mapping, Dynamic Range Enhancer,
    /// Processing Intensity (0–100%), and AG Tone Fusion highlight/shadow recovery.
    public func process(
        _ input: CIImage,
        mode: AGProcessingMode,
        processingIntensity: Double,
        dynamicRangeLevel: AGDynamicRangeLevel,
        toneFusionHighlights: Double = 0.0,
        toneFusionShadows: Double = 0.0
    ) -> CIImage {
        let t = AGMath.clamp(processingIntensity / 100.0, min: 0.0, max: 1.0)
        var image = input

        // Mode-specific filmic shoulder & subtle baseline character
        let shoulderStrength: Double
        let baseContrast: Double
        let baseVibrance: Double
        let baseSharpen: Double
        let baseNR: Double

        switch mode {
        case .stockOff:
            // Pure untouched passthrough: zero contrast, vibrance, sharpening, NR, or filmic curve
            shoulderStrength = 0.0
            baseContrast = 1.0
            baseVibrance = 0.0
            baseSharpen = 0.0
            baseNR = 0.0
        case .pure:
            // Process Zero ethos: zero aggressive sharpening/NR/contrast/saturation
            shoulderStrength = 0.12 * t
            baseContrast = 1.0 + 0.04 * t
            baseVibrance = 0.04 * t
            baseSharpen = 0.08 * t
            baseNR = 0.0
        case .natural:
            // Natural photographic rendering: gentle filmic roll-off, balanced skin & micro-detail
            shoulderStrength = 0.30 + 0.28 * t
            baseContrast = 0.99 + 0.07 * t
            baseVibrance = 0.04 + 0.09 * t
            baseSharpen = 0.06 + 0.16 * t
            baseNR = 0.008 * t
        case .smartHDR:
            // Post-fusion natural tone recovery (never flattens or halos)
            shoulderStrength = 0.45 + 0.30 * t
            baseContrast = 1.0 + 0.08 * t
            baseVibrance = 0.06 + 0.10 * t
            baseSharpen = 0.08 + 0.20 * t
            baseNR = 0.014 * t
        }

        // Dynamic Range Enhancer (Off / Light / Medium / Strong) — user-locked strength
        let dre = dynamicRangeLevel.strength
        let totalShadowLift = AGMath.clamp(dre * 0.46 + toneFusionShadows * 0.65, min: 0.0, max: 1.0)
        let totalHighlightRecover = AGMath.clamp(dre * 0.48 + toneFusionHighlights * 0.65, min: 0.0, max: 1.0)

        if totalShadowLift > 0.005 || totalHighlightRecover > 0.005 {
            if let hs = CIFilter(name: "CIHighlightShadowAdjust") {
                hs.setValue(image, forKey: kCIInputImageKey)
                hs.setValue(totalShadowLift, forKey: "inputShadowAmount")
                // Core Image inputHighlightAmount: 1.0 = no recovery, 0.0 = max recovery
                hs.setValue(1.0 - totalHighlightRecover * 0.72, forKey: "inputHighlightAmount")
                hs.setValue(1.2, forKey: "inputRadius")
                if let out = hs.outputImage { image = out }
            }
        }

        // Filmic highlight roll-off via 3D LUT cube (preserves hue integrity in bright skies & skin)
        if shoulderStrength > 0.01 {
            image = applyFilmicCurve(image, shoulderStrength: shoulderStrength, blackLift: mode == .pure ? 0.0 : 0.008 * t)
        }

        // Gentle colour & contrast tuning
        if abs(baseContrast - 1.0) > 0.002 {
            if let cc = CIFilter(name: "CIColorControls") {
                cc.setValue(image, forKey: kCIInputImageKey)
                cc.setValue(baseContrast, forKey: kCIInputContrastKey)
                cc.setValue(1.0, forKey: kCIInputSaturationKey)
                cc.setValue(0.0, forKey: kCIInputBrightnessKey)
                if let out = cc.outputImage { image = out }
            }
        }

        if abs(baseVibrance) > 0.005 {
            if let vib = CIFilter(name: "CIVibrance") {
                vib.setValue(image, forKey: kCIInputImageKey)
                vib.setValue(baseVibrance, forKey: "inputAmount")
                if let out = vib.outputImage { image = out }
            }
        }

        if baseNR > 0.002 {
            if let nr = CIFilter(name: "CINoiseReduction") {
                nr.setValue(image, forKey: kCIInputImageKey)
                nr.setValue(baseNR, forKey: "inputNoiseLevel")
                nr.setValue(0.25, forKey: "inputSharpness")
                if let out = nr.outputImage { image = out }
            }
        }

        if baseSharpen > 0.005 {
            if let shp = CIFilter(name: "CISharpenLuminance") {
                shp.setValue(image, forKey: kCIInputImageKey)
                shp.setValue(baseSharpen, forKey: kCIInputSharpnessKey)
                shp.setValue(0.9, forKey: "inputRadius")
                if let out = shp.outputImage { image = out }
            }
        }

        return image
    }

    private func applyFilmicCurve(_ image: CIImage, shoulderStrength: Double, blackLift: Double) -> CIImage {
        let qStrength = (shoulderStrength * 20.0).rounded() / 20.0
        let qLift = (blackLift * 200.0).rounded() / 200.0
        let key = "\(qStrength)_\(qLift)"

        let cubeData: Data
        cacheLock.lock()
        if let cached = cachedFilmicCube, cached.key == key {
            cubeData = cached.data
        } else {
            cubeData = Self.buildFilmicCube(dimension: 17, shoulderStrength: qStrength, blackLift: qLift)
            cachedFilmicCube = (key, cubeData)
        }
        cacheLock.unlock()

        guard let cube = CIFilter(name: "CIColorCubeWithColorSpace") else { return image }
        cube.setValue(image, forKey: kCIInputImageKey)
        cube.setValue(17, forKey: "inputCubeDimension")
        cube.setValue(cubeData, forKey: "inputCubeData")
        cube.setValue(srgb, forKey: "inputColorSpace")
        return cube.outputImage ?? image
    }

    public static func buildFilmicCube(dimension: Int, shoulderStrength: Double, blackLift: Double) -> Data {
        var floats = [Float](repeating: 0, count: dimension * dimension * dimension * 4)
        var idx = 0
        let maxIdx = Float(dimension - 1)
        for bi in 0..<dimension {
            let b = Double(Float(bi) / maxIdx)
            for gi in 0..<dimension {
                let g = Double(Float(gi) / maxIdx)
                for ri in 0..<dimension {
                    let r = Double(Float(ri) / maxIdx)
                    // Luminance-preserving ratio avoids hue shifts in highlights
                    let lum = max(AGMath.luminance(r: r, g: g, b: b), 1e-5)
                    let mappedLum = blackLift + AGMath.filmicShoulder(lum * 1.12, shoulderStrength: shoulderStrength) * (1.0 - blackLift)
                    let ratio = mappedLum / lum
                    let rr = AGMath.lerp(AGMath.filmicShoulder(r * 1.12, shoulderStrength: shoulderStrength), r * ratio, t: 0.72)
                    let gg = AGMath.lerp(AGMath.filmicShoulder(g * 1.12, shoulderStrength: shoulderStrength), g * ratio, t: 0.72)
                    let bb = AGMath.lerp(AGMath.filmicShoulder(b * 1.12, shoulderStrength: shoulderStrength), b * ratio, t: 0.72)
                    floats[idx] = Float(AGMath.clamp(rr, min: 0.0, max: 1.0))
                    floats[idx + 1] = Float(AGMath.clamp(gg, min: 0.0, max: 1.0))
                    floats[idx + 2] = Float(AGMath.clamp(bb, min: 0.0, max: 1.0))
                    floats[idx + 3] = 1.0
                    idx += 4
                }
            }
        }
        return floats.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}
