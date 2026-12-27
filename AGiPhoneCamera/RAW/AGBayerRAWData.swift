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
    public var whiteBalanceGains: SIMD3<Float>
    /// Row-major camera-linear RGB to extended-linear Display P3 matrix.
    public var cameraToDisplayP3: [Float]
    public var hasDNGColourCalibration: Bool

    public init(
        blackLevel: Float = 0,
        whiteLevel: Float = 16_383,
        whiteBalanceGains: SIMD3<Float> = SIMD3<Float>(1, 1, 1),
        cameraToDisplayP3: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1],
        hasDNGColourCalibration: Bool = false
    ) {
        self.blackLevel = blackLevel.isFinite ? max(0, blackLevel) : 0
        self.whiteLevel = whiteLevel.isFinite ? min(16_383, max(1, whiteLevel)) : 16_383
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

    public static func read(from dngData: Data?) -> AGBayerRAWCalibration {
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
        let colorMatrix = numbers(kCGImagePropertyDNGColorMatrix1)

        let black = blackValues.isEmpty ? 0 : blackValues.reduce(0, +) / Float(blackValues.count)
        let white = whiteValues.first ?? 16_383
        var gains = SIMD3<Float>(1, 1, 1)
        if neutral.count >= 3,
           neutral[0] > 0, neutral[1] > 0, neutral[2] > 0 {
            let raw = SIMD3<Float>(1 / neutral[0], 1 / neutral[1], 1 / neutral[2])
            let green = max(raw.y, 0.0001)
            gains = SIMD3<Float>(raw.x / green, 1, raw.z / green)
        }

        var cameraToP3 = [Float](repeating: 0, count: 9)
        var calibrated = false
        if colorMatrix.count >= 9,
           let cameraToXYZ = invert3x3(Array(colorMatrix.prefix(9))) {
            // DNG ColorMatrix1 maps XYZ D50 to camera-native RGB. Invert it, adapt
            // XYZ D50 to D65, then convert XYZ D65 to linear Display P3.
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
            whiteBalanceGains: gains,
            cameraToDisplayP3: calibrated ? cameraToP3 : [1, 0, 0, 0, 1, 0, 0, 0, 1],
            hasDNGColourCalibration: calibrated
        )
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
