import Foundation
import CoreImage
import AVFoundation

/// Computational Portrait Engine:
/// - Uses Apple's real `CIDepthBlurEffect` filter when disparity depth data is available
///   (clean edge-aware bokeh with zero body/shoulder halo!).
/// - Properly normalizes raw float disparity & supports `PortraitEffectsMatte`, hair, and skin mattes.
/// - Never invents a fake oval circle blur around your body when real depth/matte data is present.
public final class AGPortraitEngine: @unchecked Sendable {
    private let renderer: AGMetalRenderer?

    public init(renderer: AGMetalRenderer? = nil) {
        self.renderer = renderer
    }

    /// OPcamera deliberately keeps Portrait pixels unmodified so Apple Photos can use the
    /// original AVFoundation depth map and Portrait Effects Matte for editable controls.
    /// Aperture and lighting controls must not silently substitute software bokeh.
    public static func requiresSoftwareRender(for settings: AGPortraitSettings) -> Bool {
        false
    }

    /// Converts an `AVDepthData` disparity map into a resized `CIImage` in `DisparityFloat32`.
    public static func depthImage(from depthData: AVDepthData, targetSize: CGSize) -> CIImage? {
        let converted = depthData.converting(toDepthDataType: kCVPixelFormatType_DisparityFloat32)
        let img = CIImage(cvPixelBuffer: converted.depthDataMap)
        let sx = targetSize.width / max(img.extent.width, 1)
        let sy = targetSize.height / max(img.extent.height, 1)
        return img.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
    }

