import Foundation
import CoreVideo
import CoreImage
import Accelerate

public struct AGHistogramData: Sendable, Equatable {
    public let binCount: Int
    public let luminance: [Float]          // Normalized 0...1
    public let red: [Float]
    public let green: [Float]
    public let blue: [Float]
    public let highlightClipPercent: Double // 0...100
    public let shadowClipPercent: Double    // 0...100
    public let meanLuminance: Double        // 0...1

    public static func empty(binCount: Int = 64) -> AGHistogramData {
        AGHistogramData(
            binCount: binCount,
            luminance: Array(repeating: 0, count: binCount),
            red: Array(repeating: 0, count: binCount),
            green: Array(repeating: 0, count: binCount),
            blue: Array(repeating: 0, count: binCount),
            highlightClipPercent: 0,
            shadowClipPercent: 0,
            meanLuminance: 0
        )
    }
}

public enum AGYCbCrMatrix: Equatable, Sendable {
    case bt601
    case bt709
    case bt2020

    /// Exact non-constant-luminance YCbCr -> RGB coefficients.
    public var coefficients: (rCr: Double, gCb: Double, gCr: Double, bCb: Double) {
        switch self {
        case .bt601:  return (1.402, 0.344136, 0.714136, 1.772)
        case .bt709:  return (1.5748, 0.18733, 0.46812, 1.8556)
        case .bt2020: return (1.4746, 0.16455, 0.57135, 1.8814)
        }
    }

    /// Reads the buffer's `kCVImageBufferYCbCrMatrixKey` attachment using `CVBufferCopyAttachment`
    /// (Apple's non-deprecated Core Video API), falling back cleanly when untagged.
    public static func resolve(from pixelBuffer: CVPixelBuffer, fallback: AGYCbCrMatrix) -> AGYCbCrMatrix {
        guard let raw = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, nil) else {
            return fallback
        }
        if CFEqual(raw, kCVImageBufferYCbCrMatrix_ITU_R_2020) {
            return .bt2020
        }
        if CFEqual(raw, kCVImageBufferYCbCrMatrix_ITU_R_709_2) {
            return .bt709
        }
        if CFEqual(raw, kCVImageBufferYCbCrMatrix_ITU_R_601_4) {
            return .bt601
        }
        return fallback
    }
}

public final class AGMonitoringAnalyzer: @unchecked Sendable {
    public let binCount: Int

    public init(binCount: Int = 64) {
        self.binCount = max(16, binCount)
    }

    /// Computes luminance, RGB, and clipping histograms directly from supported `CVPixelBuffer` formats.
    /// Reads both Y and interleaved CbCr planes for 8-bit and 10-bit bi-planar YUV and honors the
    /// pixel buffer's `kCVImageBufferYCbCrMatrixKey` attachment (BT.2020 / BT.709 / BT.601).
    public func analyze(pixelBuffer: CVPixelBuffer, step: Int = 6) -> AGHistogramData {
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else {
            return .empty(binCount: binCount)
        }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let strideStep = max(1, step)

        var lumaBins = Array(repeating: Float(0), count: binCount)
        var redBins = Array(repeating: Float(0), count: binCount)
        var greenBins = Array(repeating: Float(0), count: binCount)
        var blueBins = Array(repeating: Float(0), count: binCount)
        var highlightClipCount = 0
        var shadowClipCount = 0
        var totalSamples = 0
        var sumLuminance = 0.0

        if format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
            format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange {
            guard let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0),
                  let uvBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) else {
                return .empty(binCount: binCount)
            }

