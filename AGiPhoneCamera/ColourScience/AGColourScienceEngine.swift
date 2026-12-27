import Foundation
import CoreImage

public struct AGLookRecipe: Sendable {
    public let saturation: Double        // 0...2 (1 neutral)
    public let vibrance: Double          // -1...1
    public let contrast: Double          // 0.7...1.5
    public let brightness: Double        // -0.2...0.2
    public let warmthKelvinShift: Double // relative delta from 6500K
    public let tintShift: Double         // -40...40
    public let fade: Double              // 0...1
    public let shadowHue: Double         // degrees
    public let shadowSat: Double         // 0...0.4
    public let highlightHue: Double      // degrees
    public let highlightSat: Double      // 0...0.4
    public let isMonochrome: Bool
    public let vignette: Double          // 0...0.6
    public let grainHint: Double         // 0...0.3
}

public final class AGColourScienceEngine: @unchecked Sendable {
    private let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    public init() {}

    /// Original AG Colour Science profiles (zero third-party preset data or trademarks).
    public static func recipe(for look: AGColourLook) -> AGLookRecipe {
        switch look {
        case .agNatural:
            return .init(saturation: 1.02, vibrance: 0.08, contrast: 1.02, brightness: 0.0, warmthKelvinShift: 0, tintShift: 0, fade: 0.0, shadowHue: 0, shadowSat: 0, highlightHue: 0, highlightSat: 0, isMonochrome: false, vignette: 0.0, grainHint: 0.0)
        case .agNeutral:
            return .init(saturation: 0.98, vibrance: 0.0, contrast: 0.98, brightness: 0.0, warmthKelvinShift: 0, tintShift: 0, fade: 0.0, shadowHue: 0, shadowSat: 0, highlightHue: 0, highlightSat: 0, isMonochrome: false, vignette: 0.0, grainHint: 0.0)
        case .agPortrait:
            return .init(saturation: 0.97, vibrance: 0.10, contrast: 1.01, brightness: 0.015, warmthKelvinShift: 260, tintShift: 4, fade: 0.02, shadowHue: 25, shadowSat: 0.05, highlightHue: 38, highlightSat: 0.07, isMonochrome: false, vignette: 0.10, grainHint: 0.0)
        case .agSoftSkin:
            return .init(saturation: 0.95, vibrance: 0.08, contrast: 0.97, brightness: 0.02, warmthKelvinShift: 320, tintShift: 6, fade: 0.04, shadowHue: 20, shadowSat: 0.04, highlightHue: 40, highlightSat: 0.08, isMonochrome: false, vignette: 0.06, grainHint: 0.0)
        case .agGlow:
            return .init(saturation: 1.02, vibrance: 0.12, contrast: 0.99, brightness: 0.025, warmthKelvinShift: 420, tintShift: 3, fade: 0.05, shadowHue: 35, shadowSat: 0.05, highlightHue: 44, highlightSat: 0.12, isMonochrome: false, vignette: 0.05, grainHint: 0.0)
        case .agWarm:
            return .init(saturation: 1.06, vibrance: 0.10, contrast: 1.03, brightness: 0.01, warmthKelvinShift: 850, tintShift: 5, fade: 0.0, shadowHue: 30, shadowSat: 0.06, highlightHue: 42, highlightSat: 0.10, isMonochrome: false, vignette: 0.06, grainHint: 0.0)
        case .agCool:
            return .init(saturation: 0.96, vibrance: 0.06, contrast: 1.04, brightness: 0.0, warmthKelvinShift: -950, tintShift: -4, fade: 0.0, shadowHue: 215, shadowSat: 0.09, highlightHue: 205, highlightSat: 0.06, isMonochrome: false, vignette: 0.08, grainHint: 0.0)
        case .agRichContrast:
            return .init(saturation: 1.12, vibrance: 0.14, contrast: 1.18, brightness: -0.01, warmthKelvinShift: 120, tintShift: 0, fade: 0.0, shadowHue: 225, shadowSat: 0.05, highlightHue: 40, highlightSat: 0.04, isMonochrome: false, vignette: 0.18, grainHint: 0.0)
        case .agCinematic:
            return .init(saturation: 0.94, vibrance: 0.10, contrast: 1.12, brightness: -0.015, warmthKelvinShift: 180, tintShift: -2, fade: 0.06, shadowHue: 198, shadowSat: 0.14, highlightHue: 36, highlightSat: 0.12, isMonochrome: false, vignette: 0.22, grainHint: 0.10)
        case .agGoldenHour:
            return .init(saturation: 1.10, vibrance: 0.16, contrast: 1.06, brightness: 0.01, warmthKelvinShift: 1250, tintShift: 7, fade: 0.03, shadowHue: 22, shadowSat: 0.08, highlightHue: 38, highlightSat: 0.18, isMonochrome: false, vignette: 0.12, grainHint: 0.04)
        case .agFilmClassic:
            return .init(saturation: 0.92, vibrance: 0.06, contrast: 1.08, brightness: 0.0, warmthKelvinShift: 340, tintShift: 4, fade: 0.12, shadowHue: 165, shadowSat: 0.06, highlightHue: 42, highlightSat: 0.09, isMonochrome: false, vignette: 0.14, grainHint: 0.18)
        case .agVintage:
            return .init(saturation: 0.82, vibrance: -0.04, contrast: 0.96, brightness: 0.015, warmthKelvinShift: 620, tintShift: 8, fade: 0.24, shadowHue: 45, shadowSat: 0.10, highlightHue: 48, highlightSat: 0.14, isMonochrome: false, vignette: 0.26, grainHint: 0.22)
        case .agChrome:
            return .init(saturation: 1.16, vibrance: 0.06, contrast: 1.22, brightness: -0.02, warmthKelvinShift: -180, tintShift: 2, fade: 0.0, shadowHue: 220, shadowSat: 0.08, highlightHue: 46, highlightSat: 0.05, isMonochrome: false, vignette: 0.16, grainHint: 0.08)
        case .agFaded:
            return .init(saturation: 0.86, vibrance: 0.0, contrast: 0.92, brightness: 0.03, warmthKelvinShift: 150, tintShift: 2, fade: 0.34, shadowHue: 200, shadowSat: 0.07, highlightHue: 40, highlightSat: 0.06, isMonochrome: false, vignette: 0.10, grainHint: 0.14)
        case .agMono:
            return .init(saturation: 0.0, vibrance: 0.0, contrast: 1.14, brightness: 0.0, warmthKelvinShift: 0, tintShift: 0, fade: 0.04, shadowHue: 0, shadowSat: 0, highlightHue: 0, highlightSat: 0, isMonochrome: true, vignette: 0.14, grainHint: 0.12)
        case .agNoir:
            return .init(saturation: 0.0, vibrance: 0.0, contrast: 1.38, brightness: -0.04, warmthKelvinShift: 0, tintShift: 0, fade: 0.02, shadowHue: 0, shadowSat: 0, highlightHue: 0, highlightSat: 0, isMonochrome: true, vignette: 0.36, grainHint: 0.22)
        case .agLandscape:
            return .init(saturation: 1.14, vibrance: 0.20, contrast: 1.10, brightness: 0.0, warmthKelvinShift: -80, tintShift: -2, fade: 0.0, shadowHue: 210, shadowSat: 0.05, highlightHue: 48, highlightSat: 0.05, isMonochrome: false, vignette: 0.10, grainHint: 0.0)
        case .agStreet:
            return .init(saturation: 0.90, vibrance: 0.04, contrast: 1.18, brightness: -0.015, warmthKelvinShift: -240, tintShift: 0, fade: 0.08, shadowHue: 212, shadowSat: 0.09, highlightHue: 34, highlightSat: 0.05, isMonochrome: false, vignette: 0.20, grainHint: 0.14)
        case .agNight:
            return .init(saturation: 1.06, vibrance: 0.14, contrast: 1.12, brightness: 0.01, warmthKelvinShift: -520, tintShift: 4, fade: 0.04, shadowHue: 222, shadowSat: 0.14, highlightHue: 32, highlightSat: 0.10, isMonochrome: false, vignette: 0.18, grainHint: 0.10)
        case .igCrispHDR:
            // GCam-inspired balanced cool-neutral micro-contrast & deep shadow integrity
            return .init(saturation: 1.05, vibrance: 0.14, contrast: 1.14, brightness: 0.01, warmthKelvinShift: -210, tintShift: 2, fade: 0.0, shadowHue: 215, shadowSat: 0.06, highlightHue: 45, highlightSat: 0.04, isMonochrome: false, vignette: 0.08, grainHint: 0.0)
        case .igTrueSkin:
            // Natural skin undertone fidelity inspired by modern Pro portrait pipelines
            return .init(saturation: 0.99, vibrance: 0.11, contrast: 1.03, brightness: 0.018, warmthKelvinShift: 180, tintShift: 5, fade: 0.02, shadowHue: 28, shadowSat: 0.04, highlightHue: 40, highlightSat: 0.07, isMonochrome: false, vignette: 0.05, grainHint: 0.0)
        case .igMoodyCinema:
            // Deep rich blacks, muted greens, warm amber highlights
            return .init(saturation: 0.92, vibrance: 0.08, contrast: 1.20, brightness: -0.02, warmthKelvinShift: 240, tintShift: -3, fade: 0.07, shadowHue: 204, shadowSat: 0.16, highlightHue: 36, highlightSat: 0.14, isMonochrome: false, vignette: 0.24, grainHint: 0.12)
        case .igSoftDaylight:
            // Bright airy highlights with soft shadow lift and clean pastel skin
            return .init(saturation: 1.03, vibrance: 0.12, contrast: 0.96, brightness: 0.04, warmthKelvinShift: 290, tintShift: 4, fade: 0.08, shadowHue: 200, shadowSat: 0.03, highlightHue: 44, highlightSat: 0.09, isMonochrome: false, vignette: 0.04, grainHint: 0.02)
        case .agCustom:
            return .init(saturation: 1.0, vibrance: 0.0, contrast: 1.0, brightness: 0.0, warmthKelvinShift: 0, tintShift: 0, fade: 0.0, shadowHue: 0, shadowSat: 0, highlightHue: 0, highlightSat: 0, isMonochrome: false, vignette: 0.0, grainHint: 0.0)
        }
    }

