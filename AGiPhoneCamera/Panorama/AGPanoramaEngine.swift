import Foundation
import CoreImage
import Vision

public struct AGPanoramaResult: Sendable {
    public let image: CIImage
    public let frameCount: Int
    public let width: Int
    public let height: Int
}

public struct AGFocusStackMemoryPlan: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let sourceByteBudget: Int
    public let projectedSourceByteCount: Int
    public let didDownscale: Bool
}

public struct AGFocusStackResult: Sendable {
    public let image: CIImage
    public let sourceFrameCount: Int
    public let outputWidth: Int
    public let outputHeight: Int
    public let wasDownscaledForMemoryBudget: Bool
}

/// Panorama Stitching & Focus Stacking Engine.
/// Never silently presents a single image as stitched or focus-stacked.
public final class AGPanoramaEngine: @unchecked Sendable {
    private let renderer: AGMetalRenderer

    // Working-buffer byte limits for source RGBA frames + final RGBA8 output.
    // Source frames are released immediately before CGImage creation, and the output uses
    // zero-copy NSData(bytesNoCopy:freeWhenDone:) -> CGDataProvider(data:) to avoid a duplicate
    // output-sized copy. Note: row-wise accumulators add ~canvasWidth * 16 bytes (~256 KB max);
    // Vision registration & Core Graphics decoding add separate transient memory on top.
    private static let maxCanvasPixels = 24_000_000
    private static let maxCanvasDimension = 16_384
    private static let maxSourceBytes = 160 * 1024 * 1024
    private static let maxOutputBytes = 96 * 1024 * 1024
    private static let maxCombinedImageBytes = 256 * 1024 * 1024
    private static let maxFrameEdge: CGFloat = 2400.0
    private static let maxFocusStackSourceBytes = 128 * 1024 * 1024

    public init(renderer: AGMetalRenderer = AGMetalRenderer()) {
        self.renderer = renderer
    }

