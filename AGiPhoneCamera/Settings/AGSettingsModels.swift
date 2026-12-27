import Foundation
import CoreGraphics

// MARK: - Operating Modes

public enum AGCameraMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case photo = "Photo"
    case portrait = "Portrait"
    case nightSight = "Night Sight"
    case astro = "Astro"
    case actionPan = "Action Pan"
    case macro = "Macro"
    case longExposure = "Long Exp"
    case panorama = "Pano"
    case video = "Video"

    public var id: String { rawValue }

    /// Deliberately small camera mode rail. Experimental/secondary modes remain
    /// decodable for old presets but are no longer exposed in the camera UI.
    public static let primaryModes: [AGCameraMode] = [.photo, .portrait, .nightSight, .longExposure]

    /// Backward-compatible decoding for legacy saved presets that referenced removed `"Night"` or `"Pro"` modes.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "Night":
            self = .nightSight
        case "Pro":
            self = .photo
        default:
            guard let mode = AGCameraMode(rawValue: raw) else {
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Unknown AGCameraMode: \(raw)")
                )
            }
            self = mode
        }
    }

    public var systemImage: String {
        switch self {
        case .photo: return "camera"
        case .portrait: return "person.crop.rectangle"
        case .nightSight: return "moon.stars"
        case .astro: return "sparkles"
        case .actionPan: return "figure.run.motion"
        case .macro: return "camera.macro"
        case .longExposure: return "slowmo"
        case .panorama: return "pano"
        case .video: return "video"
        }
    }
}

// MARK: - Image Processing Modes

public enum AGProcessingMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case stockOff = "Off"
    case pure = "Pure"
    case natural = "Natural"
    case smartHDR = "Smart HDR"

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .stockOff: return "Stock Default (Off)"
        case .pure: return "IG Pure (Process Zero)"
        case .natural: return "IG Natural"
        case .smartHDR: return "IG Smart HDR"
        }
    }
    public var subtitle: String {
        switch self {
        case .stockOff: return "Native iPhone camera · Zero extra GPU load"
        case .pure: return "Bayer RAW-first · Minimal processing"
        case .natural: return "Natural colour · Balanced detail"
        case .smartHDR: return "Multi-frame bracket fusion"
        }
    }
}

public enum AGDynamicRangeLevel: String, CaseIterable, Identifiable, Codable, Sendable {
    case off = "Off"
    case light = "Light"
    case medium = "Medium"
    case strong = "Strong"

    public var id: String { rawValue }
    public var strength: Double {
        switch self {
        case .off: return 0.0
        case .light: return 0.35
        case .medium: return 0.68
        case .strong: return 1.0
        }
    }
}

public enum AGHDRLevel: String, CaseIterable, Identifiable, Codable, Sendable {
    case off = "Off"
    case auto = "Auto"
    case light = "Light"
    case medium = "Medium"
    case strong = "Strong"

    public var id: String { rawValue }
    public var bracketSpreadEV: Double {
        switch self {
        case .off: return 0.0
        case .auto: return 1.5
        case .light: return 1.0
        case .medium: return 1.8
        case .strong: return 2.5
        }
    }
}

/// Still-photo HDR capture path. The optional persisted setting below keeps older
/// configurations backward-compatible and preserves their former Smart HDR behaviour.
public enum AGHDRCaptureStrategy: String, CaseIterable, Identifiable, Codable, Sendable {
    case appleNative = "Apple Native"
    case opcamera = "OPcamera HDR"
    case photonRaw = "Photon HDR (RAW)"

    public var id: String { rawValue }

    public var subtitle: String {
        switch self {
        case .appleNative:
            return "Single AVFoundation processed capture · no custom burst merge"
        case .opcamera:
            return "Processed exposure bracket · Vision alignment · 16-bit Metal fusion"
        case .photonRaw:
            return "Bayer mosaic RAW merge · Metal ghost rejection · DNG colour calibration · 12MP cap"
        }
    }
}

// MARK: - Capture Formats & Aspect Ratios

