import Foundation

/// Central calibration values for experimental photo-processing engines.
/// Change these only with test images and on-device measurements; these values are
/// conservative starting points, not a claim of sensor-specific factory calibration.
public enum OPCameraTuningConfig {
    public enum PhotonHDR {
        /// Allows common 4,032 × 3,024 "12 MP" frames while keeping a hard upper bound.
        public static let maximumPixelCount = 13_000_000
        public static let maximumBracketFrames = 3
        public static let maximumExposureNormalization: Float = 16.0
        public static let minimumExposureNormalization: Float = 1.0 / 16.0
        public static let alignmentSearchRadius = 8
        public static let alignmentSearchStep = 2
        public static let alignmentTargetGridDimension = 96
        public static let alignmentMinimumSampleSpacing = 16
        public static let alignmentMinimumMargin = 12
        public static let alignmentMarginDivisor = 80
        public static let alignmentMinimumSamples = 24
        public static let alignmentMaximumMeanAbsoluteError: Float = 0.20
        public static let alignmentMinimumReferenceVariance: Float = 0.001
        public static let alignmentMinimumScoreSeparation: Float = 0.001
        public static let ghostThreshold: Float = 0.10
    }

    public enum MetalProcessing {
        /// Full-frame intermediate textures are expensive. Larger images use Core Image's
        /// tiled fallback rather than allocating several full-resolution half-float textures.
        public static let maximumSkinSmoothingPixels = 2_000_000
        public static let maximumRGBHDRPixels = 1_500_000
    }

    public enum GCamStyleRetouch {
        /// Original OPcamera retouch settings, inspired by natural Pixel-style rendering.
        /// No Google source, proprietary model or copied implementation is included.
        public static let smoothing = 0.68
        public static let textureRetention = 0.84
        public static let skinToneBalance = 0.02
        public static let blemishSoftening = 0.38
        public static let rednessCorrection = 0.22
        public static let skinBrightness = 0.035
        public static let warmth = 0.015
        public static let glow = 0.08
        public static let detailRestoration = 0.92
    }
}
