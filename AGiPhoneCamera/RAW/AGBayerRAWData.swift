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

        let subIFD = Self.parseDNGSubIFDTags(from: dngData)
        let blackValues = !numbers(kCGImagePropertyDNGBlackLevel).isEmpty ? numbers(kCGImagePropertyDNGBlackLevel) : subIFD.blackLevel
        let whiteValues = !numbers(kCGImagePropertyDNGWhiteLevel).isEmpty ? numbers(kCGImagePropertyDNGWhiteLevel) : subIFD.whiteLevel
        let neutral = !numbers(kCGImagePropertyDNGAsShotNeutral).isEmpty ? numbers(kCGImagePropertyDNGAsShotNeutral) : subIFD.asShotNeutral
        let colorMatrix1 = !numbers(kCGImagePropertyDNGColorMatrix1).isEmpty ? numbers(kCGImagePropertyDNGColorMatrix1) : subIFD.colorMatrix1
        let colorMatrix2 = !numbers(kCGImagePropertyDNGColorMatrix2).isEmpty ? numbers(kCGImagePropertyDNGColorMatrix2) : subIFD.colorMatrix2
        let forwardMatrix1 = !numbers(kCGImagePropertyDNGForwardMatrix1).isEmpty ? numbers(kCGImagePropertyDNGForwardMatrix1) : subIFD.forwardMatrix1
        let forwardMatrix2 = !numbers(kCGImagePropertyDNGForwardMatrix2).isEmpty ? numbers(kCGImagePropertyDNGForwardMatrix2) : subIFD.forwardMatrix2
        let illuminant1 = numbers(kCGImagePropertyDNGCalibrationIlluminant1).first ?? subIFD.illuminant1 ?? 0
        let illuminant2 = numbers(kCGImagePropertyDNGCalibrationIlluminant2).first ?? subIFD.illuminant2 ?? 0

        let blackByColor = channelLevels(from: blackValues, pattern: cfaPattern, fallback: 0)
        let whiteByColor = channelLevels(from: whiteValues, pattern: cfaPattern, fallback: 16_383)
        let black = (blackByColor.x + blackByColor.y + blackByColor.z) / 3
        let white = (whiteByColor.x + whiteByColor.y + whiteByColor.z) / 3
        let whitePointReferenceMatrix = colorMatrix1.count >= 9 ? Array(colorMatrix1.prefix(9)) : colorMatrix2
        let estimatedTemperature = whitePointTemperature(matrix: whitePointReferenceMatrix, asShotNeutral: neutral)
        let colorMatrix = Self.interpolatedCalibrationMatrix(
            matrix1: colorMatrix1,
            illuminant1: illuminant1,
            matrix2: colorMatrix2,
            illuminant2: illuminant2,
            estimatedTemperature: estimatedTemperature
        )
        let forwardMatrix = Self.interpolatedCalibrationMatrix(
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
            // DNG ColorMatrix maps XYZ D50 to camera-native RGB; invert and normalize rows so
            // white-balanced [1, 1, 1] maps to exact D50 white [0.96422, 1.0, 0.82521] (zero pink cast).
            if colorMatrix.count >= 9, let inv = invert3x3(Array(colorMatrix.prefix(9))) {
                cameraToXYZD50 = Self.normalizeRowsToD50White(inv)
            } else {
                cameraToXYZD50 = nil
            }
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

    static func interpolatedCalibrationMatrix(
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
              let temperature1 = nominalIlluminantTemperature(illuminant1),
              let temperature2 = nominalIlluminantTemperature(illuminant2) else {
            return valid1
        }

        // DNG dual-illuminant profiles interpolate in reciprocal colour temperature
        // (mired space), not linearly in Kelvin.
        let mired1 = 1.0 / temperature1
        let mired2 = 1.0 / temperature2
        let miredTarget = 1.0 / max(estimatedTemperature, 1)
        let denominator = mired2 - mired1
        guard denominator.isFinite, abs(denominator) > 1e-8 else { return valid1 }
        let weight2 = min(max((miredTarget - mired1) / denominator, 0), 1)
        return zip(valid1, valid2).map { first, second in
            first + (second - first) * weight2
        }
    }

    private static func nominalIlluminantTemperature(_ code: Float) -> Float? {
        switch Int(code.rounded()) {
        case 1, 4, 9: return 5_500
        case 2, 14: return 4_150
        case 3, 17: return 2_856
        case 10: return 6_500
        case 11: return 7_500
        case 12: return 6_500
        case 13: return 5_000
        case 15: return 3_500
        case 16: return 3_200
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

    private static func normalizeRowsToD50White(_ m: [Float]) -> [Float] {
        guard m.count == 9 else { return m }
        let d50: [Float] = [0.96422, 1.00000, 0.82521]
        var out = m
        for row in 0..<3 {
            let sum = m[row * 3] + m[row * 3 + 1] + m[row * 3 + 2]
            guard sum.isFinite, abs(sum) > 1e-5 else { return m }
            let scale = d50[row] / sum
            out[row * 3] *= scale
            out[row * 3 + 1] *= scale
            out[row * 3 + 2] *= scale
        }
        return out
    }

    private struct DNGSubIFDTags {
        var blackLevel: [Float] = []
        var whiteLevel: [Float] = []
        var asShotNeutral: [Float] = []
        var colorMatrix1: [Float] = []
        var colorMatrix2: [Float] = []
        var forwardMatrix1: [Float] = []
        var forwardMatrix2: [Float] = []
        var illuminant1: Float? = nil
        var illuminant2: Float? = nil
    }

    /// Walks TIFF IFD0 and SubIFDs (tag 0x014A) directly so iPhone DNG BlackLevel (0xC61A)
    /// and WhiteLevel (0xC61D) are never missed when ImageIO omits SubIFD tags.
    private static func parseDNGSubIFDTags(from data: Data) -> DNGSubIFDTags {
        var result = DNGSubIFDTags()
        guard data.count >= 8 else { return result }
        let littleEndian: Bool
        if data[0] == 0x49 && data[1] == 0x49 {
            littleEndian = true
        } else if data[0] == 0x4D && data[1] == 0x4D {
            littleEndian = false
        } else {
            return result
        }

        func u16(_ offset: Int) -> UInt16? {
            guard offset >= 0, offset + 2 <= data.count else { return nil }
            let b0 = UInt16(data[offset]), b1 = UInt16(data[offset + 1])
            return littleEndian ? (b0 | (b1 << 8)) : ((b0 << 8) | b1)
        }
        func u32(_ offset: Int) -> UInt32? {
            guard offset >= 0, offset + 4 <= data.count else { return nil }
            let b0 = UInt32(data[offset]), b1 = UInt32(data[offset + 1])
            let b2 = UInt32(data[offset + 2]), b3 = UInt32(data[offset + 3])
            return littleEndian
                ? (b0 | (b1 << 8) | (b2 << 16) | (b3 << 24))
                : ((b0 << 24) | (b1 << 16) | (b2 << 8) | b3)
        }
        func readFloats(type: UInt16, count: Int, valueFieldOffset: Int) -> [Float] {
            guard count > 0, count <= 16 else { return [] }
            let unitSize: Int
            switch type {
            case 3: unitSize = 2       // SHORT
            case 4, 13: unitSize = 4   // LONG / IFD
            case 5, 10: unitSize = 8   // RATIONAL / SRATIONAL
            case 11: unitSize = 4      // FLOAT
            case 12: unitSize = 8      // DOUBLE
            default: return []
            }
            let totalBytes = count * unitSize
            let baseOffset: Int
            if totalBytes <= 4 {
                baseOffset = valueFieldOffset
            } else {
                guard let ptr = u32(valueFieldOffset) else { return [] }
                baseOffset = Int(ptr)
            }
            guard baseOffset >= 0, baseOffset + totalBytes <= data.count else { return [] }
            var vals: [Float] = []
            vals.reserveCapacity(count)
            for i in 0..<count {
                let off = baseOffset + i * unitSize
                switch type {
                case 3:
                    if let v = u16(off) { vals.append(Float(v)) }
                case 4, 13:
                    if let v = u32(off) { vals.append(Float(v)) }
                case 5:
                    if let n = u32(off), let d = u32(off + 4), d != 0 {
                        vals.append(Float(Double(n) / Double(d)))
                    }
                case 10:
                    if let n = u32(off), let d = u32(off + 4) {
                        let sn = Int32(bitPattern: n), sd = Int32(bitPattern: d)
                        if sd != 0 { vals.append(Float(Double(sn) / Double(sd))) }
                    }
                case 11:
                    if let bits = u32(off) { vals.append(Float(bitPattern: bits)) }
                case 12:
                    if let hi = u32(off), let lo = u32(off + 4) {
                        let bits = littleEndian
                            ? (UInt64(hi) | (UInt64(lo) << 32))
                            : ((UInt64(hi) << 32) | UInt64(lo))
                        vals.append(Float(Double(bitPattern: bits)))
                    }
                default:
                    break
                }
            }
            return vals
        }

        guard let firstIFD = u32(4) else { return result }
        var queue: [Int] = [Int(firstIFD)]
        var visited: Set<Int> = []
        var steps = 0
        while let ifdOffset = queue.first, steps < 16 {
            queue.removeFirst()
            steps += 1
            guard !visited.contains(ifdOffset),
                  let entryCount = u16(ifdOffset) else { continue }
            visited.insert(ifdOffset)
            let count = min(Int(entryCount), 256)
            for idx in 0..<count {
                let entryOff = ifdOffset + 2 + idx * 12
                guard let tag = u16(entryOff),
                      let type = u16(entryOff + 2),
                      let valCount = u32(entryOff + 4) else { break }
                let valOff = entryOff + 8
                switch tag {
                case 0x014A: // SubIFDs
                    let offsets = readFloats(type: type, count: Int(valCount), valueFieldOffset: valOff)
                    for o in offsets {
                        let io = Int(o)
                        if io > 0 && io < data.count && !visited.contains(io) { queue.append(io) }
                    }
                case 0xC61A: // BlackLevel
                    let v = readFloats(type: type, count: Int(valCount), valueFieldOffset: valOff)
                    if !v.isEmpty { result.blackLevel = v }
                case 0xC61D: // WhiteLevel
                    let v = readFloats(type: type, count: Int(valCount), valueFieldOffset: valOff)
                    if !v.isEmpty { result.whiteLevel = v }
                case 0xC628: // AsShotNeutral
                    let v = readFloats(type: type, count: Int(valCount), valueFieldOffset: valOff)
                    if v.count >= 3 && result.asShotNeutral.isEmpty { result.asShotNeutral = v }
                case 0xC621: // ColorMatrix1
                    let v = readFloats(type: type, count: Int(valCount), valueFieldOffset: valOff)
                    if v.count >= 9 && result.colorMatrix1.isEmpty { result.colorMatrix1 = v }
                case 0xC622: // ColorMatrix2
                    let v = readFloats(type: type, count: Int(valCount), valueFieldOffset: valOff)
                    if v.count >= 9 && result.colorMatrix2.isEmpty { result.colorMatrix2 = v }
                case 0xC714: // ForwardMatrix1
                    let v = readFloats(type: type, count: Int(valCount), valueFieldOffset: valOff)
                    if v.count >= 9 && result.forwardMatrix1.isEmpty { result.forwardMatrix1 = v }
                case 0xC715: // ForwardMatrix2
                    let v = readFloats(type: type, count: Int(valCount), valueFieldOffset: valOff)
                    if v.count >= 9 && result.forwardMatrix2.isEmpty { result.forwardMatrix2 = v }
                case 0xC65A: // CalibrationIlluminant1
                    let v = readFloats(type: type, count: Int(valCount), valueFieldOffset: valOff)
                    if let f = v.first, result.illuminant1 == nil { result.illuminant1 = f }
                case 0xC65B: // CalibrationIlluminant2
                    let v = readFloats(type: type, count: Int(valCount), valueFieldOffset: valOff)
                    if let f = v.first, result.illuminant2 == nil { result.illuminant2 = f }
                default:
                    break
                }
            }
            if let nextIFD = u32(ifdOffset + 2 + Int(entryCount) * 12), nextIFD > 0, Int(nextIFD) < data.count {
                queue.append(Int(nextIFD))
            }
        }
        return result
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