public enum AGCaptureFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case heif = "HEIF"
    case jpeg = "JPEG"
    case tiff = "TIFF"
    case bayerRAW = "RAW"
    case proRAW = "ProRAW"
    case rawPlusHEIF = "RAW+HEIF"

    public var id: String { rawValue }
    public var isRAW: Bool {
        self == .bayerRAW || self == .proRAW || self == .rawPlusHEIF
    }
    public var fileExtension: String {
        switch self {
        case .heif: return "heic"
        case .jpeg: return "jpg"
        case .tiff: return "tiff"
        case .bayerRAW, .proRAW, .rawPlusHEIF: return "dng"
        }
    }
}

public enum AGAspectRatio: String, CaseIterable, Identifiable, Codable, Sendable {
    case threeFour = "3:4"
    case fourThree = "4:3"
    case sixteenNine = "16:9"
    case threeTwo = "3:2"
    case fiveFour = "5:4"
    case oneOne = "1:1"

    public var id: String { rawValue }
    public var ratio: Double {
        switch self {
        case .threeFour: return 3.0 / 4.0
        case .fourThree: return 4.0 / 3.0
        case .sixteenNine: return 16.0 / 9.0
        case .threeTwo: return 3.0 / 2.0
        case .fiveFour: return 5.0 / 4.0
        case .oneOne: return 1.0
        }
    }
}

public enum AGFaceRetouchPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case off = "Off"
    case natural = "Natural"
    case smooth = "Smooth"
    case appleSoftSkin = "Apple"
    /// Clean-room OPcamera look inspired by computational portrait processing; no Google code or binaries.
    case gcam = "GCam"

    public var id: String { rawValue }
}

public enum IGPreviewFitMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case fit = "Fit"
    case fill = "Fill"

    public var id: String { rawValue }
}

public enum IGControlPanelPlacement: String, CaseIterable, Identifiable, Codable, Sendable {
    case bottom = "Bottom"
    case top = "Top"

    public var id: String { rawValue }
}

public struct IGCenterStageSettings: Codable, Equatable, Sendable {
    /// Uses AVCaptureSmartFramingMonitor (iOS 26+) on the iPhone 17 Pro Max square front sensor.
    public var smartFramingEnabled: Bool = false
    /// When true, selects the native full 1:1 square sensor aspect ratio via setDynamicAspectRatio.
    public var fullSquareSensor: Bool = false
    /// Honest optional software upscale when hardware caps front camera native output below 24MP.
    public var upscaleFrontTo24MPIfCapped: Bool = false

    public init() {}
}

public enum AGResolutionPreference: String, CaseIterable, Identifiable, Codable, Sendable {
    case standard12MP = "12MP"
    case balanced24MP = "24MP"
    case max48MP = "48MP"

    public var id: String { rawValue }
    public var targetMegapixels: Int {
        switch self {
        case .standard12MP: return 12
        case .balanced24MP: return 24
        case .max48MP: return 48
        }
    }
}

// MARK: - Exposure & Flash

public enum AGExposureMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto = "Auto"
    case shutterPriority = "S"
    case isoPriority = "ISO"
    case manual = "M"

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .shutterPriority: return "Shutter Priority"
        case .isoPriority: return "ISO Priority"
        case .manual: return "Manual"
        }
    }
}

public enum AGFlashMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case off = "Off"
    case auto = "Auto"
    case on = "On"
    case torch = "Torch"

    public var id: String { rawValue }
    public var systemImage: String {
        switch self {
        case .off: return "bolt.slash"
        case .auto: return "bolt.badge.automatic"
        case .on: return "bolt.fill"
        case .torch: return "flashlight.on.fill"
        }
    }
}

public enum AGWhiteBalancePreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto = "AWB"
    case daylight = "5500K"
    case cloudy = "6500K"
    case shade = "7500K"
    case tungsten = "3200K"
    case fluorescent = "4200K"
    case flash = "5800K"
    case manual = "Custom"

    public var id: String { rawValue }
    public var kelvin: Double {
        switch self {
        case .auto: return 5500
        case .daylight: return 5500
        case .cloudy: return 6500
        case .shade: return 7500
        case .tungsten: return 3200
        case .fluorescent: return 4200
        case .flash: return 5800
        case .manual: return 5500
        }
    }
}

public enum AGGridMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case off = "Off"
    case thirds = "3×3"
    case golden = "Phi"
    case crosshair = "Cross"

    public var id: String { rawValue }
}

