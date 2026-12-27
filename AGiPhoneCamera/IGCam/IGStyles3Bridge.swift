import Foundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

public enum IGStyles3Eligibility: String, Sendable {
    case canPort = "Can Unlock Styles 3"
    case canAddTexture = "Can Add Texture & Grain"
    case alreadyHasStyles3 = "Already Has Styles 3"
    case unsupported = "Needs HEIC Conversion"
}

public struct IGStyles3BridgeResult: Sendable {
    public let data: Data
    public let modeLabel: String
    public let textureSummary: String
    public let warnings: [String]
}

/// Bridge to `Vendor/StylePortCore` (from nathanatgit/Shalielie, licensed under MITNC-1.0).
/// Packages HEIC photos (including iPhone 17 Pro Max captures & converted RAW/ProRAW images)
/// with the ISO-BMFF `texture_styles` item graph so iOS 27's native Photos app unlocks
/// Photographic Styles 3 controls (Soft Skin, Glow, Film, Grain).
///
/// Always keeps the user's untouched original separately in `AGPhotoLibraryEngine`.
public final class IGStyles3Bridge: @unchecked Sendable {
    private let porter = StylePorter()

    public init() {}

    public func eligibility(of data: Data, allowSDR: Bool = true) -> IGStyles3Eligibility {
        switch StylePorter.eligibility(of: data, allowSDR: allowSDR) {
        case .port: return .canPort
        case .addTexture: return .canAddTexture
        case .alreadyStyled: return .alreadyHasStyles3
        case .unsupported: return .unsupported
        }
    }

    /// Patches an existing iPhone HEIC photo so iOS 27 Photos unlocks Styles 3 Texture & Grain.
    public func unlockStyles3(
        heicData: Data,
        analyzePhoto: Bool = true,
        detectPeople: Bool = true,
        allowSDR: Bool = true
    ) throws -> IGStyles3BridgeResult {
        // iPhone 18 / already-updated HEICs can already contain the complete
        // Styles 3 + Texture/Grain graph. Treat that as success, not a second
        // patch attempt (StylePorter correctly refuses duplicate Texture data).
        if eligibility(of: heicData, allowSDR: allowSDR) == .alreadyHasStyles3 {
            return IGStyles3BridgeResult(
                data: heicData,
                modeLabel: "already-styled",
                textureSummary: "Styles 3 and Texture/Grain already present",
                warnings: []
            )
        }

        let options = StylePortOptions(
            analyzePhoto: analyzePhoto,
            texture: true,
            livePhoto: false,
            sdr: allowSDR,
            converted: false,
            detectPeople: detectPeople
        )
        let result = try porter.patch(heicData, options: options)
        return IGStyles3BridgeResult(
            data: result.data,
            modeLabel: result.report.mode.rawValue,
            textureSummary: result.report.texture,
            warnings: result.report.warnings
        )
    }

    /// Converts a developed RAW/ProRAW `CIImage` into an SDR HEIC with embedded thumbnail and
    /// patches it via `StylePorter` (`converted: true`) so iOS 27 Photos unlocks Styles 3 controls.
    public func unlockStyles3FromImage(
        _ image: CIImage,
        renderer: AGMetalRenderer,
        metadata: [String: Any] = [:],
        detectPeople: Bool = true
    ) throws -> IGStyles3BridgeResult {
        guard let cg = renderer.renderToCGImage(image) else {
            throw AGCaptureError.encodingFailed
        }
        let heicData = try encodeHEICWithThumbnail(cgImage: cg, metadata: metadata)
        let options = StylePortOptions(
            analyzePhoto: true,
            texture: true,
            livePhoto: false,
            sdr: true,
            converted: true,
            detectPeople: detectPeople
        )
        let result = try porter.patch(heicData, options: options)
        return IGStyles3BridgeResult(
            data: result.data,
            modeLabel: result.report.mode.rawValue,
            textureSummary: result.report.texture,
            warnings: result.report.warnings
        )
    }

    private func encodeHEICWithThumbnail(cgImage: CGImage, metadata: [String: Any]) throws -> Data {
        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutable,
            UTType.heic.identifier as CFString,
            1,
            nil
        ) else {
            throw AGCaptureError.encodingFailed
        }
        var props = metadata
        props[kCGImagePropertyOrientation as String] = 1
        var tiffProperties = (props[kCGImagePropertyTIFFDictionary as String] as? [String: Any]) ?? [:]
        tiffProperties[kCGImagePropertyTIFFOrientation as String] = 1
        props[kCGImagePropertyTIFFDictionary as String] = tiffProperties
        props[kCGImageDestinationLossyCompressionQuality as String] = 0.94
        props[kCGImageDestinationEmbedThumbnail as String] = true
        props[kCGImageDestinationOptimizeColorForSharing as String] = true
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw AGCaptureError.encodingFailed
        }
        return mutable as Data
    }
}