    public func applyLook(_ input: CIImage, look: AGColourLook, intensity: Double) -> CIImage {
        let t = AGMath.clamp(intensity, min: 0.0, max: 1.0)
        if t < 0.005 || look == .agCustom { return input }
        let r = Self.recipe(for: look)
        var image = input

        if r.isMonochrome {
            if let mono = CIFilter(name: "CIPhotoEffectMono") {
                mono.setValue(image, forKey: kCIInputImageKey)
                if let out = mono.outputImage { image = out }
            }
        }

        if abs(r.warmthKelvinShift) > 10 || abs(r.tintShift) > 0.5 {
            image = applyTemperatureAndTint(image, targetKelvin: 6500.0 + r.warmthKelvinShift * t, tint: r.tintShift * t)
        }

        if let cc = CIFilter(name: "CIColorControls") {
            cc.setValue(image, forKey: kCIInputImageKey)
            cc.setValue(r.isMonochrome ? 0.0 : AGMath.lerp(1.0, r.saturation, t: t), forKey: kCIInputSaturationKey)
            cc.setValue(AGMath.lerp(1.0, r.contrast, t: t), forKey: kCIInputContrastKey)
            cc.setValue(r.brightness * t, forKey: kCIInputBrightnessKey)
            if let out = cc.outputImage { image = out }
        }

        if !r.isMonochrome && abs(r.vibrance) > 0.005 {
            if let vib = CIFilter(name: "CIVibrance") {
                vib.setValue(image, forKey: kCIInputImageKey)
                vib.setValue(r.vibrance * t, forKey: "inputAmount")
                if let out = vib.outputImage { image = out }
            }
        }

        if r.shadowSat * t > 0.005 || r.highlightSat * t > 0.005 {
            image = applySplitToning(
                image,
                shadowHue: r.shadowHue, shadowSat: r.shadowSat * t,
                midtoneHue: 0, midtoneSat: 0,
                highlightHue: r.highlightHue, highlightSat: r.highlightSat * t
            )
        }

        if r.fade * t > 0.005 {
            image = applyFade(image, amount: r.fade * t)
        }

        if r.vignette * t > 0.005 {
            image = applyVignette(image, intensity: r.vignette * t)
        }

        if t < 0.995 {
            image = blend(original: input, processed: image, amount: t)
        }
        return image
    }

