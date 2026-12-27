import Foundation
import CoreImage
import Vision

/// GCam-style Action Pan effect: keeps the foreground subject razor-sharp using
/// Apple Vision person segmentation while applying directional motion blur to the background.
public final class IGActionPanEngine: @unchecked Sendable {
    private let renderer: AGMetalRenderer

    public init(renderer: AGMetalRenderer = AGMetalRenderer()) {
        self.renderer = renderer
    }

    public func apply(_ image: CIImage, strength: Double = 0.72, angleDegrees: Double = 0.0) -> CIImage {
        let clamped = AGMath.clamp(strength, min: 0.0, max: 1.0)
        guard clamped > 0.02 else { return image }

        let extent = image.extent
        guard let mask = personMask(for: image) else {
            return image
        }
        let rad = Float(angleDegrees * .pi / 180.0)

        // Prefer GPU Metal Action Pan kernel
        if let gpu = renderer.applyActionPanGPU(image, personMask: mask, strength: Float(clamped), angleRadians: rad) {
            return gpu.cropped(to: extent)
        }

        // Core Image fallback (CIMotionBlur + CIBlendWithMask)
        guard let blur = CIFilter(name: "CIMotionBlur") else { return image }
        blur.setValue(image.clampedToExtent(), forKey: kCIInputImageKey)
        blur.setValue(10.0 + clamped * 36.0, forKey: kCIInputRadiusKey)
        blur.setValue(angleDegrees * .pi / 180.0, forKey: kCIInputAngleKey)
        guard let bg = blur.outputImage?.cropped(to: extent),
              let blend = CIFilter(name: "CIBlendWithMask") else { return image }
        blend.setValue(image, forKey: kCIInputImageKey)
        blend.setValue(bg, forKey: kCIInputBackgroundImageKey)
        blend.setValue(mask, forKey: kCIInputMaskImageKey)
        return blend.outputImage?.cropped(to: extent) ?? image
    }

    private func personMask(for image: CIImage) -> CIImage? {
        guard let cg = renderer.renderToCGImage(image) else { return nil }
        let req = VNGeneratePersonSegmentationRequest()
        req.qualityLevel = .balanced
        req.outputPixelFormat = kCVPixelFormatType_OneComponent8
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do {
            try handler.perform([req])
            guard let pb = req.results?.first?.pixelBuffer else { return nil }
            let rawMask = CIImage(cvPixelBuffer: pb)
            let sx = image.extent.width / max(rawMask.extent.width, 1)
            let sy = image.extent.height / max(rawMask.extent.height, 1)
            return rawMask.transformed(by: CGAffineTransform(scaleX: sx, y: sy)).cropped(to: image.extent)
        } catch {
            return nil
        }
    }
}
