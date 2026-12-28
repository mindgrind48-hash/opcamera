import Foundation
import Vision
import CoreImage
import CoreGraphics

public struct AGDetectedFaceRegions: @unchecked Sendable {
    public let imageSize: CGSize
    public let faceBounds: [CGRect]      // Pixel coordinates (bottom-left Core Image origin)
    public let protectedPolygons: [[CGPoint]] // Eyes, eyebrows, lips, inner mouth, pupils (never smoothed!)
    public let skinMask: CIImage?        // Soft grayscale mask where white = editable skin, black = protected/background
    public let personMask: CIImage?      // Optional person segmentation mask
}

/// On-device Vision face landmark, person segmentation, and semantic skin-mask engine.
/// Protects eyes, eyebrows, eyelashes, lips, nostrils, hair, and facial boundaries from skin smoothing.
public final class AGSkinSegmentationEngine: @unchecked Sendable {
    public init() {}

    /// Builds a face-aware skin mask combining:
    /// 1) `VNDetectFaceLandmarksRequest` (oval include + eyes/brows/lips/nose-tip exclude),
    /// 2) optional semantic `.skin` matte from `AVCapturePhoto`,
    /// 3) optional `VNGeneratePersonSegmentationRequest`,
    /// 4) YCbCr skin-tone probability weighting so hair/background/eyelashes remain crisp.
    public func buildSkinRegions(
        for cgImage: CGImage,
        semanticSkinMatte: CIImage? = nil,
        includePersonSegmentation: Bool = false,
        renderer: AGMetalRenderer? = nil
    ) -> AGDetectedFaceRegions {
        let size = CGSize(width: cgImage.width, height: cgImage.height)
        var faceRects: [CGRect] = []
        var protected: [[CGPoint]] = []
        var faceOvals: [[CGPoint]] = []

        let landmarkReq = VNDetectFaceLandmarksRequest()
        var requests: [VNRequest] = [landmarkReq]
        var localPersonReq: VNGeneratePersonSegmentationRequest? = nil
        if includePersonSegmentation {
            let req = VNGeneratePersonSegmentationRequest()
            req.qualityLevel = .balanced
            req.outputPixelFormat = kCVPixelFormatType_OneComponent8
            localPersonReq = req
            requests.append(req)
        }

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform(requests)
        } catch {
            AGLogger.vision.warning("Vision face analysis skipped: \(error.localizedDescription)")
        }

        if let faces = landmarkReq.results {
            for face in faces {
                let bb = face.boundingBox
                let rect = CGRect(
                    x: bb.origin.x * size.width,
                    y: bb.origin.y * size.height,
                    width: bb.size.width * size.width,
                    height: bb.size.height * size.height
                )
                faceRects.append(rect)

                guard let lm = face.landmarks else {
                    faceOvals.append(Self.ellipsePoints(in: rect, insetX: 0.08, insetY: 0.05))
                    continue
                }

                // Include face oval inside bounding box
                if let contour = lm.faceContour {
                    var pts = Self.convertNormalized(contour.normalizedPoints, in: rect)
                    // Close top of forehead slightly above eyebrows
                    if let first = pts.first, let last = pts.last {
                        let foreheadY = min(size.height, max(first.y, last.y) + rect.height * 0.24)
                        pts.append(CGPoint(x: rect.midX, y: foreheadY))
                    }
                    faceOvals.append(pts)
                } else {
                    faceOvals.append(Self.ellipsePoints(in: rect, insetX: 0.08, insetY: 0.05))
                }

                // Strictly PROTECT eyes, eyebrows, eyelashes, lips, inner mouth
                let excludedRegions: [VNFaceLandmarkRegion2D?] = [
                    lm.leftEye, lm.rightEye,
                    lm.leftEyebrow, lm.rightEyebrow,
                    lm.outerLips, lm.innerLips,
                    lm.leftPupil, lm.rightPupil
                ]
                for region in excludedRegions {
                    if let region {
                        protected.append(Self.convertNormalized(region.normalizedPoints, in: rect))
                    }
                }
            }
        }

        var personMask: CIImage?
        if let localPersonReq, let obs = localPersonReq.results?.first {
            let pMask = CIImage(cvPixelBuffer: obs.pixelBuffer)
            let sx = size.width / max(pMask.extent.width, 1)
            let sy = size.height / max(pMask.extent.height, 1)
            personMask = pMask.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        }

        // Priority 1: Hardware semantic skin matte (highest quality, includes neck/arms/ears!)
        let baseMask: CIImage?
        if let matte = semanticSkinMatte {
            let sx = size.width / max(matte.extent.width, 1)
            let sy = size.height / max(matte.extent.height, 1)
            let scaled = matte.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            baseMask = subtractProtectedPolygons(from: scaled, protected: protected, size: size)
        } else if !faceOvals.isEmpty {
            baseMask = renderFaceMask(includeOvals: faceOvals, excludePolygons: protected, size: size)
        } else {
            // Fallback: YCbCr skin-tone probability map when no face bounding box is detected.
            // Never instantiate a brand-new AGMetalRenderer per frame (massive GPU/memory leak!).
            if let renderer {
                baseMask = Self.buildChromaSkinProbabilityMask(from: CIImage(cgImage: cgImage), renderer: renderer)
            } else {
                baseMask = nil
            }
        }