    /// Stitches horizontally overlapping frames using Vision translation registration,
    /// overlap luminance exposure-gain equalization, and linear triangular feathering.
    /// Automatically scales frames & offsets if the projected canvas exceeds 24 MP / 16,384 px
    /// so valid 11–12 frame panoramas still stitch safely instead of failing.
    public func stitchPanorama(_ frames: [CIImage]) -> AGPanoramaResult? {
        guard frames.count >= 2 else {
            AGLogger.studio.warning("Panorama requires at least 2 overlapping frames.")
            return nil
        }

        let rawExtent = frames[0].extent.integral
        guard rawExtent.width > 0, rawExtent.height > 0 else { return nil }
        let frameScale = min(1.0, Self.maxFrameEdge / max(rawExtent.width, rawExtent.height))
        let workingFrames: [CIImage] = frameScale < 1.0
            ? frames.map { $0.transformed(by: CGAffineTransform(scaleX: frameScale, y: frameScale)) }
            : frames

        let baseExtent = workingFrames[0].extent.integral
        let frameHeight = Int(baseExtent.height)
        let frameWidth = Int(baseExtent.width)
        guard frameWidth > 0, frameHeight > 0 else { return nil }
        let (basePixelCount, basePixelOverflow) = frameWidth.multipliedReportingOverflow(by: frameHeight)
        guard !basePixelOverflow else { return nil }
        let (baseRGBAByteCount, baseByteOverflow) = basePixelCount.multipliedReportingOverflow(by: 4)
        guard !baseByteOverflow, baseRGBAByteCount <= Self.maxSourceBytes else {
            AGLogger.studio.warning("Panorama cancelled: one source frame exceeds the safe buffer budget.")
            return nil
        }

        var offsets: [CGPoint] = [.zero]
        var renderedFrames: [(bytes: [UInt8], width: Int, height: Int)] = []
        guard let firstBuffer = renderer.renderToRGBA8(workingFrames[0], extent: baseExtent),
              Self.isValidRGBAFrame(firstBuffer),
              firstBuffer.bytes.count <= Self.maxSourceBytes else { return nil }
        renderedFrames.append(firstBuffer)
        var sourceByteCount = firstBuffer.bytes.count

        var cumulativeX: CGFloat = 0
        var cumulativeY: CGFloat = 0
        var prevOffset: CGPoint = .zero
        var gains: [Float] = [1.0]
        var prevFrameBuf = firstBuffer
        var prevFrameIndex = 0

        for index in 1..<workingFrames.count {
            guard let previousCG = renderer.renderToCGImage(workingFrames[prevFrameIndex], extent: baseExtent),
                  let currentCG = renderer.renderToCGImage(workingFrames[index], extent: baseExtent),
                  let currentBuffer = renderer.renderToRGBA8(workingFrames[index], extent: baseExtent),
                  Self.isValidRGBAFrame(currentBuffer) else {
                continue
            }

            let (newSourceByteCount, sourceOverflow) = sourceByteCount.addingReportingOverflow(currentBuffer.bytes.count)
            guard !sourceOverflow, newSourceByteCount <= Self.maxSourceBytes else {
                AGLogger.studio.warning("Panorama source budget reached at \(renderedFrames.count) frames; stitching captured subset.")
                break
            }

            var dx = CGFloat(frameWidth) * 0.5
            var dy: CGFloat = 0
            let request = VNTranslationalImageRegistrationRequest(targetedCGImage: currentCG)
            let handler = VNImageRequestHandler(cgImage: previousCG, options: [:])
            if (try? handler.perform([request])) != nil,
               let observation = request.results?.first as? VNImageTranslationAlignmentObservation {
                let shiftX = -observation.alignmentTransform.tx
                if abs(shiftX) > CGFloat(frameWidth) * 0.05,
                   abs(shiftX) < CGFloat(frameWidth) * 0.95 {
                    dx = shiftX
                    dy = -observation.alignmentTransform.ty
                }
            }

            let nextOffset = CGPoint(x: cumulativeX + dx, y: cumulativeY + dy)
            // Compute overlap luminance ratio against previous frame for smooth exposure equalization.
            let pairGain = Self.estimateOverlapGain(
                prevFrame: prevFrameBuf,
                prevOffset: prevOffset,
                prevGain: gains.last ?? 1.0,
                currFrame: currentBuffer,
                currOffset: nextOffset
            )
            cumulativeX = nextOffset.x
            cumulativeY = nextOffset.y
            prevOffset = nextOffset
            prevFrameBuf = currentBuffer
            prevFrameIndex = index
            offsets.append(nextOffset)
            gains.append(pairGain)
            renderedFrames.append(currentBuffer)
            sourceByteCount = newSourceByteCount
        }

        guard renderedFrames.count >= 2 else { return nil }

        // Release last registration reference BEFORE downscaling so the final frame isn't pinned twice.
        prevFrameBuf = ([], 0, 0)
        // If the projected canvas exceeds 24 MP or maxCanvasDimension, uniformly scale all frames & offsets
        // in place (releasing each unscaled frame immediately) so peak memory stays bounded!
        Self.fitToCanvasBudgetIfNeeded(frames: &renderedFrames, offsets: &offsets)
        let stitchedFrameCount = renderedFrames.count
        let stitchedResult = Self.stitchToRGBA8Data(renderedFrames, offsets: offsets, gains: gains)
        // Release all source frames (up to 160 MB) BEFORE wrapping the output buffer in CGImage.
        renderedFrames.removeAll(keepingCapacity: false)
        guard let stitched = stitchedResult,
              stitched.width > 0,
              stitched.height > 0,
              let provider = CGDataProvider(data: stitched.data as CFData),
              let cgImage = CGImage(
                width: stitched.width,
                height: stitched.height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: stitched.width * 4,
                space: renderer.colourSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            return nil
        }

        return AGPanoramaResult(
            image: CIImage(cgImage: cgImage),
            frameCount: stitchedFrameCount,
            width: stitched.width,
            height: stitched.height
        )
    }

