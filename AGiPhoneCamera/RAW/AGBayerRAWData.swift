import Foundation
import CoreVideo
import ImageIO

public enum AGBayerCFAPattern: UInt32, Codable, Sendable {
    case rggb = 0
    case bggr = 1
    case grbg = 2
    case gbrg = 3

    public func colour(atX x: Int, y: Int) -> Int {
        let px = x & 1
        let py = y & 1
        switch self {
        case .rggb:
            if py == 0 { return px == 0 ? 0 : 1 }
            return px == 0 ? 1 : 2
        case .bggr:
            if py == 0 { return px == 0 ? 2 : 1 }
            return px == 0 ? 1 : 0
        case .grbg:
            if py == 0 { return px == 0 ? 1 : 0 }
            return px == 0 ? 2 : 1
        case .gbrg:
            if py == 0 { return px == 0 ? 1 : 2 }
            return px == 0 ? 0 : 1
        }
    }
}

/// Owned, immutable copy of a Core Video Bayer RAW pixel buffer.
/// The current processor intentionally accepts only the documented 14-bit Bayer formats
/// whose samples fit in little-endian 16-bit words. Unknown layouts fall back to CIRAWFilter.
public struct AGBayerRAWBuffer: Sendable {
    public let pixelFormatType: UInt32
    public let pattern: AGBayerCFAPattern
    public let width: Int
    public let height: Int
    public let bytesPerRow: Int
    public let bytes: Data

    public static func copy(from pixelBuffer: CVPixelBuffer?) -> AGBayerRAWBuffer? {
        guard let pixelBuffer else { return nil }
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let pattern: AGBayerCFAPattern
        switch format {
        case kCVPixelFormatType_14Bayer_RGGB: pattern = .rggb
        case kCVPixelFormatType_14Bayer_BGGR: pattern = .bggr
        case kCVPixelFormatType_14Bayer_GRBG: pattern = .grbg
        case kCVPixelFormatType_14Bayer_GBRG: pattern = .gbrg
        default: return nil
        }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width > 1, height > 1,
              width <= Int.max / 2,
              rowBytes >= width * 2,
              height <= Int.max / max(rowBytes, 1) else {
            return nil
        }

        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else {
            return nil
        }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return nil
        }

        let byteCount = rowBytes * height
        let ownedBytes = Data(bytes: baseAddress, count: byteCount)
        return AGBayerRAWBuffer(
            pixelFormatType: UInt32(format),
            pattern: pattern,
            width: width,
            height: height,
            bytesPerRow: rowBytes,
            bytes: ownedBytes
        )
    }

    public func sample(x: Int, y: Int) -> UInt16? {
        guard x >= 0, x < width, y >= 0, y < height else { return nil }
        let offset = y * bytesPerRow + x * 2
        guard offset >= 0, offset + 1 < bytes.count else { return nil }
        return bytes.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            return UInt16(p[offset]) | (UInt16(p[offset + 1]) << 8)
        } & 0x3FFF
    }
}

public struct AGBayerRAWCalibration: Sendable, Equatable {
    public var blackLevel: Float
    public var whiteLevel: Float
    public var blackLevelByColor: SIMD3<Float>
    public var whiteLevelByColor: SIMD3<Float>
    public var whiteBalanceGains: SIMD3<Float>
    /// Row-major camera-linear RGB to extended-linear Display P3 matrix.
    public var cameraToDisplayP3: [Float]
    public var hasDNGColourCalibration: Bool