        return AGDetectedFaceRegions(
            imageSize: size,
            faceBounds: faceRects,
            protectedPolygons: protected,
            skinMask: baseMask,
            personMask: personMask
        )
    }

    /// Generates a deterministic grayscale skin-probability mask directly from RGB pixel values.
    /// IMPORTANT: Pass a shared `renderer` in hot paths; defaults to a lightweight static fallback context
    /// so we NEVER allocate a new `MTLDevice`/`CIContext` per frame!
    private static let fallbackCIContext = CIContext(options: [.cacheIntermediates: false])

    public static func buildChromaSkinProbabilityMask(from input: CIImage, renderer: AGMetalRenderer? = nil) -> CIImage? {
        let bounds = input.extent.integral
        let w = Int(bounds.width)
        let h = Int(bounds.height)
        guard w > 0, h > 0 else { return nil }

        let bytes: [UInt8]
        if let renderer, let rendered = renderer.renderToRGBA8(input, extent: bounds) {
            bytes = rendered.bytes
        } else {
            var buf = [UInt8](repeating: 0, count: w * h * 4)
            let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            buf.withUnsafeMutableBytes { ptr in
                guard let base = ptr.baseAddress else { return }
                fallbackCIContext.render(input, toBitmap: base, rowBytes: w * 4, bounds: bounds, format: .RGBA8, colorSpace: cs)
            }
            bytes = buf
        }

        var mask = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let off = i * 4
            let r = Double(bytes[off]) / 255.0
            let g = Double(bytes[off + 1]) / 255.0
            let b = Double(bytes[off + 2]) / 255.0
            let p = AGMath.skinToneProbability(r: r, g: g, b: b)
            mask[i] = UInt8(AGMath.clamp((p * 255.0).rounded(), min: 0, max: 255))
        }
        guard let provider = CGDataProvider(data: Data(mask) as CFData),
              let cgMask = CGImage(
                  width: w,
                  height: h,
                  bitsPerComponent: 8,
                  bitsPerPixel: 8,
                  bytesPerRow: w,
                  space: CGColorSpaceCreateDeviceGray(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ) else {
            return nil
        }
        return CIImage(cgImage: cgMask)
    }

    /// Draws soft white skin mask over face ovals and punches feathered black cutouts over eyes/brows/lips.
    public func renderFaceMask(includeOvals: [[CGPoint]], excludePolygons: [[CGPoint]], size: CGSize) -> CIImage? {
        let w = max(1, Int(size.width))
        let h = max(1, Int(size.height))
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }

        ctx.setFillColor(gray: 0.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        ctx.setFillColor(gray: 1.0, alpha: 1.0)
        for poly in includeOvals where poly.count >= 3 {
            ctx.beginPath()
            ctx.move(to: poly[0])
            for pt in poly.dropFirst() { ctx.addLine(to: pt) }
            ctx.closePath()
            ctx.fillPath()
        }

        // Punch out protected landmarks with slight dilation to protect lashes & lip borders
        ctx.setFillColor(gray: 0.0, alpha: 1.0)
        ctx.setStrokeColor(gray: 0.0, alpha: 1.0)
        ctx.setLineWidth(max(4.0, CGFloat(min(w, h)) * 0.012))
        ctx.setLineJoin(.round)
        for poly in excludePolygons where poly.count >= 3 {
            ctx.beginPath()
            ctx.move(to: poly[0])
            for pt in poly.dropFirst() { ctx.addLine(to: pt) }
            ctx.closePath()
            ctx.drawPath(using: .fillStroke)
        }

        guard let cg = ctx.makeImage() else { return nil }
        let maskCI = CIImage(cgImage: cg)
        // Soften boundary transition so smoothing never shows hard mask seams
        let blurRadius = max(2.0, min(14.0, Double(min(w, h)) * 0.008))
        if let blur = CIFilter(name: "CIGaussianBlur") {
            blur.setValue(maskCI.clampedToExtent(), forKey: kCIInputImageKey)
            blur.setValue(blurRadius, forKey: kCIInputRadiusKey)
            return blur.outputImage?.cropped(to: CGRect(origin: .zero, size: size)) ?? maskCI
        }
        return maskCI
    }

    private func subtractProtectedPolygons(from base: CIImage, protected: [[CGPoint]], size: CGSize) -> CIImage {
        guard !protected.isEmpty,
              let punch = renderFaceMask(includeOvals: [[
                CGPoint(x: 0, y: 0),
                CGPoint(x: size.width, y: 0),
                CGPoint(x: size.width, y: size.height),
                CGPoint(x: 0, y: size.height)
              ]], excludePolygons: protected, size: size),
              let mult = CIFilter(name: "CIMultiplyCompositing") else {
            return base
        }
        mult.setValue(punch, forKey: kCIInputImageKey)
        mult.setValue(base, forKey: kCIInputBackgroundImageKey)
        return mult.outputImage?.cropped(to: CGRect(origin: .zero, size: size)) ?? base
    }

    private static func convertNormalized(_ pts: [CGPoint], in rect: CGRect) -> [CGPoint] {
        pts.map { CGPoint(x: rect.origin.x + $0.x * rect.size.width, y: rect.origin.y + $0.y * rect.size.height) }
    }

    private static func ellipsePoints(in rect: CGRect, insetX: CGFloat, insetY: CGFloat) -> [CGPoint] {
        let rx = rect.width * (0.5 - insetX)
        let ry = rect.height * (0.5 - insetY)
        return (0..<24).map { i in
            let a = Double(i) / 24.0 * 2.0 * .pi
            return CGPoint(x: rect.midX + rx * CGFloat(cos(a)), y: rect.midY + ry * CGFloat(sin(a)))
        }
    }
}
