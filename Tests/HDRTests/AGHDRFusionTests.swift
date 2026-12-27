import XCTest
@testable import OPcamera

final class AGHDRFusionTests: XCTestCase {
    func testPhotonHDRExposureCompensationUsesReferenceMinusFrameBias() {
        XCTAssertEqual(
            AGPhotonHDRFusionEngine.exposureCompensationEV(frameExposureBias: 2.0, referenceExposureBias: 0.0),
            -2.0,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            AGPhotonHDRFusionEngine.exposureCompensationEV(frameExposureBias: -2.0, referenceExposureBias: 0.0),
            2.0,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            AGPhotonHDRFusionEngine.exposureCompensationEV(frameExposureBias: 1.0, referenceExposureBias: 0.5),
            -0.5,
            accuracy: 0.0001
        )
    }

    func testPhotonHDRExposureCompensationUsesMeasuredShutterAndISO() {
        // The frame was captured one stop darker than the reference (half the exposure product),
        // so normalization must raise it by +1 EV.
        XCTAssertEqual(
            AGPhotonHDRFusionEngine.exposureCompensationEV(
                frameExposureTimeSeconds: 1.0 / 100.0,
                frameISO: 100,
                referenceExposureTimeSeconds: 1.0 / 50.0,
                referenceISO: 100
            ),
            1.0,
            accuracy: 0.0001
        )

        // The frame was captured one stop brighter, so normalization must lower it by -1 EV.
        XCTAssertEqual(
            AGPhotonHDRFusionEngine.exposureCompensationEV(
                frameExposureTimeSeconds: 1.0 / 25.0,
                frameISO: 100,
                referenceExposureTimeSeconds: 1.0 / 50.0,
                referenceISO: 100
            ),
            -1.0,
            accuracy: 0.0001
        )

        XCTAssertNil(
            AGPhotonHDRFusionEngine.exposureCompensationEV(
                frameExposureTimeSeconds: 0,
                frameISO: 100,
                referenceExposureTimeSeconds: 1.0 / 50.0,
                referenceISO: 100
            )
        )
    }

    func testHDRStrategyPreservesLegacySmartHDRSelection() {
        var config = AGRenderConfiguration()
        config.processingMode = .smartHDR
        XCTAssertEqual(config.resolvedHDRCaptureStrategy, .opcamera)

        config.processingMode = .natural
        XCTAssertEqual(config.resolvedHDRCaptureStrategy, .appleNative)

        config.hdrCaptureStrategy = .photonRaw
        XCTAssertEqual(config.resolvedHDRCaptureStrategy, .photonRaw)
    }

    func testLegacyRenderConfigurationDecodesWithoutHDRStrategyKey() throws {
        let encoded = try JSONEncoder().encode(AGRenderConfiguration())
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "hdrCaptureStrategy")
        let legacyData = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(AGRenderConfiguration.self, from: legacyData)
        XCTAssertEqual(decoded.resolvedHDRCaptureStrategy, .appleNative)
    }

    func testMultiFrameFusionRecoversHighlightsAndShadowsSimultaneously() {
        let w = 16, h = 16
        let count = w * h
        // Left half = dark shadow region, Right half = bright sky region
        // Frame 0 (underexposed -2EV): shadow crushed (5), sky well-exposed (135)
        // Frame 1 (mid 0EV): shadow dim (40), sky blown (252)
        // Frame 2 (overexposed +2EV): shadow well-exposed (125), sky clipped (255)
        var f0 = [UInt8](repeating: 255, count: count * 4)
        var f1 = [UInt8](repeating: 255, count: count * 4)
        var f2 = [UInt8](repeating: 255, count: count * 4)

        for y in 0..<h {
            for x in 0..<w {
                let off = (y * w + x) * 4
                let isRight = x >= w / 2
                let v0: UInt8 = isRight ? 135 : 5
                let v1: UInt8 = isRight ? 252 : 40
                let v2: UInt8 = isRight ? 255 : 125
                for c in 0..<3 { f0[off + c] = v0; f1[off + c] = v1; f2[off + c] = v2 }
            }
        }

        var opts = AGHDRFusionOptions(level: .medium)
        opts.enableGhostRejection = false
        let result = AGHDRFusionEngine.fuseRGBA8Buffers([f0, f1, f2], referenceIndex: 1, width: w, height: h, options: opts)

        let shadowOut = Int(result.bytes[(8 * w + 2) * 4])
        let skyOut = Int(result.bytes[(8 * w + 13) * 4])

        XCTAssertGreaterThan(shadowOut, 75, "Fused image should pull well-exposed shadow detail from +2EV frame")
        XCTAssertLessThan(skyOut, 210, "Fused image should pull unclipped sky detail from -2EV frame")
    }

    func testGhostRejectionReducesMovingOutlierInfluence() {
        let w = 16, h = 16
        let count = w * h
        // Static mid-grey scene (128), with a localized moving bright ghost object (250) in frame 2 only
        let f0 = makeSolid(count: count, val: 120)
        let f1 = makeSolid(count: count, val: 128)
        var f2 = makeSolid(count: count, val: 128)
        for y in 2..<6 {
            for x in 2..<6 {
                let off = (y * w + x) * 4
                f2[off] = 250; f2[off + 1] = 250; f2[off + 2] = 250
            }
        }
        var opts = AGHDRFusionOptions(level: .medium)
        opts.enableGhostRejection = true
        let withGhost = AGHDRFusionEngine.fuseRGBA8Buffers([f0, f1, f2], referenceIndex: 1, width: w, height: h, options: opts)
        XCTAssertGreaterThan(withGhost.ghostRatio, 0.0, "Localized moving ghost must be detected")
        let ghostPx = Int(withGhost.bytes[(3 * w + 3) * 4])
        XCTAssertLessThan(ghostPx, 150, "Rejected ghost pixel should remain near static reference luminance")
    }

    func testFusionOptionsWithZeroOrNonFiniteSigmaRemainFinite() {
        let w = 8
        let h = 8
        let a = makeSolid(count: w * h, val: 96)
        let b = makeSolid(count: w * h, val: 128)
        var options = AGHDRFusionOptions(level: .medium)
        options.wellExposedSigma = 0
        options.ghostThreshold = .nan

        let result = AGHDRFusionEngine.fuseRGBA8Buffers(
            [a, b],
            referenceIndex: 0,
            width: w,
            height: h,
            options: options
        )
        XCTAssertEqual(result.bytes.count, w * h * 4)
        XCTAssertTrue(result.bytes.allSatisfy { $0 <= 255 })
    }

    func testFusionRejectsTruncatedBuffersWithoutIndexingPastEnd() {
        let result = AGHDRFusionEngine.fuseRGBA8Buffers(
            [[0, 0, 0, 255]],
            referenceIndex: 0,
            width: 16,
            height: 16,
            options: AGHDRFusionOptions(level: .medium)
        )
        XCTAssertTrue(result.bytes.isEmpty)
        XCTAssertEqual(result.ghostRatio, 0)
    }

    private func makeSolid(count: Int, val: UInt8) -> [UInt8] {
        var bytes = [UInt8](repeating: 255, count: count * 4)
        for i in 0..<count {
            let off = i * 4
            bytes[off] = val; bytes[off + 1] = val; bytes[off + 2] = val
        }
        return bytes
    }
}