    /// Estimates a clamped multiplicative exposure gain for `currFrame` from the overlapping region
    /// shared with `prevFrame` (scaled by `prevGain`) to suppress brightness seams between frames.
    public static func estimateOverlapGain(
        prevFrame: (bytes: [UInt8], width: Int, height: Int),
        prevOffset: CGPoint,
        prevGain: Float,
        currFrame: (bytes: [UInt8], width: Int, height: Int),
        currOffset: CGPoint
    ) -> Float {
        guard isValidRGBAFrame(prevFrame),
              isValidRGBAFrame(currFrame),
              prevOffset.x.isFinite, prevOffset.y.isFinite,
              currOffset.x.isFinite, currOffset.y.isFinite else {
            return (prevGain.isFinite && prevGain > 0) ? prevGain : 1.0
        }
        let safePrevGain = (prevGain.isFinite && prevGain > 0) ? prevGain : Float(1.0)

        let pMinX = Int(Double(prevOffset.x).rounded())
        let pMinY = Int(Double(prevOffset.y).rounded())
        let cMinX = Int(Double(currOffset.x).rounded())
        let cMinY = Int(Double(currOffset.y).rounded())

        let x0 = max(pMinX, cMinX)
        let y0 = max(pMinY, cMinY)
        let x1 = min(pMinX + prevFrame.width, cMinX + currFrame.width)
        let y1 = min(pMinY + prevFrame.height, cMinY + currFrame.height)
        guard x1 >= x0 + 4, y1 >= y0 + 4 else { return safePrevGain }

        let stepX = max(1, (x1 - x0) / 32)
        let stepY = max(1, (y1 - y0) / 32)
        var prevSum = 0.0
        var currSum = 0.0
        var count = 0

        var y = y0
        while y < y1 {
            let py = y - pMinY
            let cy = y - cMinY
            var x = x0
            while x < x1 {
                let px = x - pMinX
                let cx = x - cMinX
                let pOff = (py * prevFrame.width + px) * 4
                let cOff = (cy * currFrame.width + cx) * 4
                let pLum = (0.2126 * Double(prevFrame.bytes[pOff]) + 0.7152 * Double(prevFrame.bytes[pOff + 1]) + 0.0722 * Double(prevFrame.bytes[pOff + 2])) * Double(safePrevGain)
                let cLum = 0.2126 * Double(currFrame.bytes[cOff]) + 0.7152 * Double(currFrame.bytes[cOff + 1]) + 0.0722 * Double(currFrame.bytes[cOff + 2])
                if pLum > 12.0 && pLum < 240.0 && cLum > 12.0 && cLum < 240.0 {
                    prevSum += pLum
                    currSum += cLum
                    count += 1
                }
                x += stepX
            }
            y += stepY
        }

        guard count >= 8, currSum > 1.0 else { return safePrevGain }
        return Float(AGMath.clamp(prevSum / currSum, min: 0.5, max: 2.0))
    }

    private static func fitToCanvasBudgetIfNeeded(
        frames: inout [(bytes: [UInt8], width: Int, height: Int)],
        offsets: inout [CGPoint]
    ) {
        var minX = Double.infinity, minY = Double.infinity
        var maxX = -Double.infinity, maxY = -Double.infinity
        for (i, f) in frames.enumerated() {
            minX = min(minX, Double(offsets[i].x))
            minY = min(minY, Double(offsets[i].y))
            maxX = max(maxX, Double(offsets[i].x) + Double(f.width))
            maxY = max(maxY, Double(offsets[i].y) + Double(f.height))
        }
        let cw = max(1.0, maxX - minX)
        let ch = max(1.0, maxY - minY)
        let areaScale = sqrt(Double(maxCanvasPixels) * 0.94 / max(1.0, cw * ch))
        let dimScale = Double(maxCanvasDimension) * 0.94 / max(cw, ch)
        let scale = min(1.0, min(areaScale, dimScale))
        guard scale < 0.999 else { return }

        // Downscale each slot in place so at most one old frame coexists with its smaller replacement.
        for i in frames.indices {
            let scaled = downscaleRGBA(frames[i], scale: scale)
            frames[i] = scaled
            offsets[i] = CGPoint(x: offsets[i].x * CGFloat(scale), y: offsets[i].y * CGFloat(scale))
        }
    }

