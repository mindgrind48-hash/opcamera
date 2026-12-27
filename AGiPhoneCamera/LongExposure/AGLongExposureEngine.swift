import Foundation
import CoreImage
import Vision

public struct AGLongExposureProgress: Sendable {
    public let framesAccumulated: Int
    public let elapsedSeconds: Double
    public let targetSeconds: Double
    public let previewImage: CIImage
}

/// Computational Long Exposure Engine (Spectre / Reeflex inspired):
/// Uses multi-frame Vision registration + temporal accumulation instead of falsely claiming
/// an open mechanical shutter longer than hardware `maxExposureDuration`.
public final class AGLongExposureEngine: @unchecked Sendable {
    private let renderer: AGMetalRenderer

    public init(renderer: AGMetalRenderer = AGMetalRenderer()) {
        self.renderer = renderer
    }

    /// Accumulates an array of RGBA8 frames deterministically using the chosen mode:
    /// - `.waterSmoothing`, `.cloudMotion`, `.movingObjectBlur` -> Temporal mean
    /// - `.lightTrails`, `.nightTraffic` -> Luminance maximum (light trails)
    /// - `.crowdRemoval` -> True per-pixel median across frames (erases transient moving objects!)
    public static func accumulateRGBA8(
        frames: [[UInt8]],
        width: Int,
        height: Int,
        mode: AGLongExposureMode
    ) -> [UInt8] {
        guard let first = frames.first else { return [] }
        if frames.count == 1 { return first }
        let pixelCount = width * height
        var out = [UInt8](repeating: 255, count: pixelCount * 4)

        switch mode {
        case .lightTrails, .nightTraffic:
            for p in 0..<pixelCount {
                let off = p * 4
                var bestLuma = -1.0
                var bestR: UInt8 = 0, bestG: UInt8 = 0, bestB: UInt8 = 0
                for frame in frames {
                    let r = Double(frame[off])
                    let g = Double(frame[off + 1])
                    let b = Double(frame[off + 2])
                    let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    if lum > bestLuma {
                        bestLuma = lum
                        bestR = frame[off]
                        bestG = frame[off + 1]
                        bestB = frame[off + 2]
                    }
                }
                out[off] = bestR
                out[off + 1] = bestG
                out[off + 2] = bestB
            }

        case .crowdRemoval:
            // Per-pixel median across frames cleanly removes moving people/cars
            let n = frames.count
            var rs = [UInt8](repeating: 0, count: n)
            var gs = [UInt8](repeating: 0, count: n)
            var bs = [UInt8](repeating: 0, count: n)
            let mid = n / 2
            for p in 0..<pixelCount {
                let off = p * 4
                for i in 0..<n {
                    rs[i] = frames[i][off]
                    gs[i] = frames[i][off + 1]
                    bs[i] = frames[i][off + 2]
                }
                rs.sort()
                gs.sort()
                bs.sort()
                out[off] = rs[mid]
                out[off + 1] = gs[mid]
                out[off + 2] = bs[mid]
            }

        case .waterSmoothing, .cloudMotion, .movingObjectBlur:
            let inv = 1.0 / Double(frames.count)
            for p in 0..<pixelCount {
                let off = p * 4
                var sr = 0.0, sg = 0.0, sb = 0.0
                for frame in frames {
                    sr += Double(frame[off])
                    sg += Double(frame[off + 1])
                    sb += Double(frame[off + 2])
                }
                out[off]     = UInt8(AGMath.clamp((sr * inv).rounded(), min: 0, max: 255))
                out[off + 1] = UInt8(AGMath.clamp((sg * inv).rounded(), min: 0, max: 255))
                out[off + 2] = UInt8(AGMath.clamp((sb * inv).rounded(), min: 0, max: 255))
            }
        }
        return out
    }

    public func stackFrames(_ images: [CIImage], mode: AGLongExposureMode, alignFrames: Bool = true) -> CIImage? {
        guard let ref = images.first else { return nil }
        if images.count == 1 { return ref }
        let bounds = ref.extent.integral
        let w = Int(bounds.width)
        let h = Int(bounds.height)
        guard w > 0, h > 0 else { return nil }

        let refCG = alignFrames ? renderer.renderToCGImage(ref, extent: bounds) : nil
        var buffers: [[UInt8]] = []
        buffers.reserveCapacity(images.count)

        for (idx, img) in images.enumerated() {
            var aligned = img.cropped(to: bounds)
            if idx > 0, alignFrames, let rCG = refCG, let fCG = renderer.renderToCGImage(img, extent: bounds) {
                let req = VNTranslationalImageRegistrationRequest(targetedCGImage: fCG)
                let handler = VNImageRequestHandler(cgImage: rCG, options: [:])
                if (try? handler.perform([req])) != nil,
                   let obs = req.results?.first as? VNImageTranslationAlignmentObservation {
                    let t = obs.alignmentTransform
                    if abs(t.tx) < bounds.width * 0.15 && abs(t.ty) < bounds.height * 0.15 {
                        aligned = img.transformed(by: t).cropped(to: bounds)
                    }
                }
            }
            if let rendered = renderer.renderToRGBA8(aligned, extent: bounds) {
                buffers.append(rendered.bytes)
            }
        }

        guard !buffers.isEmpty else { return ref }
        let resultBytes = Self.accumulateRGBA8(frames: buffers, width: w, height: h, mode: mode)
        guard let provider = CGDataProvider(data: Data(resultBytes) as CFData),
              let cg = CGImage(
                  width: w,
                  height: h,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: w * 4,
                  space: renderer.colourSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ) else {
            return ref
        }
        return CIImage(cgImage: cg)
    }
}
