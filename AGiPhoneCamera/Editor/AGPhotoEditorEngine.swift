import Foundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

public struct AGCropGeometry: Codable, Equatable, Sendable {
    public var straightenDegrees: Double = 0.0   // -45...45
    public var horizontalPerspective: Double = 0.0 // -1...1
    public var verticalPerspective: Double = 0.0   // -1...1
    public var aspectRatio: AGAspectRatio? = nil

    public init() {}
}

public enum AGExportFormat: String, CaseIterable, Identifiable, Sendable {
    case heif = "HEIF"
    case jpeg = "JPEG"
    case tiff = "TIFF"
    case png = "PNG"

    public var id: String { rawValue }
    public var utType: UTType {
        switch self {
        case .heif: return .heic
        case .jpeg: return .jpeg
        case .tiff: return .tiff
        case .png: return .png
        }
    }
}

/// Non-destructive Photo Editor Engine applying the full AG pipeline + crop + perspective correction
/// while ALWAYS preserving the untouched original capture file.
public final class AGPhotoEditorEngine: @unchecked Sendable {
    private let pipeline: AGImagePipeline
    private let renderer: AGMetalRenderer

    public init(pipeline: AGImagePipeline = AGImagePipeline(), renderer: AGMetalRenderer = AGMetalRenderer()) {
        self.pipeline = pipeline
        self.renderer = renderer
    }

    public func renderEdited(
        originalImage: CIImage,
        configuration: AGRenderConfiguration,
        geometry: AGCropGeometry = AGCropGeometry(),
        skinMask: CIImage? = nil,
        depthMap: CIImage? = nil
    ) -> CIImage {
        var image = originalImage

        // Apply straighten & keystone perspective correction before aspect crop
        if abs(geometry.straightenDegrees) > 0.05 {
            if let straighten = CIFilter(name: "CIStraightenFilter") {
                straighten.setValue(image, forKey: kCIInputImageKey)
                straighten.setValue(geometry.straightenDegrees * .pi / 180.0, forKey: kCIInputAngleKey)
                if let out = straighten.outputImage { image = out }
            }
        }

        if abs(geometry.horizontalPerspective) > 0.01 || abs(geometry.verticalPerspective) > 0.01 {
            let ext = image.extent
            let dx = ext.width * CGFloat(geometry.horizontalPerspective * 0.12)
            let dy = ext.height * CGFloat(geometry.verticalPerspective * 0.12)
            if let persp = CIFilter(name: "CIPerspectiveCorrection") {
                persp.setValue(image, forKey: kCIInputImageKey)
                persp.setValue(CIVector(x: ext.minX + max(0, dx), y: ext.maxY - max(0, dy)), forKey: "inputTopLeft")
                persp.setValue(CIVector(x: ext.maxX - max(0, dx), y: ext.maxY + min(0, dy)), forKey: "inputTopRight")
                persp.setValue(CIVector(x: ext.minX - min(0, dx), y: ext.minY + max(0, dy)), forKey: "inputBottomLeft")
                persp.setValue(CIVector(x: ext.maxX + min(0, dx), y: ext.minY - min(0, dy)), forKey: "inputBottomRight")
                if let out = persp.outputImage { image = out }
            }
        }

        var cfg = configuration
        if let aspect = geometry.aspectRatio {
            cfg.cropAspectRatio = aspect
        }

        return pipeline.process(
            image,
            configuration: cfg,
            skinMask: skinMask,
            depthMap: depthMap,
            isFinalCapture: true
        )
    }

    public func exportData(
        originalImage: CIImage,
        configuration: AGRenderConfiguration,
        geometry: AGCropGeometry,
        format: AGExportFormat,
        quality: Double = 0.96,
        unlockStyles3: Bool = true
    ) -> Data? {
        let rendered = renderEdited(originalImage: originalImage, configuration: configuration, geometry: geometry)
        if format == .heif && unlockStyles3 {
            if let patched = try? IGStyles3Bridge().unlockStyles3FromImage(rendered, renderer: renderer, detectPeople: true) {
                return patched.data
            }
        }
        guard let cg = renderer.renderToCGImage(rendered) else { return nil }
        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutable, format.utType.identifier as CFString, 1, nil) else {
            return nil
        }
        var props: [String: Any] = [:]
        if format == .jpeg || format == .heif {
            props[kCGImageDestinationLossyCompressionQuality as String] = AGMath.clamp(quality, min: 0.4, max: 1.0)
        }
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutable as Data
    }
}