    private static func downscaleRGBA(
        _ frame: (bytes: [UInt8], width: Int, height: Int),
        scale: Double
    ) -> (bytes: [UInt8], width: Int, height: Int) {
        guard scale.isFinite, scale > 0 else { return ([], 0, 0) }
        let newW = max(1, Int((Double(frame.width) * scale).rounded()))
        let newH = max(1, Int((Double(frame.height) * scale).rounded()))
        let (pixelCount, pixelOverflow) = newW.multipliedReportingOverflow(by: newH)
        guard !pixelOverflow else { return ([], 0, 0) }
        let (byteCount, byteOverflow) = pixelCount.multipliedReportingOverflow(by: 4)
        guard !byteOverflow else { return ([], 0, 0) }
        var out = [UInt8](repeating: 255, count: byteCount)
        for y in 0..<newH {
            let sy = min(frame.height - 1, Int((Double(y) / scale).rounded(.down)))
            for x in 0..<newW {
                let sx = min(frame.width - 1, Int((Double(x) / scale).rounded(.down)))
                let src = (sy * frame.width + sx) * 4
                let dst = (y * newW + x) * 4
                out[dst] = frame.bytes[src]
                out[dst + 1] = frame.bytes[src + 1]
                out[dst + 2] = frame.bytes[src + 2]
                out[dst + 3] = frame.bytes[src + 3]
            }
        }
        return (out, newW, newH)
    }

    private static func isValidRGBAFrame(_ frame: (bytes: [UInt8], width: Int, height: Int)) -> Bool {
        guard frame.width > 0, frame.height > 0 else { return false }
        let (pixelCount, pixelOverflow) = frame.width.multipliedReportingOverflow(by: frame.height)
        guard !pixelOverflow else { return false }
        let (byteCount, byteOverflow) = pixelCount.multipliedReportingOverflow(by: 4)
        return !byteOverflow && frame.bytes.count >= byteCount
    }

    private struct PanoramaLayout {
        let canvasWidth: Int
        let canvasHeight: Int
        let outputByteCount: Int
        let originX: [Int]
        let originY: [Int]
    }

    private static func preparePanoramaLayout(
        _ frames: [(bytes: [UInt8], width: Int, height: Int)],
        offsets: [CGPoint]
    ) -> PanoramaLayout? {
        guard frames.count >= 2, frames.count == offsets.count else { return nil }

        var sourceByteCount = 0
        for frame in frames {
            guard isValidRGBAFrame(frame) else { return nil }
            let (nextTotal, overflow) = sourceByteCount.addingReportingOverflow(frame.bytes.count)
            guard !overflow, nextTotal <= maxSourceBytes else { return nil }
            sourceByteCount = nextTotal
        }

        var minX = Double.infinity
        var minY = Double.infinity
        var maxX = -Double.infinity
        var maxY = -Double.infinity

        for (index, frame) in frames.enumerated() {
            let x = Double(offsets[index].x)
            let y = Double(offsets[index].y)
            guard x.isFinite, y.isFinite else { return nil }
            minX = min(minX, x)
            minY = min(minY, y)
            maxX = max(maxX, x + Double(frame.width))
            maxY = max(maxY, y + Double(frame.height))
        }

        let widthValue = (maxX - minX).rounded()
        let heightValue = (maxY - minY).rounded()
        guard widthValue.isFinite,
              heightValue.isFinite,
              widthValue >= 1,
              heightValue >= 1,
              widthValue <= Double(maxCanvasDimension),
              heightValue <= Double(maxCanvasDimension) else {
            return nil
        }

        let canvasWidth = Int(widthValue)
        let canvasHeight = Int(heightValue)
        let (canvasPixels, pixelOverflow) = canvasWidth.multipliedReportingOverflow(by: canvasHeight)
        guard !pixelOverflow, canvasPixels <= maxCanvasPixels else { return nil }
        let (outputByteCount, outputOverflow) = canvasPixels.multipliedReportingOverflow(by: 4)
        guard !outputOverflow, outputByteCount <= maxOutputBytes else { return nil }
        let (combinedBytes, combinedOverflow) = sourceByteCount.addingReportingOverflow(outputByteCount)
        guard !combinedOverflow, combinedBytes <= maxCombinedImageBytes else { return nil }

        var originX: [Int] = []
        var originY: [Int] = []
        originX.reserveCapacity(frames.count)
        originY.reserveCapacity(frames.count)
        for offset in offsets {
            let ox = (Double(offset.x) - minX).rounded()
            let oy = (Double(offset.y) - minY).rounded()
            guard ox.isFinite, oy.isFinite,
                  ox >= 0, oy >= 0,
                  ox <= Double(maxCanvasDimension),
                  oy <= Double(maxCanvasDimension) else {
                return nil
            }
            originX.append(Int(ox))
            originY.append(Int(oy))
        }

        return PanoramaLayout(
            canvasWidth: canvasWidth,
            canvasHeight: canvasHeight,
            outputByteCount: outputByteCount,
            originX: originX,
            originY: originY
        )
    }

