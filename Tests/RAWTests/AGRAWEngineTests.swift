import XCTest
@testable import OPcamera

final class AGRAWEngineTests: XCTestCase {
    func testPureVsNaturalRAWSettings() {
        let pure = AGRAWDevelopmentSettings.forPure(intensity: 0)
        let natural = AGRAWDevelopmentSettings.forNatural(intensity: 50)
        XCTAssertEqual(pure.sharpness, 0.0)
        XCTAssertEqual(pure.luminanceNoiseReduction, 0.0)
        XCTAssertGreaterThan(pure.highlightRecoveryBoost, natural.highlightRecoveryBoost)
        XCTAssertGreaterThan(natural.sharpness, pure.sharpness)
    }

    func testWhiteBalanceKelvinMath() {
        let neutral = AGMath.whiteBalanceRGBMultipliers(temperatureKelvin: 6500, tint: 0)
        let warm = AGMath.whiteBalanceRGBMultipliers(temperatureKelvin: 3200, tint: 0)
        let cool = AGMath.whiteBalanceRGBMultipliers(temperatureKelvin: 9000, tint: 0)
        XCTAssertEqual(neutral.r, neutral.b, accuracy: 0.08)
        XCTAssertGreaterThan(cool.r, warm.r, "Cooler compensation target yields higher red multiplier relative to tungsten")
    }
}