// MARK: - Photographic Styles 3 Equivalent (Original AG System)

public enum AGTexturePreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case standard = "Standard"
    case softSkin = "Soft Skin"
    case glow = "Glow"
    case film = "Film"
    case fineDetail = "Fine Detail"
    case naturalTexture = "Natural Texture"

    public var id: String { rawValue }
}

public enum AGGrainSize: String, CaseIterable, Identifiable, Codable, Sendable {
    case fine = "Fine"
    case medium = "Medium"
    case coarse = "Coarse"

    public var id: String { rawValue }
    public var scale: Double {
        switch self {
        case .fine: return 0.75
        case .medium: return 1.35
        case .coarse: return 2.25
        }
    }
}

// MARK: - 20 Original AG Colour Looks

public enum AGColourLook: String, CaseIterable, Identifiable, Codable, Sendable {
    case agNatural = "AG Natural"
    case agNeutral = "AG Neutral"
    case agPortrait = "AG Portrait"
    case agSoftSkin = "AG Soft Skin"
    case agGlow = "AG Glow"
    case agWarm = "AG Warm"
    case agCool = "AG Cool"
    case agRichContrast = "AG Rich Contrast"
    case agCinematic = "AG Cinematic"
    case agGoldenHour = "AG Golden Hour"
    case agFilmClassic = "AG Film Classic"
    case agVintage = "AG Vintage"
    case agChrome = "AG Chrome"
    case agFaded = "AG Faded"
    case agMono = "AG Mono"
    case agNoir = "AG Noir"
    case agLandscape = "AG Landscape"
    case agStreet = "AG Street"
    case agNight = "AG Night"
    case igCrispHDR = "IG Crisp HDR"
    case igTrueSkin = "IG True Skin"
    case igMoodyCinema = "IG Moody Cinema"
    case igSoftDaylight = "IG Soft Daylight"
    case agCustom = "AG Custom"

    public var id: String { rawValue }
    public var isMonochrome: Bool { self == .agMono || self == .agNoir }
    public var shortName: String {
        rawValue
            .replacingOccurrences(of: "AG ", with: "")
            .replacingOccurrences(of: "IG ", with: "")
    }
}

// MARK: - Long Exposure & Portrait Modes

public enum AGLongExposureMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case waterSmoothing = "Water Silk"
    case cloudMotion = "Clouds"
    case lightTrails = "Light Trails"
    case movingObjectBlur = "Motion Blur"
    case crowdRemoval = "Crowd Eraser"
    case nightTraffic = "Traffic Trails"

    public var id: String { rawValue }
    public var systemImage: String {
        switch self {
        case .waterSmoothing: return "water.waves"
        case .cloudMotion: return "cloud"
        case .lightTrails: return "sparkles"
        case .movingObjectBlur: return "wind"
        case .crowdRemoval: return "person.2.slash"
        case .nightTraffic: return "car.rear.and.tire.marks"
        }
    }
}

public enum AGBokehShape: String, CaseIterable, Identifiable, Codable, Sendable {
    case circular = "Smooth"
    case creamy = "Creamy"
    case swirly = "Swirl"
    case hexagonal = "6-Blade"

    public var id: String { rawValue }
}

public enum AGPortraitLightPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case none = "Natural"
    case studioSoft = "Soft Key"
    case contour = "Contour"
    case warmRim = "Warm Rim"
    case stage = "Stage"

    public var id: String { rawValue }
}

// MARK: - Video Settings

public enum AGVideoResolution: String, CaseIterable, Identifiable, Codable, Sendable {
    case p1080 = "1080p"
    case k4 = "4K"

    public var id: String { rawValue }
    public var width: Int { self == .k4 ? 3840 : 1920 }
    public var height: Int { self == .k4 ? 2160 : 1080 }
}

public enum AGVideoCodec: String, CaseIterable, Identifiable, Codable, Sendable {
    case hevc = "HEVC"
    case h264 = "H.264"
    case proRes422 = "ProRes 422"
    case proRes422HQ = "ProRes HQ"

    public var id: String { rawValue }
}

public enum AGVideoColorProfile: String, CaseIterable, Identifiable, Codable, Sendable {
    case sdr = "SDR"
    case hdrHLG = "HDR HLG"
    case appleLog = "Apple Log"
    case appleLog2 = "Apple Log 2"

