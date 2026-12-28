import XCTest
@testable import OPcamera

final class AGPhotonBayerMathTests: XCTestCase {
    func testAllFourCFA2x2Phases() {
        let expected: [(AGBayerCFAPattern, [Int])] = [
            (.rggb, [0, 1, 1, 2]),
            (.bggr, [2, 1, 1, 0]),
            (.grbg, [1, 0, 2, 1]),
            (.gbrg, [1, 2, 0, 1])
        ]

        for (pattern, values) in expected {
            XCTAssertEqual(pattern.colour(atX: 0, y: 0), values[0])
            XCTAssertEqual(pattern.colour(atX: 1, y: 0), values[1])
            XCTAssertEqual(pattern.colour(atX: 0, y: 1), values[2])
            XCTAssertEqual(pattern.colour(atX: 1, y: 1), values[3])
        }
    }

    func testFourteenBitSamplesRespectPaddedRowsAndMaskUnusedBits() {
        // 2×2 little-endian samples with a 6-byte row stride. The last two bytes
        // of each row are padding and must never be interpreted as image pixels.
        let bytes = Data([
            0x10, 0x00, 0xFF, 0xFF, 0xAA, 0xAA,
            0x00, 0x20, 0x00, 0x01, 0xBB, 0xBB
        ])
        let frame = AGBayerRAWBuffer(
            pixelFormatType: 0,
            pattern: .rggb,
            width: 2,
            height: 2,
            bytesPerRow: 6,
            bytes: bytes
        )

        XCTAssertEqual(frame.sample(x: 0, y: 0), 16)
        XCTAssertEqual(frame.sample(x: 1, y: 0), 16_383, "14-bit samples must ignore the two high padding bits")
        XCTAssertEqual(frame.sample(x: 0, y: 1), 8_192)
        XCTAssertEqual(frame.sample(x: 1, y: 1), 256)
        XCTAssertNil(frame.sample(x: -1, y: 0))
        XCTAssertNil(frame.sample(x: 2, y: 0))
    }

    func testDNGBlackAndWhiteLevelsAreGroupedByCFAColour() {
        let levels: [Float] = [64, 32, 32, 48]
        let rggb = AGBayerRAWCalibration.channelLevels(from: levels, pattern: .rggb, fallback: 0)
        XCTAssertEqual(rggb.x, 64, accuracy: 0.001)
        XCTAssertEqual(rggb.y, 32, accuracy: 0.001)
        XCTAssertEqual(rggb.z, 48, accuracy: 0.001)

        let bggr = AGBayerRAWCalibration.channelLevels(from: levels, pattern: .bggr, fallback: 0)
        XCTAssertEqual(bggr.x, 48, accuracy: 0.001)
        XCTAssertEqual(bggr.y, 32, accuracy: 0.001)
        XCTAssertEqual(bggr.z, 64, accuracy: 0.001)
    }

    func testForwardMatrixSelectionUsesClosestCalibrationIlluminant() {
        let daylight = [Float](repeating: 1, count: 9)
        let tungsten = [Float](repeating: 2, count: 9)
        let selected = AGBayerRAWCalibration.preferredForwardMatrix(
            matrix1: daylight,
            illuminant1: 1,
            matrix2: tungsten,
            illuminant2: 3,
            estimatedTemperature: 3_000
        )
        XCTAssertEqual(selected, tungsten)

        let single = AGBayerRAWCalibration.preferredForwardMatrix(
            matrix1: [],
            illuminant1: 1,
            matrix2: tungsten,
            illuminant2: 3,
            estimatedTemperature: nil
        )
        XCTAssertEqual(single, tungsten)
    }

    func testDNGDualIlluminantMatricesInterpolateInReciprocalTemperature() {
        let first = [Float](repeating: 0, count: 9)
        let second = [Float](repeating: 1, count: 9)
        let midpointTemperature: Float = 1 / ((1 / 5_500 + 1 / 2_856) / 2)

        let midpoint = AGBayerRAWCalibration.interpolatedCalibrationMatrix(
            matrix1: first,
            illuminant1: 1,
            matrix2: second,
            illuminant2: 3,
            estimatedTemperature: midpointTemperature
        )
        XCTAssertEqual(midpoint.count, 9)
        XCTAssertEqual(midpoint[0], 0.5, accuracy: 0.002)

        let warmEndpoint = AGBayerRAWCalibration.interpolatedCalibrationMatrix(
            matrix1: first,
            illuminant1: 1,
            matrix2: second,
            illuminant2: 3,
            estimatedTemperature: 2_000
        )
        XCTAssertEqual(warmEndpoint, second)
    }