    public func applyGrading(_ input: CIImage, grading: AGColorGradingSettings, style: AGStyleSettings) -> CIImage {
        var image = input

        // Exposure EV
        if abs(grading.exposureEV) > 0.005 {
            if let exp = CIFilter(name: "CIExposureAdjust") {
                exp.setValue(image, forKey: kCIInputImageKey)
                exp.setValue(grading.exposureEV, forKey: kCIInputEVKey)
                if let out = exp.outputImage { image = out }
            }
        }

        // Combined white balance + style warmth/tint
        let totalKelvin = grading.temperatureKelvin + style.warmth * 1600.0
        let totalTint = grading.tintOffset + style.tint * 55.0 + style.colour * 14.0
        if abs(totalKelvin - 6500.0) > 15 || abs(totalTint) > 0.5 {
            image = applyTemperatureAndTint(image, targetKelvin: totalKelvin, tint: totalTint)
        }

        // Highlights / Shadows from style
        if abs(style.highlights) > 0.005 || abs(style.shadows) > 0.005 {
            if let hs = CIFilter(name: "CIHighlightShadowAdjust") {
                hs.setValue(image, forKey: kCIInputImageKey)
                hs.setValue(AGMath.clamp(style.shadows, min: -1.0, max: 1.0), forKey: "inputShadowAmount")
                hs.setValue(AGMath.clamp(1.0 + style.highlights * 0.7, min: 0.25, max: 1.5), forKey: "inputHighlightAmount")
                if let out = hs.outputImage { image = out }
            }
        }

        // Tone / Contrast / Saturation / Black & White point
        let sat = AGMath.clamp(1.0 + style.saturation + style.colour * 0.35, min: 0.0, max: 2.0)
        let contrast = AGMath.clamp(1.0 + style.contrast * 0.55 + style.tone * 0.28, min: 0.5, max: 1.8)
        let bright = AGMath.clamp(style.tone * 0.08 - grading.blackPoint * 0.15 + (grading.whitePoint - 1.0) * 0.12, min: -0.35, max: 0.35)
        if abs(sat - 1.0) > 0.004 || abs(contrast - 1.0) > 0.004 || abs(bright) > 0.004 {
            if let cc = CIFilter(name: "CIColorControls") {
                cc.setValue(image, forKey: kCIInputImageKey)
                cc.setValue(sat, forKey: kCIInputSaturationKey)
                cc.setValue(contrast, forKey: kCIInputContrastKey)
                cc.setValue(bright, forKey: kCIInputBrightnessKey)
                if let out = cc.outputImage { image = out }
            }
        }

        if abs(style.vibrance) > 0.005 {
            if let vib = CIFilter(name: "CIVibrance") {
                vib.setValue(image, forKey: kCIInputImageKey)
                vib.setValue(style.vibrance, forKey: "inputAmount")
                if let out = vib.outputImage { image = out }
            }
        }

        // Curves (RGB + Master)
        if !isIdentityCurve(grading.masterCurve) || !isIdentityCurve(grading.redCurve) || !isIdentityCurve(grading.greenCurve) || !isIdentityCurve(grading.blueCurve) {
            image = applyRGBCurves(image, master: grading.masterCurve, r: grading.redCurve, g: grading.greenCurve, b: grading.blueCurve)
        }

        // 8-band HSL adjustments
        if grading.hslHueShift.contains(where: { abs($0) > 0.005 }) ||
           grading.hslSaturation.contains(where: { abs($0) > 0.005 }) ||
           grading.hslLuminance.contains(where: { abs($0) > 0.005 }) {
            image = applyHSL8Band(image, hueShift: grading.hslHueShift, satShift: grading.hslSaturation, lumShift: grading.hslLuminance)
        }

        // 3-way Colour Wheels / Split Toning
        if grading.shadowSaturation > 0.005 || grading.midtoneSaturation > 0.005 || grading.highlightSaturation > 0.005 {
            image = applySplitToning(
                image,
                shadowHue: grading.shadowHue, shadowSat: grading.shadowSaturation,
                midtoneHue: grading.midtoneHue, midtoneSat: grading.midtoneSaturation,
                highlightHue: grading.highlightHue, highlightSat: grading.highlightSaturation
            )
        }

        // Noise reduction & sharpness
        if grading.noiseReduction > 0.005 {
            if let nr = CIFilter(name: "CINoiseReduction") {
                nr.setValue(image, forKey: kCIInputImageKey)
                nr.setValue(grading.noiseReduction * 0.05, forKey: "inputNoiseLevel")
                nr.setValue(0.35, forKey: "inputSharpness")
                if let out = nr.outputImage { image = out }
            }
        }
        if grading.sharpness > 0.005 {
            if let shp = CIFilter(name: "CISharpenLuminance") {
                shp.setValue(image, forKey: kCIInputImageKey)
                shp.setValue(grading.sharpness * 0.85, forKey: kCIInputSharpnessKey)
                if let out = shp.outputImage { image = out }
            }
        }

        if grading.vignette > 0.005 {
            image = applyVignette(image, intensity: grading.vignette)
        }

        return image
    }