    public var id: String { rawValue }
}

// MARK: - Configuration Value Types (Unified Live Preview + Still Save)

public struct AGBeautySettings: Codable, Equatable, Sendable {
    public var isEnabled: Bool = false
    public var retouchPreset: AGFaceRetouchPreset = .off
    public var skinSmoothing: Double = 0.0      // 0...1
    public var skinTexture: Double = 0.65       // 0...1 (pore/detail preservation)
    public var skinToneBalance: Double = 0.0    // -1...1
    public var blemishSoftening: Double = 0.0   // 0...1
    public var rednessCorrection: Double = 0.0  // 0...1
    public var skinBrightness: Double = 0.0     // -0.5...0.5
    public var warmth: Double = 0.0             // -1...1
    public var glow: Double = 0.0               // 0...1
    public var detailRestoration: Double = 0.5  // 0...1

    public init() {}

    public mutating func apply(preset: AGFaceRetouchPreset) {
        retouchPreset = preset
        switch preset {
        case .off:
            isEnabled = false
            skinSmoothing = 0.0
            blemishSoftening = 0.0
            rednessCorrection = 0.0
            glow = 0.0
        case .natural:
            // GCam "Natural" feel: evens blotchiness & redness while keeping real pores crisp
            isEnabled = true
            skinSmoothing = 0.40
            skinTexture = 0.78
            blemishSoftening = 0.34
            rednessCorrection = 0.28
            skinBrightness = 0.05
            warmth = 0.06
            glow = 0.14
            detailRestoration = 0.72
        case .smooth:
            // OPcamera's optional custom software preset.
            isEnabled = true
            skinSmoothing = 0.76
            skinTexture = 0.52
            blemishSoftening = 0.62
            rednessCorrection = 0.45
            skinBrightness = 0.10
            warmth = 0.10
            glow = 0.26
            detailRestoration = 0.52
        case .appleSoftSkin:
            // Apple's native Photographic Styles 3 effect is rendered by Photos after capture.
            // Do not run OPcamera's Core Image / Metal beauty path for this preset.
            isEnabled = false
            skinSmoothing = 0.0
            skinToneBalance = 0.0
            blemishSoftening = 0.0
            rednessCorrection = 0.0
            skinBrightness = 0.0
            warmth = 0.0
            glow = 0.0
        case .gcam:
            // Original OPcamera implementation: stronger bilateral smoothing with high pore/detail retention.
            // This is an independent approximation, not Google's proprietary GCam processing.
            isEnabled = true
            skinSmoothing = OPCameraTuningConfig.GCamStyleRetouch.smoothing
            skinTexture = OPCameraTuningConfig.GCamStyleRetouch.textureRetention
            skinToneBalance = OPCameraTuningConfig.GCamStyleRetouch.skinToneBalance
            blemishSoftening = OPCameraTuningConfig.GCamStyleRetouch.blemishSoftening
            rednessCorrection = OPCameraTuningConfig.GCamStyleRetouch.rednessCorrection
            skinBrightness = OPCameraTuningConfig.GCamStyleRetouch.skinBrightness
            warmth = OPCameraTuningConfig.GCamStyleRetouch.warmth
            glow = OPCameraTuningConfig.GCamStyleRetouch.glow
            detailRestoration = OPCameraTuningConfig.GCamStyleRetouch.detailRestoration
        }
    }

    public var hasActiveEffect: Bool {
        guard isEnabled else { return false }
        return skinSmoothing > 0.005 ||
               abs(skinToneBalance) > 0.005 ||
               blemishSoftening > 0.005 ||
               rednessCorrection > 0.005 ||
               abs(skinBrightness) > 0.005 ||
               abs(warmth) > 0.005 ||
               glow > 0.005
    }

    public mutating func reset() {
        self = AGBeautySettings()
    }
}

public struct AGStyleSettings: Codable, Equatable, Sendable {
    public var look: AGColourLook = .agNatural
    public var lookIntensity: Double = 1.0         // 0...1
    public var texturePreset: AGTexturePreset = .standard
    public var textureIntensity: Double = 0.5      // 0...1

