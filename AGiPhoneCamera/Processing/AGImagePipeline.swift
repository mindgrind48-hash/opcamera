import Foundation
import CoreImage

/// Unified image-processing orchestrator guaranteeing parity between the live MTKView viewfinder
/// and full-resolution saved photographs / non-destructive editor exports.
public final class AGImagePipeline: @unchecked Sendable {
    public let naturalEngine = AGNaturalProcessingEngine()
    public let stylesEngine = AGPhotographicStylesEngine()
    public let beautyEngine = AGBeautyEngine()
    public let lutEngine: AGLUTEngine
    public let portraitEngine = AGPortraitEngine()
    public let skinEngine = AGSkinSegmentationEngine()

    public init(lutEngine: AGLUTEngine = AGLUTEngine()) {
        self.lutEngine = lutEngine
    }

    public func process(
        _ input: CIImage,
        configuration: AGRenderConfiguration,
        skinMask: CIImage? = nil,
        depthMap: CIImage? = nil,
        normalizedDepthMap: CIImage? = nil,
        personMask: CIImage? = nil,
        hairMask: CIImage? = nil,
        isFinalCapture: Bool = false
    ) -> CIImage {
        // ZERO-OVERHEAD PASSTHROUGH: When stockOff mode is active and no beauty/portrait/LUT/dual-exp/style edits exist,
        // return the raw camera image untouched with 0 Core Image nodes!
        if !configuration.hasAnyActiveProcessing && !isFinalCapture {
            return input
        }

        let originalExtent = input.extent
        var image = input

        // 1. Core Natural / Pure / Smart HDR baseline + DRE + Tone Fusion + GCam Dual Exposure
        let hasToneWork = (configuration.processingMode != .stockOff) ||
            configuration.dynamicRangeLevel != .off ||
            abs(configuration.toneFusionRecoverHighlights) > 0.005 ||
            abs(configuration.toneFusionLiftShadows) > 0.005 ||
            abs(configuration.dualExposureHighlights) > 0.005 ||
            abs(configuration.dualExposureShadows) > 0.005

        if hasToneWork {
            let dualRecoverHL = max(0.0, -configuration.dualExposureHighlights)
            let dualLiftSH = max(0.0, configuration.dualExposureShadows)
            image = naturalEngine.process(
                image,
                mode: configuration.processingMode == .stockOff ? .pure : configuration.processingMode,
                processingIntensity: configuration.processingMode == .stockOff ? 0.0 : configuration.processingIntensity,
                dynamicRangeLevel: configuration.dynamicRangeLevel,
                toneFusionHighlights: AGMath.clamp(configuration.toneFusionRecoverHighlights + dualRecoverHL, min: 0, max: 1),
                toneFusionShadows: AGMath.clamp(configuration.toneFusionLiftShadows + dualLiftSH, min: 0, max: 1)
            )
            if configuration.dualExposureHighlights > 0.01 || configuration.dualExposureShadows < -0.01 {
                if let hs = CIFilter(name: "CIToneCurve") {
                    let shDrop = max(0.0, -configuration.dualExposureShadows) * 0.16
                    let hiBoost = max(0.0, configuration.dualExposureHighlights) * 0.14
                    hs.setValue(image, forKey: kCIInputImageKey)
                    hs.setValue(CIVector(x: 0.0, y: 0.0), forKey: "inputPoint0")
                    hs.setValue(CIVector(x: 0.25, y: max(0.04, 0.25 - shDrop)), forKey: "inputPoint1")
                    hs.setValue(CIVector(x: 0.50, y: 0.50), forKey: "inputPoint2")
                    hs.setValue(CIVector(x: 0.75, y: min(0.96, 0.75 + hiBoost)), forKey: "inputPoint3")
                    hs.setValue(CIVector(x: 1.0, y: 1.0), forKey: "inputPoint4")
                    if let out = hs.outputImage { image = out }
                }
            }
        }

        // 2. Live/Still Beauty & Soft Skin (only when active — zero penalty when off!)
        var effectiveBeauty = configuration.beauty
        if configuration.style.texturePreset == .softSkin && configuration.style.textureIntensity > 0.01 && !effectiveBeauty.isEnabled {
            effectiveBeauty.isEnabled = true
            effectiveBeauty.skinSmoothing = max(effectiveBeauty.skinSmoothing, configuration.style.textureIntensity * 0.55)
            effectiveBeauty.skinTexture = max(effectiveBeauty.skinTexture, 0.65)
            effectiveBeauty.detailRestoration = max(effectiveBeauty.detailRestoration, 0.55)
        }
        if effectiveBeauty.hasActiveEffect {
            image = beautyEngine.apply(image, settings: effectiveBeauty, skinMask: skinMask, isLivePreview: !isFinalCapture)
        }

        // 3. Portrait computational bokeh & virtual lighting (when enabled)
        if configuration.portrait.isEnabled {
            image = portraitEngine.apply(
                image,
                settings: configuration.portrait,
                depthMap: depthMap,
                normalizedDepthMap: normalizedDepthMap,
                personMask: personMask,
                hairMask: hairMask,
                skinMask: skinMask
            )
        }

        // 4. Photographic Styles 3 equivalent (only run when user actually selects a look/tone/texture/grain!)
        if configuration.style.hasActiveEffect || configuration.grading.hasActiveEffect {
            image = stylesEngine.apply(image, style: configuration.style, grading: configuration.grading)
        }

        // 5. Custom 3D .cube LUT stack (preview-only LUTs excluded on final baked capture)
        if !configuration.activeLUTs.isEmpty {
            image = lutEngine.applyLUTStack(image, applications: configuration.activeLUTs, isFinalCapture: isFinalCapture)
        }

        // 6. Optional aspect-ratio crop on final capture
        if isFinalCapture, let aspect = configuration.cropAspectRatio {
            let cropRect = AGMath.aspectCropRect(for: originalExtent.size, aspectRatio: aspect.ratio)
                .offsetBy(dx: originalExtent.origin.x, dy: originalExtent.origin.y)
            image = image.cropped(to: cropRect)
        } else {
            image = image.cropped(to: originalExtent)
        }

        return image
    }
}
