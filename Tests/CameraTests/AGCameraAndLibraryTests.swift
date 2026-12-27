import XCTest
@testable import OPcamera

final class AGCameraAndLibraryTests: XCTestCase {
    func testShutterAndEVFormatting() {
        XCTAssertEqual(AGMath.formatShutterDuration(1.0 / 125.0), "1/125")
        XCTAssertEqual(AGMath.formatShutterDuration(0.8), "0.8\"")
        XCTAssertEqual(AGMath.formatEV(0.0), "0.0")
        XCTAssertEqual(AGMath.formatEV(0.7), "+0.7")
        XCTAssertEqual(AGMath.formatEV(-1.3), "-1.3")
    }

    func testHistogramAnalyzerDetectsClippingAndMean() {
        let analyzer = AGMonitoringAnalyzer(binCount: 32)
        // 4 white pixels (clipped), 4 black pixels (clipped), 8 mid-grey (128)
        var bytes = [UInt8]()
        for _ in 0..<4 { bytes.append(contentsOf: [255, 255, 255, 255]) }
        for _ in 0..<4 { bytes.append(contentsOf: [0, 0, 0, 255]) }
        for _ in 0..<8 { bytes.append(contentsOf: [128, 128, 128, 255]) }
        let hist = analyzer.analyzeRGBA8(bytes, width: 4, height: 4)
        XCTAssertEqual(hist.highlightClipPercent, 25.0, accuracy: 0.5)
        XCTAssertEqual(hist.shadowClipPercent, 25.0, accuracy: 0.5)
        XCTAssertEqual(hist.meanLuminance, 0.5, accuracy: 0.03)
    }

    func testLongExposureCrowdRemovalAndLightTrails() {
        let bg = makeSolid(count: 16, val: 60)
        var walker = bg
        walker[0] = 240; walker[1] = 240; walker[2] = 240
        let crowd = AGLongExposureEngine.accumulateRGBA8(frames: [bg, bg, walker], width: 4, height: 4, mode: .crowdRemoval)
        XCTAssertEqual(crowd[0], 60, "Median crowd removal should erase single-frame moving outlier")

        let trails = AGLongExposureEngine.accumulateRGBA8(frames: [bg, bg, walker], width: 4, height: 4, mode: .lightTrails)
        XCTAssertEqual(trails[0], 240, "Light trails max stacking should preserve bright streak")
    }

    func testPanoramaStitchExpandsCanvasAndBlendsOverlap() {
        let f1 = (bytes: makeSolid(count: 16 * 16, val: 100), width: 16, height: 16)
        let f2 = (bytes: makeSolid(count: 16 * 16, val: 200), width: 16, height: 16)
        let stitched = AGPanoramaEngine.stitchRGBA8Frames([f1, f2], offsets: [.zero, CGPoint(x: 8, y: 0)])
        XCTAssertEqual(stitched.width, 24)
        XCTAssertEqual(stitched.height, 16)
        let overlapMid = Int(stitched.bytes[(8 * 24 + 12) * 4])
        XCTAssertGreaterThan(overlapMid, 110)
        XCTAssertLessThan(overlapMid, 190)
    }

    func testFocusStackSelectsSharpFrameRegion() {
        let w = 8, h = 8
        let flat = makeSolid(count: w * h, val: 120)
        var sharp = flat
        sharp[(4 * w + 4) * 4] = 250
        sharp[(4 * w + 4) * 4 + 1] = 250
        sharp[(4 * w + 4) * 4 + 2] = 250
        let stacked = AGPanoramaEngine.focusStackRGBA8([flat, sharp], width: w, height: h)
        XCTAssertEqual(stacked[(4 * w + 4) * 4], 250, "Focus stacker should select highest Laplacian sharpness frame")
    }

    private func makeSolid(count: Int, val: UInt8) -> [UInt8] {
        var b = [UInt8](repeating: 255, count: count * 4)
        for i in 0..<count {
            let off = i * 4
            b[off] = val; b[off + 1] = val; b[off + 2] = val
        }
        return b
    }
}