    private static func composeRowByRow(
        frames: [(bytes: [UInt8], width: Int, height: Int)],
        layout: PanoramaLayout,
        gains: [Float]?,
        into output: UnsafeMutablePointer<UInt8>
    ) {
        let canvasWidth = layout.canvasWidth
        let canvasHeight = layout.canvasHeight
        var accumR = [Float](repeating: 0, count: canvasWidth)
        var accumG = [Float](repeating: 0, count: canvasWidth)
        var accumB = [Float](repeating: 0, count: canvasWidth)
        var accumW = [Float](repeating: 0, count: canvasWidth)

        for canvasY in 0..<canvasHeight {
            for x in 0..<canvasWidth {
                accumR[x] = 0
                accumG[x] = 0
                accumB[x] = 0
                accumW[x] = 0
            }

            for frameIndex in frames.indices {
                let frame = frames[frameIndex]
                let sourceY = canvasY - layout.originY[frameIndex]
                guard sourceY >= 0, sourceY < frame.height else { continue }

                let gain: Float
                if let gains, frameIndex < gains.count, gains[frameIndex].isFinite, gains[frameIndex] > 0 {
                    gain = gains[frameIndex]
                } else {
                    gain = 1.0
                }
                let xOrigin = layout.originX[frameIndex]
                let halfWidth = max(Float(1.0), Float(frame.width) * 0.5)
                let sourceRowOffset = sourceY * frame.width * 4

                for sourceX in 0..<frame.width {
                    let canvasX = xOrigin + sourceX
                    guard canvasX >= 0, canvasX < canvasWidth else { continue }

                    let distance = abs(Float(sourceX) - halfWidth) / halfWidth
                    let weight = max(Float(0.02), Float(1.0) - distance)
                    let sourceOffset = sourceRowOffset + sourceX * 4

                    accumR[canvasX] += Float(frame.bytes[sourceOffset]) * gain * weight
                    accumG[canvasX] += Float(frame.bytes[sourceOffset + 1]) * gain * weight
                    accumB[canvasX] += Float(frame.bytes[sourceOffset + 2]) * gain * weight
                    accumW[canvasX] += weight
                }
            }

            let outputRowOffset = canvasY * canvasWidth * 4
            for canvasX in 0..<canvasWidth {
                let weight = accumW[canvasX]
                let outputOffset = outputRowOffset + canvasX * 4
                if weight > 0.001 {
                    output[outputOffset] = UInt8(AGMath.clamp(Double((accumR[canvasX] / weight).rounded()), min: 0, max: 255))
                    output[outputOffset + 1] = UInt8(AGMath.clamp(Double((accumG[canvasX] / weight).rounded()), min: 0, max: 255))
                    output[outputOffset + 2] = UInt8(AGMath.clamp(Double((accumB[canvasX] / weight).rounded()), min: 0, max: 255))
                } else {
                    output[outputOffset] = 0
                    output[outputOffset + 1] = 0
                    output[outputOffset + 2] = 0
                }
                output[outputOffset + 3] = 255
            }
        }
    }

    /// Zero-copy output allocation for `CGDataProvider`: allocates one `malloc` buffer
    /// and transfers ownership directly to `NSData` without duplicating up to 96 MB.
    private static func stitchToRGBA8Data(
        _ frames: [(bytes: [UInt8], width: Int, height: Int)],
        offsets: [CGPoint],
        gains: [Float]? = nil
    ) -> (data: NSData, width: Int, height: Int)? {
        guard let layout = preparePanoramaLayout(frames, offsets: offsets),
              let rawPtr = malloc(layout.outputByteCount) else { return nil }
        composeRowByRow(
            frames: frames,
            layout: layout,
            gains: gains,
            into: rawPtr.assumingMemoryBound(to: UInt8.self)
        )
        let nsData = NSData(bytesNoCopy: rawPtr, length: layout.outputByteCount, freeWhenDone: true)
        return (nsData, layout.canvasWidth, layout.canvasHeight)
    }