            let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
            let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
            let yRowBytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
            let uvHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)
            let uvRowBytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
            guard uvHeight > 0, yRowBytes >= width, uvRowBytes >= ((width + 1) / 2) * 2 else {
                return .empty(binCount: binCount)
            }

            let matrix = AGYCbCrMatrix.resolve(from: pixelBuffer, fallback: .bt601)
            let yPointer = yBase.assumingMemoryBound(to: UInt8.self)
            let uvPointer = uvBase.assumingMemoryBound(to: UInt8.self)
            let isFullRange = format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            let chromaDenominator = isFullRange ? 255.0 : 224.0

            var y = 0
            while y < height {
                let yRow = yPointer + y * yRowBytes
                let uvRow = uvPointer + min(uvHeight - 1, y >> 1) * uvRowBytes
                var x = 0
                while x < width {
                    let rawY = Double(yRow[x])
                    let luminance = isFullRange
                        ? Self.clamp(rawY / 255.0)
                        : Self.clamp((rawY - 16.0) / 219.0)
                    let uvIndex = (x >> 1) * 2
                    guard uvIndex + 1 < uvRowBytes else { break }
                    let cb = (Double(uvRow[uvIndex]) - 128.0) / chromaDenominator
                    let cr = (Double(uvRow[uvIndex + 1]) - 128.0) / chromaDenominator
                    let rgb = Self.rgbFromYCbCr(luminance: luminance, cb: cb, cr: cr, matrix: matrix)

                    accumulate(
                        luminance: luminance,
                        red: rgb.red,
                        green: rgb.green,
                        blue: rgb.blue,
                        lumaBins: &lumaBins,
                        redBins: &redBins,
                        greenBins: &greenBins,
                        blueBins: &blueBins,
                        highlightClipCount: &highlightClipCount,
                        shadowClipCount: &shadowClipCount,
                        totalSamples: &totalSamples,
                        sumLuminance: &sumLuminance
                    )
                    x += strideStep
                }
                y += strideStep
            }
        } else if format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
                    format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange {
            // x420 (P010) stores 10 significant bits in the upper MSBs of each 16-bit word (>> 6).
            guard let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0),
                  let uvBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) else {
                return .empty(binCount: binCount)
            }

            let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
            let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
            let yRowWords = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0) / MemoryLayout<UInt16>.stride
            let uvHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)
            let uvRowWords = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1) / MemoryLayout<UInt16>.stride
            guard uvHeight > 0, yRowWords >= width, uvRowWords >= ((width + 1) / 2) * 2 else {
                return .empty(binCount: binCount)
            }

            let matrix = AGYCbCrMatrix.resolve(from: pixelBuffer, fallback: .bt2020)
            let yPointer = yBase.assumingMemoryBound(to: UInt16.self)
            let uvPointer = uvBase.assumingMemoryBound(to: UInt16.self)
            let isFullRange = format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
            let chromaDenominator = isFullRange ? 1023.0 : 896.0

            var y = 0
            while y < height {
                let yRow = yPointer + y * yRowWords
                let uvRow = uvPointer + min(uvHeight - 1, y >> 1) * uvRowWords
                var x = 0
                while x < width {
                    let rawLuma10 = Double(yRow[x] >> 6)
                    let luminance = isFullRange
                        ? Self.clamp(rawLuma10 / 1023.0)
                        : Self.clamp((rawLuma10 - 64.0) / 876.0)

                    let uvIndex = (x >> 1) * 2
                    guard uvIndex + 1 < uvRowWords else { break }
                    let rawCb10 = Double(uvRow[uvIndex] >> 6)
                    let rawCr10 = Double(uvRow[uvIndex + 1] >> 6)
                    let cb = (rawCb10 - 512.0) / chromaDenominator
                    let cr = (rawCr10 - 512.0) / chromaDenominator
                    let rgb = Self.rgbFromYCbCr(luminance: luminance, cb: cb, cr: cr, matrix: matrix)

                    accumulate(
                        luminance: luminance,
                        red: rgb.red,
                        green: rgb.green,
                        blue: rgb.blue,
                        lumaBins: &lumaBins,
                        redBins: &redBins,
                        greenBins: &greenBins,
                        blueBins: &blueBins,
                        highlightClipCount: &highlightClipCount,
                        shadowClipCount: &shadowClipCount,
                        totalSamples: &totalSamples,
                        sumLuminance: &sumLuminance
                    )
                    x += strideStep
                }
                y += strideStep
            }
        } else if !CVPixelBufferIsPlanar(pixelBuffer),
                  format == kCVPixelFormatType_32BGRA,
                  let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) {
            let width = CVPixelBufferGetWidth(pixelBuffer)
            let height = CVPixelBufferGetHeight(pixelBuffer)
            let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
            let (minRowBytes, rowOverflow) = width.multipliedReportingOverflow(by: 4)
            guard !rowOverflow, bytesPerRow >= minRowBytes else {
                return .empty(binCount: binCount)
            }
            let pointer = baseAddress.assumingMemoryBound(to: UInt8.self)

            var y = 0
            while y < height {
                let row = pointer + y * bytesPerRow
                var x = 0
                while x < width {
                    let pixel = row + x * 4
                    let blue = Double(pixel[0]) / 255.0
                    let green = Double(pixel[1]) / 255.0
                    let red = Double(pixel[2]) / 255.0
                    let luminance = AGMath.luminance(r: red, g: green, b: blue)
                    accumulate(
                        luminance: luminance,
                        red: red,
                        green: green,
                        blue: blue,
                        lumaBins: &lumaBins,
                        redBins: &redBins,
                        greenBins: &greenBins,
                        blueBins: &blueBins,
                        highlightClipCount: &highlightClipCount,
                        shadowClipCount: &shadowClipCount,
                        totalSamples: &totalSamples,
                        sumLuminance: &sumLuminance
                    )
                    x += strideStep
                }
                y += strideStep
            }
        }

        guard totalSamples > 0 else { return .empty(binCount: binCount) }
        return Self.normalize(
            binCount: binCount,
            luma: lumaBins,
            r: redBins,
            g: greenBins,
            b: blueBins,
            hiClip: highlightClipCount,
            shClip: shadowClipCount,
            total: totalSamples,
            sumLuma: sumLuminance
        )
    }

    /// Computes exact histogram & clipping statistics from raw RGBA8 pixel bytes (used by tests & editor).
    public func analyzeRGBA8(_ bytes: [UInt8], width: Int, height: Int) -> AGHistogramData {
        guard width > 0, height > 0 else { return .empty(binCount: binCount) }
        let (pixelCount, pixelOverflow) = width.multipliedReportingOverflow(by: height)
        guard !pixelOverflow else { return .empty(binCount: binCount) }
        let (requiredBytes, byteOverflow) = pixelCount.multipliedReportingOverflow(by: 4)
        guard !byteOverflow, bytes.count >= requiredBytes else { return .empty(binCount: binCount) }

        var lumaBins = Array(repeating: Float(0), count: binCount)
        var redBins = Array(repeating: Float(0), count: binCount)
        var greenBins = Array(repeating: Float(0), count: binCount)
        var blueBins = Array(repeating: Float(0), count: binCount)
        var highlightClipCount = 0
        var shadowClipCount = 0
        var sumLuminance = 0.0

        for pixelIndex in 0..<pixelCount {
            let offset = pixelIndex * 4
            let red = Double(bytes[offset]) / 255.0
            let green = Double(bytes[offset + 1]) / 255.0
            let blue = Double(bytes[offset + 2]) / 255.0
            let luminance = AGMath.luminance(r: red, g: green, b: blue)
            lumaBins[Self.binIndex(luminance, count: binCount)] += 1
            redBins[Self.binIndex(red, count: binCount)] += 1
            greenBins[Self.binIndex(green, count: binCount)] += 1
            blueBins[Self.binIndex(blue, count: binCount)] += 1
            if luminance >= 0.985 { highlightClipCount += 1 }
            if luminance <= 0.015 { shadowClipCount += 1 }
            sumLuminance += luminance
        }

        return Self.normalize(
            binCount: binCount,
            luma: lumaBins,
            r: redBins,
            g: greenBins,
            b: blueBins,
            hiClip: highlightClipCount,
            shClip: shadowClipCount,
            total: pixelCount,
            sumLuma: sumLuminance
        )
    }

    private func accumulate(
        luminance: Double,
        red: Double,
        green: Double,
        blue: Double,
        lumaBins: inout [Float],
        redBins: inout [Float],
        greenBins: inout [Float],
        blueBins: inout [Float],
        highlightClipCount: inout Int,
        shadowClipCount: inout Int,
        totalSamples: inout Int,
        sumLuminance: inout Double
    ) {
        lumaBins[Self.binIndex(luminance, count: binCount)] += 1
        redBins[Self.binIndex(red, count: binCount)] += 1
        greenBins[Self.binIndex(green, count: binCount)] += 1
        blueBins[Self.binIndex(blue, count: binCount)] += 1
        if luminance >= 0.985 { highlightClipCount += 1 }
        if luminance <= 0.015 { shadowClipCount += 1 }
        sumLuminance += luminance
        totalSamples += 1
    }

    public static func rgbFromYCbCr(
        luminance: Double,
        cb: Double,
        cr: Double,
        matrix: AGYCbCrMatrix = .bt601
    ) -> (red: Double, green: Double, blue: Double) {
        let k = matrix.coefficients
        let red = clamp(luminance + k.rCr * cr)
        let green = clamp(luminance - k.gCb * cb - k.gCr * cr)
        let blue = clamp(luminance + k.bCb * cb)
        return (red, green, blue)
    }

    private static func binIndex(_ value: Double, count: Int) -> Int {
        min(count - 1, max(0, Int(clamp(value) * Double(count - 1))))
    }

    private static func clamp(_ value: Double) -> Double {
        min(1.0, max(0.0, value))
    }

    private static func normalize(
        binCount: Int,
        luma: [Float], r: [Float], g: [Float], b: [Float],
        hiClip: Int, shClip: Int, total: Int, sumLuma: Double
    ) -> AGHistogramData {
        guard total > 0 else { return .empty(binCount: binCount) }
        let maxValue = max(
            1.0,
            max(luma.max() ?? 0,
                max(r.max() ?? 0,
                    max(g.max() ?? 0, b.max() ?? 0)))
        )
        return AGHistogramData(
            binCount: binCount,
            luminance: luma.map { $0 / maxValue },
            red: r.map { $0 / maxValue },
            green: g.map { $0 / maxValue },
            blue: b.map { $0 / maxValue },
            highlightClipPercent: Double(hiClip) * 100.0 / Double(total),
            shadowClipPercent: Double(shClip) * 100.0 / Double(total),
            meanLuminance: sumLuma / Double(total)
        )
    }
}
