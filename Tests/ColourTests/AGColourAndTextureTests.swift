import XCTest
import CoreImage
@testable import OPcamera

final class AGColourAndTextureTests: XCTestCase {
    private let renderer = AGMetalRenderer()
    private let colour = AGColourScienceEngine()
    private let styles = AGPhotographicStylesEngine()

    private func makeColourPatch(w: Int = 32, h: Int = 32) -> CIImage {
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let off = (y * w + x) * 4
                bytes[off]     = UInt8((x * 255) / (w - 1))
                bytes[off + 1] = UInt8((y * 255) / (h - 1))
                bytes[off + 2] = 140
            }
        }
        let cg = CGImage(
            width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: CGDataProvider(data: Data(bytes) as CFData)!,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
        return CIImage(cgImage: cg)
    }

    func testAll24AGLooksRenderValidImagesAndMonochromeDesaturates() throws {
        let src = makeColourPatch()
        XCTAssertEqual(AGColourLook.allCases.count, 24)
        for look in AGColourLook.allCases {
            let out = colour.applyLook(src, look: look, intensity: 1.0)
            let buf = try XCTUnwrap(renderer.renderToRGBA8(out), "Look \(look.rawValue) failed to render")
            XCTAssertEqual(buf.width, 32)
            if look.isMonochrome {
                for (x, y) in [(8, 8), (24, 16), (12, 26)] {
                    let px = (y * 32 + x) * 4
                    let r = Int(buf.bytes[px]), g = Int(buf.bytes[px + 1]), b = Int(buf.bytes[px + 2])
                    XCTAssertLessThan(abs(r - b), 6, "\(look.rawValue) must be monochrome at (\(x),\(y))")
                    XCTAssertLessThan(abs(r - g), 6, "\(look.rawValue) must be monochrome at (\(x),\(y))")
                }
            }
        }
    }

    func testFilmGrainAndGlowModifyPixelsIndependently() throws {
        let src = makeColourPatch()
        var s = AGStyleSettings()
        s.look = .agNeutral
        s.grainStrength = 0.85
        let grained = styles.apply(src, style: s, grading: AGColorGradingSettings())
        let bSrc = try XCTUnwrap(renderer.renderToRGBA8(src))
        let bGr = try XCTUnwrap(renderer.renderToRGBA8(grained))
        let diff = zip(bSrc.bytes, bGr.bytes).map { abs(Int($0) - Int($1)) }.reduce(0, +)
        XCTAssertGreaterThan(diff, 500, "Film grain must visibly modify pixels")

        var gStyle = AGStyleSettings()
        gStyle.look = .agNeutral
        gStyle.texturePreset = .glow
        gStyle.textureIntensity = 1.0
        gStyle.glowIntensity = 0.9
        let glowed = styles.apply(src, style: gStyle, grading: AGColorGradingSettings())
        let bGlow = try XCTUnwrap(renderer.renderToRGBA8(glowed))
        let glowDiff = zip(bSrc.bytes, bGlow.bytes).map { abs(Int($0) - Int($1)) }.reduce(0, +)
        XCTAssertGreaterThan(glowDiff, 200, "Glow preset must visibly alter highlight regions")
    }

    func testHSLConversionRoundTrip() {
        let (h, s, l) = AGColourScienceEngine.rgbToHSL(r: 0.85, g: 0.45, b: 0.25)
        let (r, g, b) = AGColourScienceEngine.hslToRGB(h: h, s: s, l: l)
        XCTAssertEqual(r, 0.85, accuracy: 0.01)
        XCTAssertEqual(g, 0.45, accuracy: 0.01)
        XCTAssertEqual(b, 0.25, accuracy: 0.01)
    }
}