    // Colour & Tone
    public var tone: Double = 0.0                  // -1...1
    public var colour: Double = 0.0                // -1...1
    public var warmth: Double = 0.0                // -1...1
    public var tint: Double = 0.0                  // -1...1
    public var saturation: Double = 0.0            // -1...1
    public var vibrance: Double = 0.0              // -1...1
    public var contrast: Double = 0.0              // -1...1
    public var highlights: Double = 0.0            // -1...1
    public var shadows: Double = 0.0               // -1...1

    // Glow
    public var glowIntensity: Double = 0.0         // 0...1
    public var glowSoftness: Double = 0.45         // 0...1
    public var glowThreshold: Double = 0.72        // 0...1
    public var glowWarmth: Double = 0.25           // -1 (cool) ... 1 (warm)

    // Film texture
    public var grainSize: AGGrainSize = .fine
    public var grainStrength: Double = 0.0         // 0...1
    public var grainChroma: Double = 0.12          // 0...1
    public var fade: Double = 0.0                  // 0...1
    public var halation: Double = 0.0              // 0...1

    public init() {}

    public var hasActiveEffect: Bool {
        let lookActive = (look != .agNeutral && look != .agCustom && lookIntensity > 0.005)
        let texActive = (texturePreset != .standard && textureIntensity > 0.005)
        return lookActive || texActive ||
               abs(tone) > 0.005 || abs(colour) > 0.005 || abs(warmth) > 0.005 ||
               abs(tint) > 0.005 || abs(saturation) > 0.005 || abs(vibrance) > 0.005 ||
               abs(contrast) > 0.005 || abs(highlights) > 0.005 || abs(shadows) > 0.005 ||
               glowIntensity > 0.005 || grainStrength > 0.005 || fade > 0.005 || halation > 0.005
    }
}

public struct AGColorGradingSettings: Codable, Equatable, Sendable {
    public var exposureEV: Double = 0.0            // -3...3
    public var blackPoint: Double = 0.0            // -0.5...0.5
    public var whitePoint: Double = 1.0            // 0.5...1.5
    public var temperatureKelvin: Double = 6500.0  // 2500...10000 (6500 neutral)
    public var tintOffset: Double = 0.0            // -100...100
    public var sharpness: Double = 0.0             // 0...1
    public var noiseReduction: Double = 0.0        // 0...1
    public var vignette: Double = 0.0              // 0...1

    // 5-point spline curves (normalized y values for x = 0, 0.25, 0.5, 0.75, 1.0)
    public var masterCurve: [Double] = [0.0, 0.25, 0.5, 0.75, 1.0]
    public var redCurve: [Double] = [0.0, 0.25, 0.5, 0.75, 1.0]
    public var greenCurve: [Double] = [0.0, 0.25, 0.5, 0.75, 1.0]
    public var blueCurve: [Double] = [0.0, 0.25, 0.5, 0.75, 1.0]

    // Split toning / colour wheels
    public var shadowHue: Double = 0.0             // 0...360
    public var shadowSaturation: Double = 0.0      // 0...1
    public var midtoneHue: Double = 0.0            // 0...360
    public var midtoneSaturation: Double = 0.0     // 0...1
    public var highlightHue: Double = 0.0          // 0...360
    public var highlightSaturation: Double = 0.0   // 0...1

    // 8-band HSL saturation & luminance adjustments: Red, Orange, Yellow, Green, Aqua, Blue, Purple, Magenta
    public var hslHueShift: [Double] = Array(repeating: 0.0, count: 8)
    public var hslSaturation: [Double] = Array(repeating: 0.0, count: 8)
    public var hslLuminance: [Double] = Array(repeating: 0.0, count: 8)

    public init() {}

    public var hasActiveEffect: Bool {
        let identity = [0.0, 0.25, 0.5, 0.75, 1.0]
        return abs(exposureEV) > 0.005 || abs(blackPoint) > 0.005 || abs(whitePoint - 1.0) > 0.005 ||
               abs(temperatureKelvin - 6500.0) > 10.0 || abs(tintOffset) > 0.5 ||
               sharpness > 0.005 || noiseReduction > 0.005 || vignette > 0.005 ||
               shadowSaturation > 0.005 || midtoneSaturation > 0.005 || highlightSaturation > 0.005 ||
               masterCurve != identity || redCurve != identity || greenCurve != identity || blueCurve != identity ||
               hslHueShift.contains { abs($0) > 0.005 } ||
               hslSaturation.contains { abs($0) > 0.005 } ||
               hslLuminance.contains { abs($0) > 0.005 }
    }
}

