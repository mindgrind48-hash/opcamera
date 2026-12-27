import Foundation
import CoreImage
import ImageIO

public struct AGRAWDevelopmentSettings: Codable, Equatable, Sendable {
    public var exposureEV: Double = 0.0
    public var temperatureKelvin: Double? = nil
    public var tint: Double? = nil
    /// 0.0 = minimal enhancement (Process Zero philosophy), 1.0 = stronger baseline development.
    public var processingIntensity: Double = 0.0
    public var lensCorrectionEnabled: Bool = true
    public var highlightRecoveryBoost: Double = 0.0 // 0...1 (higher reduces Apple default boost for flatter RAW latitude)
    public var shadowLift: Double = 0.0             // 0...1
    public var luminanceNoiseReduction: Double = 0.0
    public var colorNoiseReduction: Double = 0.12   // Slight chroma cleanup avoids harsh magenta speckles
    public var sharpness: Double = 0.0

    public init() {}

    public static func forPure(intensity: Double = 0.0, lensCorrection: Bool = true) -> AGRAWDevelopmentSettings {
        var s = AGRAWDevelopmentSettings()
        let t = AGMath.clamp(intensity / 100.0, min: 0.0, max: 1.0)
        s.processingIntensity = t
        s.lensCorrectionEnabled = lensCorrection
        s.highlightRecoveryBoost = 0.85 * (1.0 - t * 0.4)
        s.luminanceNoiseReduction = 0.18 * t
        s.colorNoiseReduction = 0.10 + 0.30 * t
        s.sharpness = 0.22 * t
        return s
    }

    public static func forNatural(intensity: Double = 50.0, lensCorrection: Bool = true) -> AGRAWDevelopmentSettings {
        var s = AGRAWDevelopmentSettings()
        let t = AGMath.clamp(intensity / 100.0, min: 0.0, max: 1.0)
        s.processingIntensity = t
        s.lensCorrectionEnabled = lensCorrection
        s.highlightRecoveryBoost = 0.45
        s.shadowLift = 0.22 * t
        s.luminanceNoiseReduction = 0.25 * t
        s.colorNoiseReduction = 0.28 + 0.25 * t
        s.sharpness = 0.30 * t
        return s
    }
}

public struct AGRAWMetadataSummary: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let isDNG: Bool
    public let iso: Double?
    public let shutterSeconds: Double?
    public let fNumber: Double?
    public let focalLengthMM: Double?
    public let cameraModel: String?
    public let make: String?
}

public final class AGRAWEngine: @unchecked Sendable {
    public init() {}

    /// Develops genuine Bayer RAW or Apple ProRAW DNG data using Core Image's `CIRAWFilter`,
    /// preserving highlight headroom and avoiding unnecessary default sharpening or denoising.
    public func developRAW(data: Data, settings: AGRAWDevelopmentSettings, identifierHint: String? = "com.adobe.raw-image") -> CIImage? {
        guard let filter = CIRAWFilter(imageData: data, identifierHint: identifierHint) else {
            AGLogger.raw.warning("CIRAWFilter could not decode RAW payload (\(data.count) bytes).")
            return nil
        }
        return apply(settings: settings, to: filter)
    }

    public func developRAW(url: URL, settings: AGRAWDevelopmentSettings) -> CIImage? {
        guard let filter = CIRAWFilter(imageURL: url) else {
            AGLogger.raw.warning("CIRAWFilter could not open \(url.lastPathComponent).")
            return nil
        }
        return apply(settings: settings, to: filter)
    }

    private func apply(settings: AGRAWDevelopmentSettings, to filter: CIRAWFilter) -> CIImage? {
        filter.exposure = Float(AGMath.clamp(settings.exposureEV, min: -4.0, max: 4.0))
        // Lower boostAmount yields flatter, more natural filmic highlights without synthetic HDR crunch
        filter.boostAmount = Float(AGMath.clamp(1.0 - settings.highlightRecoveryBoost, min: 0.0, max: 1.0))
        filter.boostShadowAmount = Float(AGMath.clamp(settings.shadowLift, min: 0.0, max: 1.0))
        filter.luminanceNoiseReductionAmount = Float(AGMath.clamp(settings.luminanceNoiseReduction, min: 0.0, max: 1.0))
        filter.colorNoiseReductionAmount = Float(AGMath.clamp(settings.colorNoiseReduction, min: 0.0, max: 1.0))
        filter.sharpnessAmount = Float(AGMath.clamp(settings.sharpness, min: 0.0, max: 1.0))
        filter.contrastAmount = Float(AGMath.lerp(-0.1, 0.15, t: settings.processingIntensity))
        filter.detailAmount = Float(AGMath.lerp(0.0, 0.35, t: settings.processingIntensity))
        filter.isLensCorrectionEnabled = settings.lensCorrectionEnabled
        filter.isDraftModeEnabled = false

        if let k = settings.temperatureKelvin {
            filter.neutralTemperature = Float(AGMath.clamp(k, min: 2000.0, max: 12000.0))
        }
        if let tint = settings.tint {
            filter.neutralTint = Float(AGMath.clamp(tint, min: -150.0, max: 150.0))
        }

        return filter.outputImage
    }

    /// Reads EXIF/DNG metadata from any image payload without decoding the full pixel raster.
    public static func inspectMetadata(data: Data) -> AGRAWMetadataSummary? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else {
            return nil
        }
        let w = (props[kCGImagePropertyPixelWidth as String] as? Int) ?? 0
        let h = (props[kCGImagePropertyPixelHeight as String] as? Int) ?? 0
        let uti = CGImageSourceGetType(source) as String? ?? ""
        let isDNG = uti.lowercased().contains("raw") || uti.lowercased().contains("dng") || props[kCGImagePropertyDNGDictionary as String] != nil
        let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any]
        let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        let isoArr = exif?[kCGImagePropertyExifISOSpeedRatings as String] as? [Double]
        let shutter = exif?[kCGImagePropertyExifExposureTime as String] as? Double
        let fNum = exif?[kCGImagePropertyExifFNumber as String] as? Double
        let focal = exif?[kCGImagePropertyExifFocalLenIn35mmFilm as String] as? Double
            ?? exif?[kCGImagePropertyExifFocalLength as String] as? Double

        return AGRAWMetadataSummary(
            width: w,
            height: h,
            isDNG: isDNG,
            iso: isoArr?.first,
            shutterSeconds: shutter,
            fNumber: fNum,
            focalLengthMM: focal,
            cameraModel: tiff?[kCGImagePropertyTIFFModel as String] as? String,
            make: tiff?[kCGImagePropertyTIFFMake as String] as? String
        )
    }
}