    func testBlackLevelSubtractionAndWhiteLevelNormalization() {
        XCTAssertEqual(
            AGPhotonBayerMetalProcessor.normalizedSample(raw: 512, blackLevel: 512, whiteLevel: 16_383),
            0,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            AGPhotonBayerMetalProcessor.normalizedSample(raw: 16_383, blackLevel: 512, whiteLevel: 16_383),
            1,
            accuracy: 0.0001
        )
        let midpoint = AGPhotonBayerMetalProcessor.normalizedSample(raw: 8_447, blackLevel: 512, whiteLevel: 16_383)
        XCTAssertEqual(midpoint, 0.5, accuracy: 0.0002)
        XCTAssertEqual(
            AGPhotonBayerMetalProcessor.normalizedSample(raw: 0, blackLevel: 512, whiteLevel: 16_383),
            0,
            accuracy: 0.0001
        )
    }

    func testExposureScaleUsesMeasuredExposureRatio() {
        let scale = AGPhotonBayerMetalProcessor.clampedExposureScale(
            frameExposure: 1.0 / 100.0,
            referenceExposure: 1.0 / 50.0
        )
        XCTAssertEqual(scale ?? 0, 2.0, accuracy: 0.0001)

        let darkerScale = AGPhotonBayerMetalProcessor.clampedExposureScale(
            frameExposure: 1.0 / 25.0,
            referenceExposure: 1.0 / 50.0
        )
        XCTAssertEqual(darkerScale ?? 0, 0.5, accuracy: 0.0001)

        XCTAssertNil(AGPhotonBayerMetalProcessor.clampedExposureScale(0, referenceExposure: 1))
        XCTAssertNil(AGPhotonBayerMetalProcessor.clampedExposureScale(1, referenceExposure: .infinity))
    }

    func testAlignmentRequiresTextureSamplesAndAnUnambiguousBestScore() {
        XCTAssertTrue(AGPhotonBayerMetalProcessor.isConfidentAlignment(
            bestMeanAbsoluteError: 0.04,
            secondBestMeanAbsoluteError: 0.08,
            sampleCount: 128,
            referenceVariance: 0.025
        ))
        XCTAssertFalse(AGPhotonBayerMetalProcessor.isConfidentAlignment(
            bestMeanAbsoluteError: 0.01,
            secondBestMeanAbsoluteError: 0.0102,
            sampleCount: 128,
            referenceVariance: 0.025
        ), "Ambiguous shifts must not be accepted.")
        XCTAssertFalse(AGPhotonBayerMetalProcessor.isConfidentAlignment(
            bestMeanAbsoluteError: 0.01,
            secondBestMeanAbsoluteError: 0.08,
            sampleCount: 128,
            referenceVariance: 0.0001
        ), "Textureless regions must not be treated as a confident alignment.")
        XCTAssertFalse(AGPhotonBayerMetalProcessor.isConfidentAlignment(
            bestMeanAbsoluteError: 0.35,
            secondBestMeanAbsoluteError: 0.50,
            sampleCount: 128,
            referenceVariance: 0.025
        ))
    }

    func testGhostRejectedRatioUsesCandidatePixelDenominator() {
        XCTAssertEqual(
            AGPhotonBayerMetalProcessor.ghostRejectedRatio(
                rejectedSamples: 25,
                width: 10,
                height: 10,
                candidateFrameCount: 2
            ),
            0.125,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            AGPhotonBayerMetalProcessor.ghostRejectedRatio(
                rejectedSamples: 100,
                width: 10,
                height: 10,
                candidateFrameCount: 1
            ),
            0,
            accuracy: 0.0001
        )
    }

    func testRawBracketPlannerKeepsZeroEVCentreAndCapsFrameCount() throws {
        let offsets = try AGCaptureEngine.validatedExposureBracketOffsets(
            frameCount: 9,
            spreadEV: 2.0,
            maxBracketCount: 4,
            requireOddCount: true
        )
        XCTAssertEqual(offsets.count, 3)
        XCTAssertEqual(offsets[1], 0, accuracy: 0.0001)
        XCTAssertEqual(offsets[0], -2, accuracy: 0.0001)
        XCTAssertEqual(offsets[offsets.count - 1], 2, accuracy: 0.0001)
    }

    func testRawBracketPlannerRejectsUnsupportedOrEvenOnlyCapacity() {
        XCTAssertThrowsError(try AGCaptureEngine.validatedExposureBracketOffsets(
            frameCount: 3,
            spreadEV: 2,
            maxBracketCount: 0,
            requireOddCount: true
        ))
        XCTAssertThrowsError(try AGCaptureEngine.validatedExposureBracketOffsets(
            frameCount: 3,
            spreadEV: 2,
            maxBracketCount: 2,
            requireOddCount: true
        ))
    }

    func testProcessedBracketPlannerAllowsTwoFramesWhenThatIsTheLimit() throws {
        let offsets = try AGCaptureEngine.validatedExposureBracketOffsets(
            frameCount: 5,
            spreadEV: 1.5,
            maxBracketCount: 2,
            requireOddCount: false
        )
        XCTAssertEqual(offsets.count, 2)
        XCTAssertEqual(offsets[0], -1.5, accuracy: 0.0001)
        XCTAssertEqual(offsets[1], 1.5, accuracy: 0.0001)
    }
}