    public func applyTemperatureAndTint(_ input: CIImage, targetKelvin: Double, tint: Double) -> CIImage {
        guard let filter = CIFilter(name: "CITemperatureAndTint") else { return input }
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(CIVector(x: 6500, y: 0), forKey: "inputNeutral")
        filter.setValue(CIVector(x: CGFloat(AGMath.clamp(targetKelvin, min: 2000, max: 12000)), y: CGFloat(AGMath.clamp(tint, min: -100, max: 100))), forKey: "inputTargetNeutral")
        return filter.outputImage ?? input
    }

    public func applyFade(_ input: CIImage, amount: Double) -> CIImage {
        let lift = CGFloat(AGMath.clamp(amount, min: 0, max: 1) * 0.14)
        guard let curve = CIFilter(name: "CIToneCurve") else { return input }
        curve.setValue(input, forKey: kCIInputImageKey)
        curve.setValue(CIVector(x: 0.0, y: lift), forKey: "inputPoint0")
        curve.setValue(CIVector(x: 0.25, y: 0.25 + lift * 0.55), forKey: "inputPoint1")
        curve.setValue(CIVector(x: 0.5, y: 0.5), forKey: "inputPoint2")
        curve.setValue(CIVector(x: 0.75, y: 0.75 - lift * 0.15), forKey: "inputPoint3")
        curve.setValue(CIVector(x: 1.0, y: 1.0 - lift * 0.28), forKey: "inputPoint4")
        return curve.outputImage ?? input
    }