public struct AGPortraitSettings: Codable, Equatable, Sendable {
    public var isEnabled: Bool = false
    /// Computational aperture simulation (NEVER represents physical lens blades on iPhone 17 Pro Max).
    public var simulatedFStop: Double = 2.8        // 1.4...16.0
    public var bokehShape: AGBokehShape = .creamy
    public var focusPointX: Double = 0.5           // 0...1
    public var focusPointY: Double = 0.45          // 0...1
    public var showDepthMap: Bool = false
    public var lightPreset: AGPortraitLightPreset = .none
    public var lightIntensity: Double = 0.35       // 0...1

    public init() {}
}

public struct AGLUTApplication: Codable, Equatable, Sendable {
    public var lutID: UUID
    public var name: String
    public var intensity: Double
    public var previewOnly: Bool

    public init(lutID: UUID, name: String, intensity: Double = 1.0, previewOnly: Bool = false) {
        self.lutID = lutID
        self.name = name
        self.intensity = intensity
        self.previewOnly = previewOnly
    }
}

public struct AGRenderConfiguration: Codable, Equatable, Sendable {
    public var processingMode: AGProcessingMode = .natural
    /// 0...100 continuous strength scaling AG's own image-processing pipeline.
    public var processingIntensity: Double = 50.0
    public var dynamicRangeLevel: AGDynamicRangeLevel = .light
    public var hdrLevel: AGHDRLevel = .auto
    /// Optional for backward compatibility with presets saved before HDR engine selection existed.
    /// When nil, prior Smart HDR mode continues to select OPcamera's processed-frame bracket.
    public var hdrCaptureStrategy: AGHDRCaptureStrategy? = nil
    public var toneFusionRecoverHighlights: Double = 0.0 // 0...1
    public var toneFusionLiftShadows: Double = 0.0       // 0...1
    /// GCam-style Dual Exposure live viewfinder sliders (-1...1 each).
    public var dualExposureHighlights: Double = 0.0
    public var dualExposureShadows: Double = 0.0
    public var style: AGStyleSettings = AGStyleSettings()
    public var beauty: AGBeautySettings = AGBeautySettings()
    public var grading: AGColorGradingSettings = AGColorGradingSettings()
    public var portrait: AGPortraitSettings = AGPortraitSettings()
    public var activeLUTs: [AGLUTApplication] = []
    public var lensCorrectionEnabled: Bool = true
    public var cropAspectRatio: AGAspectRatio? = nil

    public init() {}

    /// Older presets had no strategy key. Preserve their previous behaviour:
    /// Smart HDR means OPcamera bracket fusion; other processing modes use the camera's
    /// native processed capture unless a strategy is explicitly selected.
    public var resolvedHDRCaptureStrategy: AGHDRCaptureStrategy {
        hdrCaptureStrategy ?? (processingMode == .smartHDR ? .opcamera : .appleNative)
    }

    /// True ONLY when at least one software image-processing stage needs to run.
    /// When false, live preview bypasses Core Image & Metal shaders completely (0% GPU heat!).
    public var hasAnyActiveProcessing: Bool {
        if processingMode != .stockOff { return true }
        if dynamicRangeLevel != .off { return true }
        if abs(toneFusionRecoverHighlights) > 0.005 || abs(toneFusionLiftShadows) > 0.005 { return true }
        if abs(dualExposureHighlights) > 0.005 || abs(dualExposureShadows) > 0.005 { return true }
        if style.hasActiveEffect || grading.hasActiveEffect { return true }
        if beauty.hasActiveEffect || portrait.isEnabled { return true }
        if !activeLUTs.isEmpty { return true }
        return false
    }

    /// 100% pure native stock iPhone Camera baseline — ZERO filters, ZERO shaders, ZERO heat.
    public static var stockDefault: AGRenderConfiguration {
        var cfg = AGRenderConfiguration()
        cfg.processingMode = .stockOff
        cfg.processingIntensity = 0.0
        cfg.dynamicRangeLevel = .off
        cfg.hdrLevel = .off
        cfg.style.look = .agNeutral
        cfg.style.lookIntensity = 0.0
        cfg.style.texturePreset = .standard
        cfg.style.textureIntensity = 0.0
        cfg.beauty.isEnabled = false
        cfg.portrait.isEnabled = false
        cfg.activeLUTs = []
        return cfg
    }