    /// Memory-bounded row-by-row feathered panorama compositor with optional per-frame exposure gains.
    /// Keeps only the final RGBA8 image canvas-sized; the four Float accumulators are one row wide.
    /// Both source frames and the output canvas enforce strict overflow-checked byte limits.
    public static func stitchRGBA8Frames(
        _ frames: [(bytes: [UInt8], width: Int, height: Int)],
        offsets: [CGPoint],
        gains: [Float]? = nil
    ) -> (bytes: [UInt8], width: Int, height: Int) {
        guard let layout = preparePanoramaLayout(frames, offsets: offsets) else { return ([], 0, 0) }
        var output = [UInt8](repeating: 255, count: layout.outputByteCount)
        output.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            composeRowByRow(frames: frames, layout: layout, gains: gains, into: base)
        }
        return (output, layout.canvasWidth, layout.canvasHeight)
    }

    // MARK: Focus Stacking (Laplacian Sharpness Map Fusion)

    /// Creates a checked memory plan for the aggregate retained source RGBA buffers.
    /// The 128 MiB budget excludes the fused output and Core Image/GPU transients.
    public static func focusStackMemoryPlan(
        width: Int,
        height: Int,
        frameCount: Int
    ) -> AGFocusStackMemoryPlan? {
        guard width > 0, height > 0, frameCount >= 2 else { return nil }
        let budget = maxFocusStackSourceBytes
        let (pixelCount, pixelOverflow) = width.multipliedReportingOverflow(by: height)
        guard !pixelOverflow else { return nil }
        let (sourceBytesPerFrame, sourceOverflow) = pixelCount.multipliedReportingOverflow(by: 4)
        guard !sourceOverflow else { return nil }
        let allowedBytesPerFrame = budget / frameCount
        guard allowedBytesPerFrame >= 4 else { return nil }

        if sourceBytesPerFrame <= allowedBytesPerFrame {
            return AGFocusStackMemoryPlan(
                width: width,
                height: height,
                sourceByteBudget: budget,
                projectedSourceByteCount: sourceBytesPerFrame * frameCount,
                didDownscale: false
            )
        }

        let allowedPixelsPerFrame = allowedBytesPerFrame / 4
        guard allowedPixelsPerFrame > 0 else { return nil }
        var scale = sqrt(Double(allowedPixelsPerFrame) / Double(pixelCount))
        for _ in 0..<16 {
            let targetWidth = max(1, min(width, Int(floor(Double(width) * scale))))
            let targetHeight = max(1, min(height, Int(floor(Double(height) * scale))))
            let (targetPixels, targetPixelOverflow) = targetWidth.multipliedReportingOverflow(by: targetHeight)
            if !targetPixelOverflow {
                let (targetBytes, targetByteOverflow) = targetPixels.multipliedReportingOverflow(by: 4)
                if !targetByteOverflow && targetBytes <= allowedBytesPerFrame {
                    return AGFocusStackMemoryPlan(
                        width: targetWidth,
                        height: targetHeight,
                        sourceByteBudget: budget,
                        projectedSourceByteCount: targetBytes * frameCount,
                        didDownscale: true
                    )
                }
            }
            scale *= 0.995
        }
        return nil
    }

    public func focusStack(_ frames: [CIImage]) -> AGFocusStackResult? {
        guard frames.count >= 2 else {
            AGLogger.studio.warning("Focus stacking requires at least 2 bracketed frames.")
            return nil
        }
        let sourceBounds = frames[0].extent.integral
        let sourceWidth = Int(sourceBounds.width)
        let sourceHeight = Int(sourceBounds.height)
        guard sourceWidth > 0, sourceHeight > 0,
              let plan = Self.focusStackMemoryPlan(
                  width: sourceWidth,
                  height: sourceHeight,
                  frameCount: frames.count
              ) else {
            AGLogger.studio.warning("Focus stacking cancelled: invalid dimensions or memory budget.")
            return nil
        }

        let renderBounds = CGRect(x: 0, y: 0, width: plan.width, height: plan.height)
        let scaleX = CGFloat(plan.width) / CGFloat(sourceWidth)
        let scaleY = CGFloat(plan.height) / CGFloat(sourceHeight)
        let expectedByteCount = plan.width * plan.height * 4
        var buffers: [[UInt8]] = []
        buffers.reserveCapacity(frames.count)

        for frame in frames {
            let frameBounds = frame.extent.integral
            guard Int(frameBounds.width) == sourceWidth,
                  Int(frameBounds.height) == sourceHeight else {
                AGLogger.studio.warning("Skipping focus frame with mismatched dimensions.")
                continue
            }
            let normalized = frame.transformed(
                by: CGAffineTransform(translationX: -frameBounds.minX, y: -frameBounds.minY)
            )
            let scaled = normalized
                .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
                .cropped(to: renderBounds)
            guard let buffer = renderer.renderToRGBA8(scaled, extent: renderBounds),
                  buffer.width == plan.width,
                  buffer.height == plan.height,
                  buffer.bytes.count == expectedByteCount else {
                continue
            }
            buffers.append(buffer.bytes)
        }

        guard buffers.count >= 2 else { return nil }
        let fused = Self.focusStackRGBA8(buffers, width: plan.width, height: plan.height)
        let (pixelCount, pixelOverflow) = plan.width.multipliedReportingOverflow(by: plan.height)
        guard !pixelOverflow else { return nil }
        let (requiredBytes, byteOverflow) = pixelCount.multipliedReportingOverflow(by: 4)
        guard !byteOverflow, fused.count == requiredBytes,
              let provider = CGDataProvider(data: Data(fused) as CFData),
              let cgImage = CGImage(
                  width: plan.width,
                  height: plan.height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: plan.width * 4,
                  space: renderer.colourSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ) else {
            return nil
        }
        return AGFocusStackResult(
            image: CIImage(cgImage: cgImage),
            sourceFrameCount: buffers.count,
            outputWidth: plan.width,
            outputHeight: plan.height,
            wasDownscaledForMemoryBudget: plan.didDownscale
        )
    }

    public static func focusStackRGBA8(_ frames: [[UInt8]], width: Int, height: Int) -> [UInt8] {
        guard width > 0, height > 0,
              let first = frames.first,
              frames.count >= 1 else { return [] }
        let (pixelCount, pixelOverflow) = width.multipliedReportingOverflow(by: height)
        guard !pixelOverflow else { return [] }
        let (byteCount, byteOverflow) = pixelCount.multipliedReportingOverflow(by: 4)
        guard !byteOverflow, first.count >= byteCount,
              frames.allSatisfy({ $0.count >= byteCount }) else { return [] }
        if frames.count == 1 { return Array(first.prefix(byteCount)) }

        var output = Array(first.prefix(byteCount))

        func luma(_ buffer: [UInt8], _ x: Int, _ y: Int) -> Double {
            let clampedX = AGMath.clamp(x, min: 0, max: width - 1)
            let clampedY = AGMath.clamp(y, min: 0, max: height - 1)
            let offset = (clampedY * width + clampedX) * 4
            return 0.2126 * Double(buffer[offset]) + 0.7152 * Double(buffer[offset + 1]) + 0.0722 * Double(buffer[offset + 2])
        }

        for y in 0..<height {
            for x in 0..<width {
                var bestSharpness = -1.0
                var bestFrameIndex = 0
                for frameIndex in frames.indices {
                    let buffer = frames[frameIndex]
                    let laplacian = abs(
                        -4.0 * luma(buffer, x, y) +
                        luma(buffer, x - 1, y) + luma(buffer, x + 1, y) +
                        luma(buffer, x, y - 1) + luma(buffer, x, y + 1)
                    )
                    if laplacian > bestSharpness {
                        bestSharpness = laplacian
                        bestFrameIndex = frameIndex
                    }
                }
                let offset = (y * width + x) * 4
                let chosen = frames[bestFrameIndex]
                output[offset] = chosen[offset]
                output[offset + 1] = chosen[offset + 1]
                output[offset + 2] = chosen[offset + 2]
                output[offset + 3] = 255
            }
        }
        return output
    }
}
