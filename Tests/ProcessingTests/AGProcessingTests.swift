import XCTest
import CoreImage
@testable import OPcamera

final class AGProcessingTests: XCTestCase {
    private let renderer = AGMetalRenderer()
    private let natural = AGNaturalProcessingEngine()

    private func makeGradientRGBA8(width: Int = 64, height: Int = 64) -> CIImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let v = UInt8(Int((Double(x) / Double(width - 1) * 255.0).rounded()))
                let off = (y * width + x) * 4
                bytes[off] = v; bytes[off + 1] = v; bytes[off + 2] = v
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let cg = CGImage(
            width: width, height: height,
            bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
        return CIImage(cgImage: cg)
    }

    func testPureZeroIntensityPreservesImageFaithfully() throws {
        let input = makeGradientRGBA8()
        let out = natural.process(input, mode: .pure, processingIntensity: 0, dynamicRangeLevel: .off)
        let srcBuf = try XCTUnwrap(renderer.renderToRGBA8(input))
        let outBuf = try XCTUnwrap(renderer.renderToRGBA8(out))
        let diffs = zip(srcBuf.bytes, outBuf.bytes).map { abs(Int($0) - Int($1)) }
        let avgDiff = Double(diffs.reduce(0, +)) / Double(diffs.count)
        XCTAssertLessThan(avgDiff, 3.0, "AG Pure 0% with DRE Off should leave pixels minimally modified")
    }

    func testDynamicRangeEnhancerLiftsShadowsAndProtectsHighlights() throws {
        let input = makeGradientRGBA8()
        let off = natural.process(input, mode: .natural, processingIntensity: 25, dynamicRangeLevel: .off)
        let strong = natural.process(input, mode: .natural, processingIntensity: 25, dynamicRangeLevel: .strong)
        let offPx = try XCTUnwrap(renderer.renderToRGBA8(off))
        let strPx = try XCTUnwrap(renderer.renderToRGBA8(strong))

        // Sample dark shadow pixel (x=6, y=32) and bright highlight pixel (x=58, y=32)
        let shadowIdx = (32 * 64 + 6) * 4
        let highlightIdx = (32 * 64 + 58) * 4
        XCTAssertGreaterThan(Int(strPx.bytes[shadowIdx]), Int(offPx.bytes[shadowIdx]), "DRE Strong must lift real shadow pixel values over DRE Off")
        XCTAssertLessThanOrEqual(Int(strPx.bytes[highlightIdx]), Int(offPx.bytes[highlightIdx]) + 2, "DRE Strong must not blow out highlights above DRE Off")
        XCTAssertGreaterThanOrEqual(Int(strPx.bytes[highlightIdx]), 120, "DRE Strong must keep bright highlights intact")
    }

    func testFilmicShoulderCompressesBrightEndSmoothly() {
        let low = AGMath.filmicShoulder(0.18, shoulderStrength: 0.8)
        let mid = AGMath.filmicShoulder(0.55, shoulderStrength: 0.8)
        let hi  = AGMath.filmicShoulder(1.80, shoulderStrength: 0.8)
        XCTAssertLessThan(low, mid)
        XCTAssertLessThan(mid, hi)
        XCTAssertLessThanOrEqual(hi, 1.0)
    }

    func testPhotonLocalToneMapperPreservesExtendedHighlightHeadroom() {
        let mapped = AGNaturalProcessingEngine.localToneMappedLuminance(
            sceneLuminance: 2.2,
            localLuminance: 1.0,
            strength: 0.7
        )
        XCTAssertGreaterThan(mapped, 1.0, "Extended-linear local tone mapping must preserve highlight information above SDR white.")
        XCTAssertLessThan(mapped, 2.2, "Local tone mapping must compress the highlight shoulder.")
        XCTAssertEqual(
            AGNaturalProcessingEngine.localToneMappedLuminance(
                sceneLuminance: 0.4,
                localLuminance: 0.4,
                strength: 0
            ),
            0.4,
            accuracy: 0.0001
        )
    }

    func testProcessingIntensityProducesDistinctOutputLevels() throws {
        let input = makeGradientRGBA8()
        let p0 = natural.process(input, mode: .pure, processingIntensity: 0, dynamicRangeLevel: .off)
        let p100 = natural.process(input, mode: .natural, processingIntensity: 100, dynamicRangeLevel: .light)
        let b0 = try XCTUnwrap(renderer.renderToRGBA8(p0))
        let b100 = try XCTUnwrap(renderer.renderToRGBA8(p100))
        let diff = zip(b0.bytes, b100.bytes).map { abs(Int($0) - Int($1)) }.reduce(0, +)
        XCTAssertGreaterThan(diff, 1000, "Processing intensity 0% vs 100% must produce measurably different pixel output")
    }
}