    public init(
        blackLevel: Float = 0,
        whiteLevel: Float = 16_383,
        blackLevelByColor: SIMD3<Float>? = nil,
        whiteLevelByColor: SIMD3<Float>? = nil,
        whiteBalanceGains: SIMD3<Float> = SIMD3<Float>(1, 1, 1),
        cameraToDisplayP3: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1],
        hasDNGColourCalibration: Bool = false
    ) {
        let safeBlack = blackLevel.isFinite ? max(0, blackLevel) : 0
        let safeWhite = whiteLevel.isFinite ? min(16_383, max(1, whiteLevel)) : 16_383
        self.blackLevelByColor = Self.sanitizeLevels(
            blackLevelByColor ?? SIMD3<Float>(repeating: safeBlack),
            fallback: safeBlack
        )
        self.whiteLevelByColor = Self.sanitizeLevels(
            whiteLevelByColor ?? SIMD3<Float>(repeating: safeWhite),
            fallback: safeWhite
        )
        self.blackLevel = (self.blackLevelByColor.x + self.blackLevelByColor.y + self.blackLevelByColor.z) / 3
        self.whiteLevel = (self.whiteLevelByColor.x + self.whiteLevelByColor.y + self.whiteLevelByColor.z) / 3
        self.whiteBalanceGains = SIMD3<Float>(
            whiteBalanceGains.x.isFinite ? min(max(whiteBalanceGains.x, 0.25), 8) : 1,
            whiteBalanceGains.y.isFinite ? min(max(whiteBalanceGains.y, 0.25), 8) : 1,
            whiteBalanceGains.z.isFinite ? min(max(whiteBalanceGains.z, 0.25), 8) : 1
        )
        self.cameraToDisplayP3 = cameraToDisplayP3.count == 9 && cameraToDisplayP3.allSatisfy(\.isFinite)
            ? cameraToDisplayP3
            : [1, 0, 0, 0, 1, 0, 0, 0, 1]
        self.hasDNGColourCalibration = hasDNGColourCalibration
    }

    private static func sanitizeLevels(_ values: SIMD3<Float>, fallback: Float) -> SIMD3<Float> {
        func safe(_ value: Float) -> Float {
            value.isFinite ? min(max(value, 0), 16_383) : fallback
        }
        return SIMD3<Float>(safe(values.x), safe(values.y), safe(values.z))
    }

    /// Groups a 2×2 DNG repeating level array into red, average-green, and blue channels.
    /// A single scalar is expanded uniformly. Unknown short arrays use their first valid value.
    public static func channelLevels(
        from values: [Float],
        pattern: AGBayerCFAPattern,
        fallback: Float
    ) -> SIMD3<Float> {
        guard !values.isEmpty else { return SIMD3<Float>(repeating: fallback) }
        guard values.count >= 4 else {
            let value = values[0].isFinite ? values[0] : fallback
            return SIMD3<Float>(repeating: value)
        }

        var sums = SIMD3<Float>(repeating: 0)
        var counts = SIMD3<Float>(repeating: 0)
        let positions = [(0, 0), (1, 0), (0, 1), (1, 1)]
        for index in 0..<4 {
            let value = values[index].isFinite ? values[index] : fallback
            switch pattern.colour(atX: positions[index].0, y: positions[index].1) {
            case 0: sums.x += value; counts.x += 1
            case 1: sums.y += value; counts.y += 1
            default: sums.z += value; counts.z += 1
            }
        }
        return SIMD3<Float>(
            counts.x > 0 ? sums.x / counts.x : fallback,
            counts.y > 0 ? sums.y / counts.y : fallback,
            counts.z > 0 ? sums.z / counts.z : fallback
        )
    }

    public static func read(
        from dngData: Data?,
        cfaPattern: AGBayerCFAPattern = .rggb
    ) -> AGBayerRAWCalibration {
        guard let dngData,
              let source = CGImageSourceCreateWithData(dngData as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else {
            return AGBayerRAWCalibration()
        }
        let dng = properties[kCGImagePropertyDNGDictionary as String] as? [String: Any] ?? properties

        func numbers(_ key: CFString) -> [Float] {
            let value = dng[key as String]
            if let values = value as? [NSNumber] {
                return values.map(\.floatValue)
            }
            if let value = value as? NSNumber {
                return [value.floatValue]
            }
            return []
        }

        let blackValues = numbers(kCGImagePropertyDNGBlackLevel)
        let whiteValues = numbers(kCGImagePropertyDNGWhiteLevel)
        let neutral = numbers(kCGImagePropertyDNGAsShotNeutral)
        let colorMatrix1 = numbers(kCGImagePropertyDNGColorMatrix1)
        let colorMatrix2 = numbers(kCGImagePropertyDNGColorMatrix2)
        let forwardMatrix1 = numbers(kCGImagePropertyDNGForwardMatrix1)
        let forwardMatrix2 = numbers(kCGImagePropertyDNGForwardMatrix2)
        let illuminant1 = numbers(kCGImagePropertyDNGCalibrationIlluminant1).first ?? 0
        let illuminant2 = numbers(kCGImagePropertyDNGCalibrationIlluminant2).first ?? 0

        let blackByColor = channelLevels(from: blackValues, pattern: cfaPattern, fallback: 0)
        let whiteByColor = channelLevels(from: whiteValues, pattern: cfaPattern, fallback: 16_383)
        let black = (blackByColor.x + blackByColor.y + blackByColor.z) / 3
        let white = (whiteByColor.x + whiteByColor.y + whiteByColor.z) / 3
        let colorMatrix = preferredColorMatrix(
            matrix1: colorMatrix1,
            illuminant1: illuminant1,
            matrix2: colorMatrix2,
            illuminant2: illuminant2,
            asShotNeutral: neutral
        )
        let estimatedTemperature = whitePointTemperature(matrix: colorMatrix, asShotNeutral: neutral)
        let forwardMatrix = Self.preferredForwardMatrix(
            matrix1: forwardMatrix1,
            illuminant1: illuminant1,
            matrix2: forwardMatrix2,
            illuminant2: illuminant2,
            estimatedTemperature: estimatedTemperature
        )

        var gains = SIMD3<Float>(1, 1, 1)
        if neutral.count >= 3,
           neutral[0] > 0, neutral[1] > 0, neutral[2] > 0 {
            let raw = SIMD3<Float>(1 / neutral[0], 1 / neutral[1], 1 / neutral[2])
            let green = max(raw.y, 0.0001)
            gains = SIMD3<Float>(raw.x / green, 1, raw.z / green)
        }

        var cameraToP3 = [Float](repeating: 0, count: 9)
        var calibrated = false
        let cameraToXYZD50: [Float]?
        if forwardMatrix.count >= 9 {
            // DNG ForwardMatrix maps white-balanced camera RGB directly to XYZ D50.
            cameraToXYZD50 = Array(forwardMatrix.prefix(9))
        } else {
            // DNG ColorMatrix maps XYZ D50 to camera-native RGB; invert as fallback.
            cameraToXYZD50 = colorMatrix.count >= 9
                ? invert3x3(Array(colorMatrix.prefix(9)))
                : nil
        }

        if let cameraToXYZ = cameraToXYZD50 {
            let d50ToD65: [Float] = [
                0.9555766, -0.0230393, 0.0631636,
                -0.0282895, 1.0099416, 0.0210077,
                0.0122982, -0.0204830, 1.3299098
            ]
            let xyzD65ToP3: [Float] = [
                2.49349691, -0.93138362, -0.40271078,
                -0.82948897, 1.76266406, 0.02362469,
                0.03584583, -0.07617239, 0.95688452
            ]
            cameraToP3 = multiply3x3(multiply3x3(xyzD65ToP3, d50ToD65), cameraToXYZ)
            calibrated = cameraToP3.allSatisfy(\.isFinite) && cameraToP3.allSatisfy { abs($0) < 16 }
        }

        return AGBayerRAWCalibration(
            blackLevel: black,
            whiteLevel: white,
            blackLevelByColor: blackByColor,
            whiteLevelByColor: whiteByColor,
            whiteBalanceGains: gains,
            cameraToDisplayP3: calibrated ? cameraToP3 : [1, 0, 0, 0, 1, 0, 0, 0, 1],
            hasDNGColourCalibration: calibrated
        )
    }

    private static func preferredColorMatrix(
        matrix1: [Float],
        illuminant1: Float,
        matrix2: [Float],
        illuminant2: Float,
        asShotNeutral: [Float]
    ) -> [Float] {
        let valid1 = matrix1.count >= 9 ? Array(matrix1.prefix(9)) : nil
        let valid2 = matrix2.count >= 9 ? Array(matrix2.prefix(9)) : nil
        guard let valid1 else { return valid2 ?? [] }
        guard let valid2,
              let estimatedTemperature = whitePointTemperature(matrix: valid1, asShotNeutral: asShotNeutral),
              let temp1 = nominalIlluminantTemperature(illuminant1),
              let temp2 = nominalIlluminantTemperature(illuminant2) else {
            return valid1
        }
        let error1 = abs(log(max(estimatedTemperature, 1) / temp1))
        let error2 = abs(log(max(estimatedTemperature, 1) / temp2))
        return error2 < error1 ? valid2 : valid1
    }

    static func preferredForwardMatrix(
        matrix1: [Float],
        illuminant1: Float,
        matrix2: [Float],
        illuminant2: Float,
        estimatedTemperature: Float?
    ) -> [Float] {
        let valid1 = matrix1.count >= 9 ? Array(matrix1.prefix(9)) : nil
        let valid2 = matrix2.count >= 9 ? Array(matrix2.prefix(9)) : nil
        guard let valid1 else { return valid2 ?? [] }
        guard let valid2,
              let estimatedTemperature,
              estimatedTemperature.isFinite,
              let temp1 = nominalIlluminantTemperature(illuminant1),
              let temp2 = nominalIlluminantTemperature(illuminant2) else {
            return valid1
        }
        let error1 = abs(log(max(estimatedTemperature, 1) / temp1))
        let error2 = abs(log(max(estimatedTemperature, 1) / temp2))
        return error2 < error1 ? valid2 : valid1
    }

    private static func nominalIlluminantTemperature(_ code: Float) -> Float? {
        switch Int(code.rounded()) {
        case 1, 4, 9: return 5_500
        case 2, 14: return 4_150
        case 3, 17: return 2_856
        case 10: return 6_500
        case 11: return 7_500
        case 12: return 5_700
        case 13: return 5_000
        case 15: return 3_500
        case 18: return 4_874
        case 19: return 6_774
        case 20: return 5_503
        case 21: return 6_504
        case 22: return 7_504
        case 23: return 5_003
        case 24: return 3_200
        default: return nil
        }
    }

    private static func whitePointTemperature(matrix: [Float], asShotNeutral: [Float]) -> Float? {
        guard matrix.count == 9, asShotNeutral.count >= 3,
              asShotNeutral.prefix(3).allSatisfy({ $0.isFinite && $0 > 0 }),
              let inverse = invert3x3(matrix) else {
            return nil
        }
        let xyz = [
            inverse[0] * asShotNeutral[0] + inverse[1] * asShotNeutral[1] + inverse[2] * asShotNeutral[2],
            inverse[3] * asShotNeutral[0] + inverse[4] * asShotNeutral[1] + inverse[5] * asShotNeutral[2],
            inverse[6] * asShotNeutral[0] + inverse[7] * asShotNeutral[1] + inverse[8] * asShotNeutral[2]
        ]
        let sum = xyz.reduce(0, +)
        guard sum.isFinite, sum > 0 else { return nil }
        let x = xyz[0] / sum
        let y = xyz[1] / sum
        let denominator = 0.1858 - y
        guard denominator.isFinite, abs(denominator) > 1e-5 else { return nil }
        let n = (x - 0.3320) / denominator
        let temperature = -449 * n * n * n + 3_525 * n * n - 6_823.3 * n + 5_520.33
        guard temperature.isFinite, temperature >= 1_500, temperature <= 25_000 else { return nil }
        return temperature
    }

    private static func invert3x3(_ m: [Float]) -> [Float]? {
        guard m.count == 9 else { return nil }
        let a = m[0], b = m[1], c = m[2]
        let d = m[3], e = m[4], f = m[5]
        let g = m[6], h = m[7], i = m[8]
        let det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
        guard det.isFinite, abs(det) > 1e-8 else { return nil }
        let s = 1 / det
        return [
            (e * i - f * h) * s, (c * h - b * i) * s, (b * f - c * e) * s,
            (f * g - d * i) * s, (a * i - c * g) * s, (c * d - a * f) * s,
            (d * h - e * g) * s, (b * g - a * h) * s, (a * e - b * d) * s
        ]
    }

    private static func multiply3x3(_ a: [Float], _ b: [Float]) -> [Float] {
        guard a.count == 9, b.count == 9 else { return [1, 0, 0, 0, 1, 0, 0, 0, 1] }
        var out = [Float](repeating: 0, count: 9)
        for row in 0..<3 {
            for column in 0..<3 {
                out[row * 3 + column] =
                    a[row * 3] * b[column] +
                    a[row * 3 + 1] * b[3 + column] +
                    a[row * 3 + 2] * b[6 + column]
            }
        }
        return out
    }
}