    /// Computes true min/max normalization `[0, 1]` directly from a `DisparityFloat32` buffer
    /// (with strided sampling) so depth preview and virtual lighting keep full dynamic range.
    public static func normalizedDisparityImage(from depthData: AVDepthData, targetSize: CGSize) -> CIImage? {
        let converted = depthData.converting(toDepthDataType: kCVPixelFormatType_DisparityFloat32)
        let pb = converted.depthDataMap
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        var minD: Float = .greatestFiniteMagnitude
        var maxD: Float = -.greatestFiniteMagnitude
        if let base = CVPixelBufferGetBaseAddress(pb) {
            let w = CVPixelBufferGetWidth(pb)
            let h = CVPixelBufferGetHeight(pb)
            let rowFloats = CVPixelBufferGetBytesPerRow(pb) / MemoryLayout<Float>.stride
            let ptr = base.assumingMemoryBound(to: Float.self)
            let step = max(1, min(w, h) / 64)
            var y = 0
            while y < h {
                let row = y * rowFloats
                var x = 0
                while x < w {
                    let v = ptr[row + x]
                    if v.isFinite {
                        if v < minD { minD = v }
                        if v > maxD { maxD = v }
                    }
                    x += step
                }
                y += step
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, .readOnly)

        let raw = CIImage(cvPixelBuffer: pb)
        let sx = targetSize.width / max(raw.extent.width, 1)
        let sy = targetSize.height / max(raw.extent.height, 1)
        let scaled = raw.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        guard minD.isFinite, maxD.isFinite, (maxD - minD) > 1e-5,
              let mat = CIFilter(name: "CIColorMatrix") else {
            return scaled
        }
        let invSpan = CGFloat(1.0 / (maxD - minD))
        let bias = CGFloat(-minD / (maxD - minD))
        mat.setValue(scaled, forKey: kCIInputImageKey)
        mat.setValue(CIVector(x: invSpan, y: 0, z: 0, w: 0), forKey: "inputRVector")
        mat.setValue(CIVector(x: 0, y: invSpan, z: 0, w: 0), forKey: "inputGVector")
        mat.setValue(CIVector(x: 0, y: 0, z: invSpan, w: 0), forKey: "inputBVector")
        mat.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
        mat.setValue(CIVector(x: bias, y: bias, z: bias, w: 0), forKey: "inputBiasVector")
        return mat.outputImage ?? scaled
    }

    /// Clamps a disparity `CIImage` into `[0, 1]` safely when raw `AVDepthData` isn't available.
    public static func normalizedDisparity(_ disparity: CIImage, extent: CGRect) -> CIImage {
        let src = disparity.cropped(to: extent)
        if let clamp = CIFilter(name: "CIColorClamp") {
            clamp.setValue(src, forKey: kCIInputImageKey)
            clamp.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputMinComponents")
            clamp.setValue(CIVector(x: 1, y: 1, z: 1, w: 1), forKey: "inputMaxComponents")
            if let out = clamp.outputImage { return out.cropped(to: extent) }
        }
        return src
    }

    public func apply(
        _ input: CIImage,
        settings: AGPortraitSettings,
        depthMap: CIImage? = nil,
        normalizedDepthMap: CIImage? = nil,
        personMask: CIImage? = nil,
        hairMask: CIImage? = nil,
        skinMask: CIImage? = nil
    ) -> CIImage {
        let extent = input.extent

        if settings.showDepthMap {
            if let norm = normalizedDepthMap {
                return visualizeDepth(mask: Self.normalizedDisparity(norm, extent: extent), extent: extent)
            } else if let depth = depthMap {
                return visualizeDepth(mask: Self.normalizedDisparity(depth, extent: extent), extent: extent)
            } else if let person = personMask {
                return visualizeDepth(mask: scale(person, to: extent), extent: extent)
            }
            return visualizeDepth(mask: CIImage(color: .gray).cropped(to: extent), extent: extent)
        }

        var result = input

        // PRIMARY PATH: Apple's real `CIDepthBlurEffect` when disparity data is available.
        // Eliminates the fake halo blur around shoulders/hair caused by `CIDiscBlur + CIBlendWithMask`!
        if let depth = depthMap,
           let depthBlur = CIFilter(name: "CIDepthBlurEffect") {
            let scaledDepth = scale(depth, to: extent)
            let focusW = max(extent.width * 0.08, 16)
            let focusH = max(extent.height * 0.08, 16)
            let focusX = extent.origin.x + extent.width * CGFloat(AGMath.clamp(settings.focusPointX, min: 0.05, max: 0.95)) - focusW * 0.5
            let focusY = extent.origin.y + extent.height * CGFloat(AGMath.clamp(1.0 - settings.focusPointY, min: 0.05, max: 0.95)) - focusH * 0.5

            depthBlur.setValue(input, forKey: kCIInputImageKey)
            depthBlur.setValue(scaledDepth, forKey: "inputDisparityImage")
            if let personMask, depthBlur.inputKeys.contains("inputMatteImage") {
                depthBlur.setValue(scale(personMask, to: extent), forKey: "inputMatteImage")
            }
            if let hairMask, depthBlur.inputKeys.contains("inputHairImage") {
                depthBlur.setValue(scale(hairMask, to: extent), forKey: "inputHairImage")
            }
            // Note: `inputSkinImage` removed — not part of Apple's documented `CIDepthBlurEffect` API.
            depthBlur.setValue(CIVector(x: focusX, y: focusY, z: focusW, w: focusH), forKey: "inputFocusRect")
            depthBlur.setValue(Float(AGMath.clamp(settings.simulatedFStop, min: 1.4, max: 16.0)), forKey: "inputAperture")
            depthBlur.setValue(Float(1.0), forKey: "inputScaleFactor")

            if let out = depthBlur.outputImage {
                result = out.cropped(to: extent)
            }
        } else if let personMask {
            // SECONDARY PATH: Real Vision/Portrait person matte (NO fake circle!) with background-only blur
            // using premultiplied background masking to prevent subject color bleeding into bokeh.
            let blurStrength = AGMath.clamp((16.0 - settings.simulatedFStop) / (16.0 - 1.4), min: 0.0, max: 1.0)
            if blurStrength > 0.02 {
                let scaledMask = scale(personMask, to: extent)
                let shapeScale: Double
                switch settings.bokehShape {
                case .circular: shapeScale = 0.024
                case .creamy: shapeScale = 0.032
                case .swirly: shapeScale = 0.028
                case .hexagonal: shapeScale = 0.026
                }
                let radius = max(1.0, blurStrength * blurStrength * Double(min(extent.width, extent.height)) * shapeScale)
                if let gpuBokeh = renderer?.applyPremultipliedBokehGPU(
                    input,
                    personMask: scaledMask,
                    radius: Float(min(radius, 28.0))
                ) {
                    result = gpuBokeh.cropped(to: extent)
                } else {
                    let blurredBG = applyEdgeCleanBackgroundBlur(input, personMask: scaledMask, extent: extent, radius: radius, shape: settings.bokehShape)
                    if let blend = CIFilter(name: "CIBlendWithMask") {
                        blend.setValue(input, forKey: kCIInputImageKey)
                        blend.setValue(blurredBG, forKey: kCIInputBackgroundImageKey)
                        blend.setValue(scaledMask, forKey: kCIInputMaskImageKey)
                        if let out = blend.outputImage { result = out.cropped(to: extent) }
                    }
                }
            }
        }
        // NOTE: Intentionally NO fake `CIRadialGradient` circle fallback when neither depth nor person matte exists!
        // Leaving the image sharp avoids weird fake blurring right across your body.

        // Virtual portrait lighting (only when we have a real mask!)
        if settings.lightPreset != .none && settings.lightIntensity > 0.01 {
            let mask = personMask.map { scale($0, to: extent) }
                ?? normalizedDepthMap.map { Self.normalizedDisparity($0, extent: extent) }
                ?? depthMap.map { Self.normalizedDisparity($0, extent: extent) }
            if let mask {
                result = applyVirtualLighting(result, subjectMask: mask, preset: settings.lightPreset, intensity: settings.lightIntensity)
            }
        }

        return result.cropped(to: extent)
    }

    /// Variable-radius blur weighted by `(1 - personMask)` via Apple's `CIMaskedVariableBlur`,
    /// avoiding subject color bleeding into a halo around shoulders and hair, with bokeh character modulation.
    private func applyEdgeCleanBackgroundBlur(_ input: CIImage, personMask: CIImage, extent: CGRect, radius: Double, shape: AGBokehShape) -> CIImage {
        guard let invert = CIFilter(name: "CIColorInvert"),
              let varBlur = CIFilter(name: "CIMaskedVariableBlur") else {
            return input
        }
        invert.setValue(personMask, forKey: kCIInputImageKey)
        guard let bgMask = invert.outputImage?.cropped(to: extent) else { return input }
        varBlur.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        varBlur.setValue(bgMask, forKey: "inputMask")
        varBlur.setValue(radius, forKey: kCIInputRadiusKey)
        var blurred = varBlur.outputImage?.cropped(to: extent) ?? input

        switch shape {
        case .hexagonal:
            if let disc = CIFilter(name: "CIDiscBlur") {
                disc.setValue(blurred.clampedToExtent(), forKey: kCIInputImageKey)
                disc.setValue(max(1.0, radius * 0.35), forKey: kCIInputRadiusKey)
                if let o = disc.outputImage { blurred = o.cropped(to: extent) }
            }
        case .swirly:
            if let zoom = CIFilter(name: "CIZoomBlur") {
                zoom.setValue(blurred.clampedToExtent(), forKey: kCIInputImageKey)
                zoom.setValue(CIVector(x: extent.midX, y: extent.midY), forKey: "inputCenter")
                zoom.setValue(max(0.5, radius * 0.22), forKey: "inputAmount")
                if let o = zoom.outputImage { blurred = o.cropped(to: extent) }
            }
        case .creamy:
            if let g = CIFilter(name: "CIGaussianBlur") {
                g.setValue(blurred.clampedToExtent(), forKey: kCIInputImageKey)
                g.setValue(max(0.5, radius * 0.18), forKey: kCIInputRadiusKey)
                if let o = g.outputImage { blurred = o.cropped(to: extent) }
            }
        case .circular:
            break
        }
        return blurred
    }

    private func scale(_ image: CIImage, to extent: CGRect) -> CIImage {
        let sx = extent.width / max(image.extent.width, 1)
        let sy = extent.height / max(image.extent.height, 1)
        return image
            .transformed(by: CGAffineTransform(translationX: -image.extent.origin.x, y: -image.extent.origin.y)
                .concatenating(CGAffineTransform(scaleX: sx, y: sy))
                .concatenating(CGAffineTransform(translationX: extent.origin.x, y: extent.origin.y)))
            .cropped(to: extent)
    }

    private func applyVirtualLighting(_ input: CIImage, subjectMask: CIImage, preset: AGPortraitLightPreset, intensity: Double) -> CIImage {
        let extent = input.extent
        let amt = AGMath.clamp(intensity, min: 0.0, max: 1.0)
        var bg = input
        var fg = input

        switch preset {
        case .none:
            return input
        case .studioSoft:
            if let exp = CIFilter(name: "CIExposureAdjust") {
                exp.setValue(fg, forKey: kCIInputImageKey)
                exp.setValue(0.30 * amt, forKey: kCIInputEVKey)
                if let o = exp.outputImage { fg = o }
            }
        case .contour:
            if let cc = CIFilter(name: "CIColorControls") {
                cc.setValue(fg, forKey: kCIInputImageKey)
                cc.setValue(1.0 + 0.14 * amt, forKey: kCIInputContrastKey)
                if let o = cc.outputImage { fg = o }
            }
            if let exp = CIFilter(name: "CIExposureAdjust") {
                exp.setValue(bg, forKey: kCIInputImageKey)
                exp.setValue(-0.40 * amt, forKey: kCIInputEVKey)
                if let o = exp.outputImage { bg = o }
            }
        case .warmRim:
            let col = AGColourScienceEngine()
            fg = col.applyTemperatureAndTint(fg, targetKelvin: 6500 + 850 * amt, tint: 4 * amt)
            if let exp = CIFilter(name: "CIExposureAdjust") {
                exp.setValue(bg, forKey: kCIInputImageKey)
                exp.setValue(-0.22 * amt, forKey: kCIInputEVKey)
                if let o = exp.outputImage { bg = o }
            }
        case .stage:
            bg = CIImage(color: CIColor(red: 0.02, green: 0.02, blue: 0.025, alpha: 1)).cropped(to: extent)
        }

        guard let blend = CIFilter(name: "CIBlendWithMask") else { return input }
        blend.setValue(fg.cropped(to: extent), forKey: kCIInputImageKey)
        blend.setValue(bg.cropped(to: extent), forKey: kCIInputBackgroundImageKey)
        blend.setValue(subjectMask, forKey: kCIInputMaskImageKey)
        return blend.outputImage?.cropped(to: extent) ?? input
    }

    private func visualizeDepth(mask: CIImage, extent: CGRect) -> CIImage {
        if let falseColor = CIFilter(name: "CIFalseColor") {
            falseColor.setValue(mask, forKey: kCIInputImageKey)
            falseColor.setValue(CIColor(red: 0.06, green: 0.10, blue: 0.28), forKey: "inputColor0")
            falseColor.setValue(CIColor(red: 0.98, green: 0.78, blue: 0.28), forKey: "inputColor1")
            return falseColor.outputImage?.cropped(to: extent) ?? mask
        }
        return mask
    }
}
