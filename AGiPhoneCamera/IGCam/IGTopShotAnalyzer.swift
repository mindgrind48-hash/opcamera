import Foundation
import CoreImage
import Vision

public struct IGTopShotScore: Identifiable, Sendable {
    public let id: Int
    public let sharpnessScore: Double      // Normalized Laplacian-like edge energy
    public let faceQualityScore: Double    // 0...1 from Vision face capture quality (0.5 if no face)
    public let faceCount: Int
    public let totalScore: Double
}

/// GCam-style Top Shot best-frame recommender.
/// Analyzes a short burst of captured frames using Apple Vision face-capture quality
/// and luminance edge sharpness to recommend the cleanest frame.
public final class IGTopShotAnalyzer: @unchecked Sendable {
    public init() {}

    public func rankFrames(_ frames: [CIImage], renderer: AGMetalRenderer) -> [IGTopShotScore] {
        guard !frames.isEmpty else { return [] }
        var rawSharpness: [Double] = []
        var faceQualities: [(quality: Double, count: Int)] = []

        for frame in frames {
            let scaled = downscale(frame, maxEdge: 320)
            if let buf = renderer.renderToRGBA8(scaled) {
                rawSharpness.append(Self.computeSharpness(bytes: buf.bytes, width: buf.width, height: buf.height))
            } else {
                rawSharpness.append(0)
            }

            if let cg = renderer.renderToCGImage(scaled) {
                faceQualities.append(Self.evaluateFaceQuality(cgImage: cg))
            } else {
                faceQualities.append((0.5, 0))
            }
        }

        let maxSharp = max(rawSharpness.max() ?? 1.0, 1e-5)
        return frames.indices.map { idx in
            let sNorm = AGMath.clamp(rawSharpness[idx] / maxSharp, min: 0.0, max: 1.0)
            let fq = faceQualities[idx]
            let hasFaces = fq.count > 0
            // Weight face capture quality heavily on portraits, sharpness on landscapes
            let total = hasFaces ? (fq.quality * 0.65 + sNorm * 0.35) : sNorm
            return IGTopShotScore(
                id: idx,
                sharpnessScore: sNorm,
                faceQualityScore: fq.quality,
                faceCount: fq.count,
                totalScore: total
            )
        }
        .sorted { $0.totalScore > $1.totalScore }
    }

    public static func computeSharpness(bytes: [UInt8], width: Int, height: Int) -> Double {
        guard width >= 3, height >= 3 else { return 0 }
        var sum = 0.0
        var count = 0
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let c = luma(bytes, x, y, width)
                let l = luma(bytes, x - 1, y, width)
                let r = luma(bytes, x + 1, y, width)
                let u = luma(bytes, x, y - 1, width)
                let d = luma(bytes, x, y + 1, width)
                let lap = abs(4.0 * c - l - r - u - d)
                sum += lap * lap
                count += 1
            }
        }
        return count > 0 ? sum / Double(count) : 0.0
    }

    private static func luma(_ bytes: [UInt8], _ x: Int, _ y: Int, _ width: Int) -> Double {
        let off = (y * width + x) * 4
        return 0.2126 * Double(bytes[off]) + 0.7152 * Double(bytes[off + 1]) + 0.0722 * Double(bytes[off + 2])
    }

    private static func evaluateFaceQuality(cgImage: CGImage) -> (Double, Int) {
        let req = VNDetectFaceCaptureQualityRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([req])
            guard let results = req.results, !results.isEmpty else {
                return (0.5, 0)
            }
            let avg = results.compactMap { $0.faceCaptureQuality }.map(Double.init)
            let mean = avg.isEmpty ? 0.5 : (avg.reduce(0, +) / Double(avg.count))
            return (AGMath.clamp(mean, min: 0.0, max: 1.0), results.count)
        } catch {
            return (0.5, 0)
        }
    }

    private func downscale(_ image: CIImage, maxEdge: CGFloat) -> CIImage {
        let ext = image.extent
        let m = max(ext.width, ext.height)
        guard m > maxEdge, m > 0 else { return image }
        let s = maxEdge / m
        return image.transformed(by: CGAffineTransform(scaleX: s, y: s))
    }
}
