import Foundation
import CoreImage

/// GCam-style Astrophotography & Night Sight helper.
/// Detects tripod stability from `AGMotionManager.stabilityScore`, aligns & stacks frames,
/// and applies GPU chroma-first denoising so deep-sky shadows stay clean without smearing stars.
public final class IGAstrophotographyEngine: @unchecked Sendable {
    public static let tripodStabilityThreshold: Double = 0.94

    private let renderer: AGMetalRenderer
    private let hdrEngine: AGHDRFusionEngine

    public init(renderer: AGMetalRenderer = AGMetalRenderer()) {
        self.renderer = renderer
        self.hdrEngine = AGHDRFusionEngine(renderer: renderer)
    }

    public static func isTripodSteady(stabilityScore: Double) -> Bool {
        stabilityScore >= tripodStabilityThreshold
    }

    /// Processes a multi-frame Night Sight or Astrophotography burst stack.
    public func stackAndDenoise(
        frames: [CIImage],
        isAstro: Bool,
        denoiseStrength: Float = 0.55
    ) -> CIImage? {
        guard let first = frames.first else { return nil }
        let base: CIImage
        if frames.count >= 2 {
            var opts = AGHDRFusionOptions(level: isAstro ? .strong : .medium)
            opts.enableGhostRejection = !isAstro
            opts.naturalToneMappingStrength = isAstro ? 0.65 : 0.55
            base = hdrEngine.fuseFrames(frames, options: opts)?.image ?? first
        } else {
            base = first
        }

        // Apply GPU chroma-first denoise preserving star pinpoints & fine architectural edges
        if let clean = renderer.applyChromaDenoiseGPU(base, strength: denoiseStrength) {
            return clean
        }
        return base
    }
}