    /// Neutral baseline matching minimal modification (AG Pure / Process Zero default).
    public static var pureBaseline: AGRenderConfiguration {
        var cfg = AGRenderConfiguration()
        cfg.processingMode = .pure
        cfg.processingIntensity = 0.0
        cfg.dynamicRangeLevel = .off
        cfg.hdrLevel = .off
        cfg.style.look = .agNeutral
        cfg.style.lookIntensity = 0.0
        cfg.style.texturePreset = .standard
        cfg.style.textureIntensity = 0.0
        cfg.beauty.isEnabled = false
        return cfg
    }

    public static var naturalDefault: AGRenderConfiguration {
        var cfg = AGRenderConfiguration()
        cfg.processingMode = .natural
        cfg.processingIntensity = 50.0
        cfg.dynamicRangeLevel = .light
        cfg.hdrLevel = .auto
        cfg.style.look = .agNatural
        cfg.style.lookIntensity = 1.0
        cfg.style.texturePreset = .naturalTexture
        cfg.style.textureIntensity = 0.35
        cfg.beauty.isEnabled = false
        return cfg
    }
}

// MARK: - Presets & Recipes

public struct AGCameraPreset: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var name: String
    public var exposureMode: AGExposureMode
    public var iso: Float?
    public var shutterDurationSeconds: Double?
    public var exposureBias: Float
    public var whiteBalanceKelvin: Double?
    public var whiteBalanceTint: Double?
    public var focusPosition: Float?
}

public struct AGFilmRecipe: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var name: String
    public var createdAt: Date = Date()
    public var style: AGStyleSettings
    public var grading: AGColorGradingSettings
}

public struct AGOverlaySettings: Codable, Equatable, Sendable {
    public var gridMode: AGGridMode = .off
    public var showHistogram: Bool = false
    public var showDualExposureSliders: Bool = true
    public var showLevel: Bool = false
    public var showZebra: Bool = false
    public var zebraThreshold: Double = 0.92
    public var showClippingWarnings: Bool = false
    public var showFocusPeaking: Bool = false
    public var focusPeakingThreshold: Double = 0.25
    public var showFocusLoupe: Bool = false

    public init() {}
}

/// Single centralized capture snapshot shared across live preview, still capture, and saving
/// so resolution, aspect ratio, format, processing, and Styles 3 settings never drift out of sync.
public struct IGCaptureConfiguration: Codable, Equatable, Sendable {
    public var mode: AGCameraMode
    public var format: AGCaptureFormat
    public var resolution: AGResolutionPreference
    public var aspectRatio: AGAspectRatio
    public var fitMode: IGPreviewFitMode
    public var flashMode: AGFlashMode
    public var livePhotoEnabled: Bool
    public var zeroShutterLag: Bool
    public var autoUnlockStyles3: Bool
    public var upscaleFrontTo24MP: Bool
    public var mirrorFrontCamera: Bool
    public var exposureBracketCount: Int
    public var nightDenoiseStrength: Float
    public var renderConfig: AGRenderConfiguration
}

/// Shareable GCam-XML-style `.igcam` JSON preset container.
public struct IGConfigPreset: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID = UUID()
    public var schemaVersion: Int = 1
    public var name: String
    public var author: String = "igcam user"
    public var createdAt: Date = Date()
    public var renderConfig: AGRenderConfiguration
    public var preferredCaptureFormat: AGCaptureFormat = .heif
    public var preferredAspectRatio: AGAspectRatio = .threeFour

    public init(
        name: String,
        author: String = "igcam user",
        renderConfig: AGRenderConfiguration,
        preferredCaptureFormat: AGCaptureFormat = .heif,
        preferredAspectRatio: AGAspectRatio = .threeFour
    ) {
        self.name = name
        self.author = author
        self.renderConfig = renderConfig
        self.preferredCaptureFormat = preferredCaptureFormat
        self.preferredAspectRatio = preferredAspectRatio
    }
}
