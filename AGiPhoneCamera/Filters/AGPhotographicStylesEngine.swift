import Foundation
import CoreImage

/// Original AG Photographic Styles engine inspired by Photographic Styles 3 controls
/// (Colour, Tone, Warmth, Tint, Texture Presets, Glow, Film Grain/Fade/Halation).
/// Never labeled as Apple's native ISP Photographic Styles 3 system.
public final class AGPhotographicStylesEngine: @unchecked Sendable {
    private let colourEngine = AGColourScienceEngine()
    private let textureEngine = AGTextureEngine()

    public init() {}

    public func apply(_ input: CIImage, style: AGStyleSettings, grading: AGColorGradingSettings) -> CIImage {
        var image = input

        // 1. Primary AG Photographic Look (20 original profiles)
        image = colourEngine.applyLook(image, look: style.look, intensity: style.lookIntensity)

        // 2. Fine Colour / Tone / Curves / HSL / Split Toning / Vignette grading
        image = colourEngine.applyGrading(image, grading: grading, style: style)

        // 3. Texture preset (Standard, Soft Skin micro-contrast, Glow, Film, Fine Detail, Natural Texture)
        //    + highlight bloom glow + independent film grain/fade/halation
        let lookHint = AGColourScienceEngine.recipe(for: style.look).grainHint * style.lookIntensity
        image = textureEngine.applyTexture(
            image,
            preset: style.texturePreset,
            intensity: style.textureIntensity,
            glowIntensity: style.glowIntensity,
            glowSoftness: style.glowSoftness,
            glowThreshold: style.glowThreshold,
            glowWarmth: style.glowWarmth,
            grainSize: style.grainSize,
            grainStrength: AGMath.clamp(style.grainStrength + lookHint * 0.4, min: 0.0, max: 1.0),
            grainChroma: style.grainChroma,
            fade: style.fade,
            halation: style.halation
        )

        return image
    }
}
