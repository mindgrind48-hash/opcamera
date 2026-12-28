import XCTest
@testable import OPcamera

final class AGCaptureConfigTests: XCTestCase {
    func testBracketEVOffsetsAreSymmetric() {
        let three = AGMath.bracketEVOffsets(count: 3, spreadEV: 2.0)
        XCTAssertEqual(three, [-2.0, 0.0, 2.0])
        let five = AGMath.bracketEVOffsets(count: 5, spreadEV: 2.0)
        XCTAssertEqual(five, [-2.0, -1.0, 0.0, 1.0, 2.0])
    }

    func testAspectRatioCropRect() {
        let r = AGMath.aspectCropRect(for: CGSize(width: 4000, height: 3000), aspectRatio: 1.0)
        XCTAssertEqual(r.width, 3000, accuracy: 0.5)
        XCTAssertEqual(r.height, 3000, accuracy: 0.5)
        XCTAssertEqual(r.origin.x, 500, accuracy: 0.5)
    }

    func testRenderConfigurationCodableRoundTrip() throws {
        var cfg = AGRenderConfiguration.naturalDefault
        cfg.processingIntensity = 25
        cfg.style.look = .agGoldenHour
        cfg.beauty.isEnabled = true
        cfg.beauty.skinSmoothing = 0.42
        let data = try JSONEncoder().encode(cfg)
        let decoded = try JSONDecoder().decode(AGRenderConfiguration.self, from: data)
        XCTAssertEqual(cfg, decoded)
    }

    func testFullFrameMetalTextureBudgetRejectsOversizedImages() {
        XCTAssertTrue(AGMetalRenderer.isWithinPixelBudget(width: 1000, height: 1000, maximumPixels: 1_500_000))
        XCTAssertFalse(AGMetalRenderer.isWithinPixelBudget(width: 4000, height: 3000, maximumPixels: 1_500_000))
        XCTAssertFalse(AGMetalRenderer.isWithinPixelBudget(width: 0, height: 3000, maximumPixels: 1_500_000))
        XCTAssertFalse(AGMetalRenderer.isWithinPixelBudget(width: Int.max, height: 2, maximumPixels: Int.max))
    }

    func testThermalScaleDegradesGracefully() {
        XCTAssertEqual(AGMetalRenderer.thermalPreviewScale(for: .nominal), 1.0)
        XCTAssertLessThan(AGMetalRenderer.thermalPreviewScale(for: .serious), AGMetalRenderer.thermalPreviewScale(for: .fair))
        XCTAssertLessThan(AGMetalRenderer.thermalPreviewScale(for: .critical), AGMetalRenderer.thermalPreviewScale(for: .serious))
    }
}
