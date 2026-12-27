import Foundation
import CoreImage

/// Honest optional 24MP upscaler for sensors whose native `AVCapturePhotoOutput` ceiling is below 24MP
/// (for example, when Apple caps front Center Stage output at 18MP on iPhone 17 Pro Max).
/// Always reports whether the output was natively captured or software-upscaled.
public struct IGSuperResResult: Sendable {
    public let image: CIImage
    public let wasUpscaled: Bool
    public let sourceMegapixels: Double
    public let outputMegapixels: Double
    public let label: String
}

public enum IGSuperResEngine {
    public static let target24MPPixels: Double = 24_000_000.0

    public static func upscaleTo24MPIfNeeded(_ image: CIImage) -> IGSuperResResult {
        let ext = image.extent
        let srcPixels = Double(ext.width * ext.height)
        let srcMP = srcPixels / 1_000_000.0
        guard srcPixels > 0, srcPixels < 23_500_000.0 else {
            return IGSuperResResult(
                image: image,
                wasUpscaled: false,
                sourceMegapixels: srcMP,
                outputMegapixels: srcMP,
                label: String(format: "Native %.0fMP", srcMP.rounded())
            )
        }

        let scale = sqrt(target24MPPixels / srcPixels)
        var out = image
        if let lanczos = CIFilter(name: "CILanczosScaleTransform") {
            lanczos.setValue(image, forKey: kCIInputImageKey)
            lanczos.setValue(scale, forKey: kCIInputScaleKey)
            lanczos.setValue(1.0, forKey: kCIInputAspectRatioKey)
            if let scaled = lanczos.outputImage { out = scaled }
        } else {
            out = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }

        // Restrained edge-aware micro-detail recovery (avoids oversharpened halos)
        if let sharp = CIFilter(name: "CIUnsharpMask") {
            sharp.setValue(out, forKey: kCIInputImageKey)
            sharp.setValue(1.1, forKey: kCIInputRadiusKey)
            sharp.setValue(0.28, forKey: kCIInputIntensityKey)
            if let s = sharp.outputImage { out = s }
        }

        let outMP = Double(out.extent.width * out.extent.height) / 1_000_000.0
        return IGSuperResResult(
            image: out,
            wasUpscaled: true,
            sourceMegapixels: srcMP,
            outputMegapixels: outMP,
            label: String(format: "24MP Upscaled (from %.0fMP)", srcMP.rounded())
        )
    }
}