    public func applyVignette(_ input: CIImage, intensity: Double) -> CIImage {
        guard let v = CIFilter(name: "CIVignette") else { return input }
        v.setValue(input, forKey: kCIInputImageKey)
        v.setValue(AGMath.clamp(intensity, min: 0, max: 1) * 1.4, forKey: kCIInputIntensityKey)
        v.setValue(1.4, forKey: kCIInputRadiusKey)
        return v.outputImage ?? input
    }

    public func applySplitToning(
        _ input: CIImage,
        shadowHue: Double, shadowSat: Double,
        midtoneHue: Double, midtoneSat: Double,
        highlightHue: Double, highlightSat: Double
    ) -> CIImage {
        let dim = 17
        var floats = [Float](repeating: 0, count: dim * dim * dim * 4)
        let sTint = Self.hueToUnitRGB(hueDegrees: shadowHue)
        let mTint = Self.hueToUnitRGB(hueDegrees: midtoneHue)
        let hTint = Self.hueToUnitRGB(hueDegrees: highlightHue)
        let maxIdx = Float(dim - 1)
        var i = 0
        for bi in 0..<dim {
            let b = Double(Float(bi) / maxIdx)
            for gi in 0..<dim {
                let g = Double(Float(gi) / maxIdx)
                for ri in 0..<dim {
                    let r = Double(Float(ri) / maxIdx)
                    let lum = AGMath.luminance(r: r, g: g, b: b)
                    let wS = pow(AGMath.clamp(1.0 - lum, min: 0, max: 1), 1.8) * shadowSat * 0.28
                    let wM = exp(-pow((lum - 0.5) / 0.28, 2.0)) * midtoneSat * 0.22
                    let wH = pow(AGMath.clamp(lum, min: 0, max: 1), 1.8) * highlightSat * 0.28

                    let nr = r + (sTint.r - 0.5) * wS + (mTint.r - 0.5) * wM + (hTint.r - 0.5) * wH
                    let ng = g + (sTint.g - 0.5) * wS + (mTint.g - 0.5) * wM + (hTint.g - 0.5) * wH
                    let nb = b + (sTint.b - 0.5) * wS + (mTint.b - 0.5) * wM + (hTint.b - 0.5) * wH

                    floats[i]     = Float(AGMath.clamp(nr, min: 0, max: 1))
                    floats[i + 1] = Float(AGMath.clamp(ng, min: 0, max: 1))
                    floats[i + 2] = Float(AGMath.clamp(nb, min: 0, max: 1))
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

    public func applyRGBCurves(_ input: CIImage, master: [Double], r: [Double], g: [Double], b: [Double]) -> CIImage {
        let dim = 17
        var floats = [Float](repeating: 0, count: dim * dim * dim * 4)
        let maxIdx = Float(dim - 1)
        var i = 0
        for bi in 0..<dim {
            let bv = AGMath.evaluateToneCurve(x: AGMath.evaluateToneCurve(x: Double(Float(bi) / maxIdx), points: b), points: master)
            for gi in 0..<dim {
                let gv = AGMath.evaluateToneCurve(x: AGMath.evaluateToneCurve(x: Double(Float(gi) / maxIdx), points: g), points: master)
                for ri in 0..<dim {
                    let rv = AGMath.evaluateToneCurve(x: AGMath.evaluateToneCurve(x: Double(Float(ri) / maxIdx), points: r), points: master)
                    floats[i]     = Float(rv)
                    floats[i + 1] = Float(gv)
                    floats[i + 2] = Float(bv)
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

    public func applyHSL8Band(_ input: CIImage, hueShift: [Double], satShift: [Double], lumShift: [Double]) -> CIImage {
        let dim = 17
        let centers = [0.0, 30.0, 60.0, 120.0, 180.0, 235.0, 280.0, 325.0]
        var floats = [Float](repeating: 0, count: dim * dim * dim * 4)
        let maxIdx = Float(dim - 1)
        var i = 0
        for bi in 0..<dim {
            let b = Double(Float(bi) / maxIdx)
            for gi in 0..<dim {
                let g = Double(Float(gi) / maxIdx)
                for ri in 0..<dim {
                    let r = Double(Float(ri) / maxIdx)
                    var (h, s, l) = Self.rgbToHSL(r: r, g: g, b: b)
                    if s > 0.03 {
                        var dh = 0.0, ds = 0.0, dl = 0.0
                        for band in 0..<min(8, centers.count) {
                            let dist = Self.hueDistance(h, centers[band])
                            let w = max(0.0, 1.0 - dist / 42.0) * min(1.0, s * 2.5)
                            if band < hueShift.count { dh += hueShift[band] * 28.0 * w }
                            if band < satShift.count { ds += satShift[band] * 0.65 * w }
                            if band < lumShift.count { dl += lumShift[band] * 0.30 * w }
                        }
                        h = (h + dh).truncatingRemainder(dividingBy: 360.0)
                        if h < 0 { h += 360.0 }
                        s = AGMath.clamp(s * (1.0 + ds), min: 0.0, max: 1.0)
                        l = AGMath.clamp(l + dl, min: 0.0, max: 1.0)
                    }
                    let (nr, ng, nb) = Self.hslToRGB(h: h, s: s, l: l)
                    floats[i] = Float(nr)
                    floats[i + 1] = Float(ng)
                    floats[i + 2] = Float(nb)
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

    private func blend(original: CIImage, processed: CIImage, amount: Double) -> CIImage {
        let a = CGFloat(AGMath.clamp(amount, min: 0, max: 1))
        guard let matrix = CIFilter(name: "CIColorMatrix") else { return processed }
        matrix.setValue(processed, forKey: kCIInputImageKey)
        matrix.setValue(CIVector(x: a, y: 0, z: 0, w: 0), forKey: "inputRVector")
        matrix.setValue(CIVector(x: 0, y: a, z: 0, w: 0), forKey: "inputGVector")
        matrix.setValue(CIVector(x: 0, y: 0, z: a, w: 0), forKey: "inputBVector")
        matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: a), forKey: "inputAVector")
        guard let tinted = matrix.outputImage,
              let comp = CIFilter(name: "CISourceOverCompositing") else { return processed }
        comp.setValue(tinted, forKey: kCIInputImageKey)
        comp.setValue(original, forKey: kCIInputBackgroundImageKey)
        return comp.outputImage ?? processed
    }

    private func isIdentityCurve(_ pts: [Double]) -> Bool {
        guard pts.count == 5 else { return true }
        let id = [0.0, 0.25, 0.5, 0.75, 1.0]
        return zip(pts, id).allSatisfy { abs($0 - $1) < 0.004 }
    }

    public static func hueToUnitRGB(hueDegrees: Double) -> (r: Double, g: Double, b: Double) {
        hslToRGB(h: hueDegrees.truncatingRemainder(dividingBy: 360.0), s: 0.9, l: 0.5)
    }

    private static func hueDistance(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360.0)
        return d > 180.0 ? 360.0 - d : d
    }

    public static func rgbToHSL(r: Double, g: Double, b: Double) -> (h: Double, s: Double, l: Double) {
        let mx = max(r, max(g, b))
        let mn = min(r, min(g, b))
        let l = (mx + mn) * 0.5
        if mx == mn { return (0, 0, l) }
        let d = mx - mn
        let s = l > 0.5 ? d / (2.0 - mx - mn) : d / (mx + mn)
        var h: Double
        if mx == r {
            h = (g - b) / d + (g < b ? 6.0 : 0.0)
        } else if mx == g {
            h = (b - r) / d + 2.0
        } else {
            h = (r - g) / d + 4.0
        }
        return (h * 60.0, s, l)
    }

    public static func hslToRGB(h: Double, s: Double, l: Double) -> (r: Double, g: Double, b: Double) {
        let hh = ((h.truncatingRemainder(dividingBy: 360.0)) + 360.0).truncatingRemainder(dividingBy: 360.0) / 360.0
        if s == 0 { return (l, l, l) }
        let q = l < 0.5 ? l * (1.0 + s) : l + s - l * s
        let p = 2.0 * l - q
        func hue2rgb(_ tIn: Double) -> Double {
            var t = tIn
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6.0 { return p + (q - p) * 6.0 * t }
            if t < 0.5 { return q }
            if t < 2.0 / 3.0 { return p + (q - p) * (2.0 / 3.0 - t) * 6.0 }
            return p
        }
        return (hue2rgb(hh + 1.0 / 3.0), hue2rgb(hh), hue2rgb(hh - 1.0 / 3.0))
    }
}
