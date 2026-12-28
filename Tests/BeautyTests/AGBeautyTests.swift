import XCTest
import CoreImage
@testable import OPcamera

final class AGBeautyTests: XCTestCase {
    private let renderer = AGMetalRenderer()
    private lazy var beauty = AGBeautyEngine(renderer: renderer)

    func testSkinToneProbabilityAcceptsDiverseSkinAndRejectsBlueSky() {
        let lightSkin = AGMath.skinToneProbability(r: 0.88, g: 0.72, b: 0.62)
        let warmBrownSkin = AGMath.skinToneProbability(r: 0.62, g: 0.43, b: 0.31)
        let deepSkin = AGMath.skinToneProbability(r: 0.34, g: 0.22, b: 0.16)
        let blueSky = AGMath.skinToneProbability(r: 0.20, g: 0.55, b: 0.92)
        XCTAssertGreaterThan(lightSkin, 0.4)
        XCTAssertGreaterThan(warmBrownSkin, 0.4)
        XCTAssertGreaterThan(deepSkin, 0.25)
        XCTAssertLessThan(blueSky, 0.05)
    }

    func testSkinSmoothingReducesNoiseInMaskedSkinWhileLeavingProtectedAreaUntouched() throws {
        let w = 64, h = 64
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        // Checkerboard micro-texture on warm skin tone
        for y in 0..<h {
            for x in 0..<w {
                let delta: Int = ((x + y) % 2 == 0) ? 18 : -18
                let off = (y * w + x) * 4
                bytes[off]     = UInt8(AGMath.clamp(210 + delta, min: 0, max: 255))
                bytes[off + 1] = UInt8(AGMath.clamp(162 + delta, min: 0, max: 255))
                bytes[off + 2] = UInt8(AGMath.clamp(134 + delta, min: 0, max: 255))
            }
        }
        let cg = makeCG(bytes: bytes, w: w, h: h)
        let input = CIImage(cgImage: cg)

        // Mask: LEFT half white (skin editable), RIGHT half black (protected eyes/lips/hair!)
        var maskBytes = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                maskBytes[y * w + x] = x < w / 2 ? 255 : 0
            }
        }
        let maskCG = CGImage(
            width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: CGDataProvider(data: Data(maskBytes) as CFData)!,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
        let maskCI = CIImage(cgImage: maskCG)

        var settings = AGBeautySettings()
        settings.isEnabled = true
        settings.skinSmoothing = 0.9
        settings.skinTexture = 0.1
        settings.detailRestoration = 0.0

        let out = beauty.apply(input, settings: settings, skinMask: maskCI)
        let outBuf = try XCTUnwrap(renderer.renderToRGBA8(out))

        let leftVariance = variance(outBuf.bytes, w: w, xRange: 4..<24, yRange: 10..<54)
        let rightVariance = variance(outBuf.bytes, w: w, xRange: 40..<60, yRange: 10..<54)

        XCTAssertLessThan(leftVariance, rightVariance * 0.5, "Masked skin region must be smoothed while protected region stays crisp")

        // The exact same masked smoothing must also execute in the live-preview path.
        let liveOut = beauty.apply(input, settings: settings, skinMask: maskCI, isLivePreview: true)
        let liveBuf = try XCTUnwrap(renderer.renderToRGBA8(liveOut))
        let liveLeftVariance = variance(liveBuf.bytes, w: w, xRange: 4..<24, yRange: 10..<54)
        let liveRightVariance = variance(liveBuf.bytes, w: w, xRange: 40..<60, yRange: 10..<54)
        XCTAssertLessThan(liveLeftVariance, liveRightVariance * 0.5, "Live preview must apply skin smoothing inside the mask")
    }

    func testHairMatteOverridesOverlappingSkinMask() throws {
        let w = 64, h = 64
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let delta: Int = ((x + y) % 2 == 0) ? 20 : -20
                let off = (y * w + x) * 4
                bytes[off] = UInt8(AGMath.clamp(210 + delta, min: 0, max: 255))
                bytes[off + 1] = UInt8(AGMath.clamp(162 + delta, min: 0, max: 255))
                bytes[off + 2] = UInt8(AGMath.clamp(134 + delta, min: 0, max: 255))
            }
        }
        let input = CIImage(cgImage: makeCG(bytes: bytes, w: w, h: h))
        let whiteMaskBytes = [UInt8](repeating: 255, count: w * h)
        let hairMaskBytes = (0..<(w * h)).map { index -> UInt8 in
            let x = index % w
            return x >= w / 2 ? 255 : 0
        }
        func makeMask(_ values: [UInt8]) -> CIImage {
            let cg = CGImage(
                width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: CGDataProvider(data: Data(values) as CFData)!,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent
            )!
            return CIImage(cgImage: cg)
        }

        var settings = AGBeautySettings()
        settings.isEnabled = true
        settings.skinSmoothing = 0.95
        settings.skinTexture = 0.0
        settings.detailRestoration = 0.0

        let result = beauty.apply(
            input,
            settings: settings,
            skinMask: makeMask(whiteMaskBytes),
            hairMask: makeMask(hairMaskBytes)
        )
        let inputPixels = try XCTUnwrap(renderer.renderToRGBA8(input))
        let outputPixels = try XCTUnwrap(renderer.renderToRGBA8(result))
        let leftVariance = variance(outputPixels.bytes, w: w, xRange: 4..<24, yRange: 8..<56)
        let rightVariance = variance(outputPixels.bytes, w: w, xRange: 40..<60, yRange: 8..<56)
        let originalRightVariance = variance(inputPixels.bytes, w: w, xRange: 40..<60, yRange: 8..<56)

        XCTAssertLessThan(leftVariance, originalRightVariance * 0.8, "Skin should be smoothed outside the hair matte.")
        XCTAssertEqual(rightVariance, originalRightVariance, accuracy: 0.5, "Hair pixels must remain unchanged even when the skin matte overlaps them.")
    }

    func testGCamStylePresetEnablesOriginalSkinProcessingWithTextureProtection() {
        var settings = AGBeautySettings()
        settings.apply(preset: .gcam)

        XCTAssertEqual(settings.retouchPreset, .gcam)
        XCTAssertTrue(settings.isEnabled)
        XCTAssertTrue(settings.hasActiveEffect)
        XCTAssertGreaterThan(settings.skinSmoothing, 0.6)
        XCTAssertGreaterThan(settings.skinTexture, settings.skinSmoothing)
        XCTAssertGreaterThan(settings.detailRestoration, 0.8)

        settings.apply(preset: .off)
        XCTAssertFalse(settings.isEnabled)
        XCTAssertFalse(settings.hasActiveEffect)
    }

    func testAppleSoftSkinPresetLeavesLocalBeautyPipelineDisabled() {
        var settings = AGBeautySettings()
        settings.isEnabled = true
        settings.skinSmoothing = 0.9
        settings.blemishSoftening = 0.6
        settings.rednessCorrection = 0.4

        settings.apply(preset: .appleSoftSkin)

        XCTAssertEqual(settings.retouchPreset, .appleSoftSkin)
        XCTAssertFalse(settings.isEnabled)
        XCTAssertFalse(settings.hasActiveEffect)
        XCTAssertEqual(settings.skinSmoothing, 0.0)
        XCTAssertEqual(settings.blemishSoftening, 0.0)
        XCTAssertEqual(settings.rednessCorrection, 0.0)
    }

    func testDisabledBeautyLeavesPixelsUnchanged() throws {
        let w = 16, h = 16
        let bytes = [UInt8](repeating: 140, count: w * h * 4)
        let input = CIImage(cgImage: makeCG(bytes: bytes, w: w, h: h))
        var s = AGBeautySettings()
        s.isEnabled = false
        s.skinSmoothing = 1.0
        let out = beauty.apply(input, settings: s, skinMask: nil)
        XCTAssertEqual(out.extent, input.extent)
        let inPx = try XCTUnwrap(renderer.renderToRGBA8(input))
        let outPx = try XCTUnwrap(renderer.renderToRGBA8(out))
        XCTAssertEqual(inPx.bytes, outPx.bytes)
    }

    private func variance(_ bytes: [UInt8], w: Int, xRange: Range<Int>, yRange: Range<Int>) -> Double {
        var vals: [Double] = []
        for y in yRange {
            for x in xRange {
                vals.append(Double(bytes[(y * w + x) * 4]))
            }
        }
        let mean = vals.reduce(0, +) / Double(vals.count)
        return vals.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(vals.count)
    }

    private func makeCG(bytes: [UInt8], w: Int, h: Int) -> CGImage {
        CGImage(
            width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: CGDataProvider(data: Data(bytes) as CFData)!,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
    }
}
