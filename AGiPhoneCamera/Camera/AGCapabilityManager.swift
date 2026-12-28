import Foundation
import AVFoundation
import CoreMedia
import Metal

public struct AGLensDescriptor: Identifiable, Equatable, Sendable {
    public let id: String               // AVCaptureDevice.uniqueID
    public let displayName: String      // e.g. "0.5×", "1×", "4×", "Front"
    public let focalLengthMM: Double    // Approximate 35mm-equivalent
    public let fStopLabel: String       // e.g. "ƒ/1.78"
    public let position: AVCaptureDevice.Position
    public let deviceTypeRaw: String
    public let isOpticalSensorCrop: Bool
    public let zoomFactor: CGFloat      // For virtual-device switch or crop step
    public let maxPhotoMegapixels: Int
    public let supportsBayerRAW: Bool
    public let supportsProRAW: Bool
    public let supportsDepth: Bool
    public let minISO: Float
    public let maxISO: Float
    public let minExposureDurationSeconds: Double
    public let maxExposureDurationSeconds: Double
}

public struct AGVideoFormatCapability: Identifiable, Equatable, Sendable {
    public let id: String
    public let resolution: AGVideoResolution
    public let maxFPS: Int
    public let supportsHDR10Bit: Bool
    public let supportsAppleLog: Bool
    public let supportsAppleLog2: Bool
    public let supportsProRes: Bool
}

public struct AGDeviceCapabilityReport: Sendable {
    public let deviceModelName: String
    public let osVersionString: String
    public let thermalState: ProcessInfo.ThermalState
    public let metalDeviceName: String
    public let availableLenses: [AGLensDescriptor]
    public let supports48MP: Bool
    public let supportsBayerRAW: Bool
    public let supportsAppleProRAW: Bool
    public let supportsLivePhotos: Bool
    public let supportsDepthDelivery: Bool
    public let availableSemanticMatteTypes: [String]
    public let supportsCameraControl: Bool
    public let supportsAppleLog: Bool
    public let supportsAppleLog2: Bool
    public let supportsProRes: Bool
    public let videoCapabilities: [AGVideoFormatCapability]
    public let limitations: [String]
}

public final class AGCapabilityManager: @unchecked Sendable {
    public static let shared = AGCapabilityManager()

    private init() {}

    public func probeCapabilities(
        photoOutput: AVCapturePhotoOutput? = nil,
        activeDeviceUniqueID: String? = nil,
        sessionSupportsControls: Bool = false
    ) -> AGDeviceCapabilityReport {
        var lenses: [AGLensDescriptor] = []
        let rearTypes: [AVCaptureDevice.DeviceType] = [
            .builtInUltraWideCamera,
            .builtInWideAngleCamera,
            .builtInTelephotoCamera
        ]

        let rearDiscovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: rearTypes,
            mediaType: .video,
            position: .back
        )

        var any48MP = false
        var anyBayer = false
        var anyProRAW = false
        var anyDepth = false
        var anyLog = false
        var anyLog2 = false
        var anyProRes = false
        var videoCaps: [AGVideoFormatCapability] = []

        for device in rearDiscovery.devices {
            let maxDim = Self.maxPhotoDimensions(for: device)
            let mp = Int((Double(maxDim.width) * Double(maxDim.height) / 1_000_000.0).rounded())
            if mp >= 40 { any48MP = true }

            // Query RAW accurately per physical device — only reuse `photoOutput` for its actual active lens!
            let rawCheck: (bayer: Bool, proRAW: Bool)
            if let po = photoOutput, activeDeviceUniqueID == device.uniqueID {
                let bayer = po.availableRawPhotoPixelFormatTypes.contains { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }
                rawCheck = (bayer, po.isAppleProRAWSupported)
            } else {
                rawCheck = Self.deviceSupportsRAW(device)
            }
            if rawCheck.bayer { anyBayer = true }
            if rawCheck.proRAW { anyProRAW = true }
            let depthOk = Self.deviceSupportsDepth(device)
            if depthOk { anyDepth = true }

            let (label, eqMM, fStop) = Self.rearLensMetadata(for: device)
            lenses.append(
                AGLensDescriptor(
                    id: device.uniqueID,
                    displayName: label,
                    focalLengthMM: eqMM,
                    fStopLabel: fStop,
                    position: .back,
                    deviceTypeRaw: device.deviceType.rawValue,
                    isOpticalSensorCrop: false,
                    zoomFactor: 1.0,
                    maxPhotoMegapixels: max(12, mp),
                    supportsBayerRAW: rawCheck.bayer,
                    supportsProRAW: rawCheck.proRAW,
                    supportsDepth: depthOk,
                    minISO: device.activeFormat.minISO,
                    maxISO: device.activeFormat.maxISO,
                    minExposureDurationSeconds: CMTimeGetSeconds(device.activeFormat.minExposureDuration),
                    maxExposureDurationSeconds: CMTimeGetSeconds(device.activeFormat.maxExposureDuration)
                )
            )

            // Add optical-quality sensor-crop steps only when backed by a 48MP sensor
            if device.deviceType == .builtInWideAngleCamera && mp >= 40 {
                lenses.append(
                    AGLensDescriptor(
                        id: device.uniqueID + "_2x_crop",
                        displayName: "2×",
                        focalLengthMM: eqMM * 2.0,
                        fStopLabel: fStop,
                        position: .back,
                        deviceTypeRaw: device.deviceType.rawValue,
                        isOpticalSensorCrop: true,
                        zoomFactor: 2.0,
                        maxPhotoMegapixels: 12,
                        supportsBayerRAW: false,
                        supportsProRAW: rawCheck.proRAW,
                        supportsDepth: depthOk,
                        minISO: device.activeFormat.minISO,
                        maxISO: device.activeFormat.maxISO,
                        minExposureDurationSeconds: CMTimeGetSeconds(device.activeFormat.minExposureDuration),
                        maxExposureDurationSeconds: CMTimeGetSeconds(device.activeFormat.maxExposureDuration)
                    )
                )
            }
            if device.deviceType == .builtInTelephotoCamera && mp >= 40 {
                lenses.append(
                    AGLensDescriptor(
                        id: device.uniqueID + "_8x_crop",
                        displayName: "8×",
                        focalLengthMM: eqMM * 2.0,
                        fStopLabel: fStop,
                        position: .back,
                        deviceTypeRaw: device.deviceType.rawValue,
                        isOpticalSensorCrop: true,
                        zoomFactor: 2.0,
                        maxPhotoMegapixels: 12,
                        supportsBayerRAW: false,
                        supportsProRAW: rawCheck.proRAW,
                        supportsDepth: depthOk,
                        minISO: device.activeFormat.minISO,
                        maxISO: device.activeFormat.maxISO,
                        minExposureDurationSeconds: CMTimeGetSeconds(device.activeFormat.minExposureDuration),
                        maxExposureDurationSeconds: CMTimeGetSeconds(device.activeFormat.maxExposureDuration)
                    )
                )
            }

            let caps = Self.videoCapabilities(for: device)
            for cap in caps {
                if cap.supportsAppleLog { anyLog = true }
                if cap.supportsAppleLog2 { anyLog2 = true }
                if cap.supportsProRes { anyProRes = true }
                if !videoCaps.contains(where: { $0.resolution == cap.resolution && $0.maxFPS == cap.maxFPS }) {
                    videoCaps.append(cap)
                }
            }
        }

        // Front camera (Center Stage 18MP on iPhone 17 Pro Max / TrueDepth / Wide fallback)
        let frontDiscovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInTrueDepthCamera, .builtInWideAngleCamera],
            mediaType: .video,
            position: .front
        )
        if let front = frontDiscovery.devices.first(where: { $0.deviceType == .builtInTrueDepthCamera && Self.deviceSupportsDepth($0) }) ?? frontDiscovery.devices.first {
            let maxDim = Self.maxPhotoDimensions(for: front)
            let mp = Int((Double(maxDim.width) * Double(maxDim.height) / 1_000_000.0).rounded())
            let rawCheck: (bayer: Bool, proRAW: Bool)
            if let po = photoOutput, activeDeviceUniqueID == front.uniqueID {
                let bayer = po.availableRawPhotoPixelFormatTypes.contains { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }
                rawCheck = (bayer, po.isAppleProRAWSupported)
            } else {
                rawCheck = Self.deviceSupportsRAW(front)
            }
            lenses.append(
                AGLensDescriptor(
                    id: front.uniqueID,
                    displayName: "Front",
                    focalLengthMM: 23.0,
                    fStopLabel: "ƒ/1.9",
                    position: .front,
                    deviceTypeRaw: front.deviceType.rawValue,
                    isOpticalSensorCrop: false,
                    zoomFactor: 1.0,
                    maxPhotoMegapixels: max(12, mp),
                    supportsBayerRAW: rawCheck.bayer,
                    supportsProRAW: rawCheck.proRAW,
                    supportsDepth: Self.deviceSupportsDepth(front),
                    minISO: front.activeFormat.minISO,
                    maxISO: front.activeFormat.maxISO,
                    minExposureDurationSeconds: CMTimeGetSeconds(front.activeFormat.minExposureDuration),
                    maxExposureDurationSeconds: CMTimeGetSeconds(front.activeFormat.maxExposureDuration)
                )
            )
        }

        let livePhotosSupported = photoOutput?.isLivePhotoCaptureSupported ?? false
        let depthSupported = photoOutput?.isDepthDataDeliverySupported ?? anyDepth
        let matteTypes = (photoOutput?.availableSemanticSegmentationMatteTypes ?? []).map { $0.rawValue }
        if let po = photoOutput {
            if po.availableRawPhotoPixelFormatTypes.contains(where: { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }) { anyBayer = true }
            if po.isAppleProRAWSupported { anyProRAW = true }
        }

        let os = ProcessInfo.processInfo.operatingSystemVersion
        let osStr = "iOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        let gpuName = MTLCreateSystemDefaultDevice()?.name ?? "CPU Core Image Fallback"

        let limitations = [
            "Physical variable aperture (ƒ/1.48–ƒ/4.0) requires iPhone 18 Pro Max hardware; Portrait aperture control is computational simulation.",
            "Apple's native Photographic Styles 3 ISP API is not publicly available to third-party apps; AG uses an independent Metal/Core Image/Vision engine.",
            "Bayer RAW DNG is the closest low-processing path; AVFoundation cannot disable 100% of internal Apple sensor ISP calibration.",
            "Long exposures longer than hardware maxExposureDuration (~1s) are performed via multi-frame computational stacking."
        ]

        lenses.sort { a, b in
            if a.position != b.position { return a.position == .back }
            return a.focalLengthMM < b.focalLengthMM
        }

        return AGDeviceCapabilityReport(
            deviceModelName: Self.hardwareIdentifier(),
            osVersionString: osStr,
            thermalState: ProcessInfo.processInfo.thermalState,
            metalDeviceName: gpuName,
            availableLenses: lenses,
            supports48MP: any48MP,
            supportsBayerRAW: anyBayer,
            supportsAppleProRAW: anyProRAW,
            supportsLivePhotos: livePhotosSupported,
            supportsDepthDelivery: depthSupported,
            availableSemanticMatteTypes: matteTypes,
            supportsCameraControl: sessionSupportsControls,
            supportsAppleLog: anyLog,
            supportsAppleLog2: anyLog2,
            supportsProRes: anyProRes,
            videoCapabilities: videoCaps.sorted { $0.resolution.width > $1.resolution.width || ($0.resolution == $1.resolution && $0.maxFPS > $1.maxFPS) },
            limitations: limitations
        )
    }

    public static func maxPhotoDimensions(for device: AVCaptureDevice) -> CMVideoDimensions {
        var best = CMVideoDimensions(width: 0, height: 0)
        for fmt in device.formats {
            for dim in fmt.supportedMaxPhotoDimensions {
                if Int64(dim.width) * Int64(dim.height) > Int64(best.width) * Int64(best.height) {
                    best = dim
                }
            }
        }
        return best
    }

    /// Returns the largest photo dimensions supported by the current active format.
    /// AVCapturePhotoOutput requires maxPhotoDimensions to come from this exact format.
    public static func activeFormatMaxPhotoDimensions(for device: AVCaptureDevice) -> CMVideoDimensions {
        device.activeFormat.supportedMaxPhotoDimensions.max {
            Int64($0.width) * Int64($0.height) < Int64($1.width) * Int64($1.height)
        } ?? CMVideoDimensions(width: 0, height: 0)
    }

    /// Selects the closest supported `CMVideoDimensions` matching a user's `12MP / 24MP / 48MP` preference.
    /// Never returns dimensions larger than `outputCeiling` (avoids `AVCapturePhotoOutput` exceptions).
    public static func bestPhotoDimensions(
        from supported: [CMVideoDimensions],
        preference: AGResolutionPreference,
        outputCeiling: CMVideoDimensions? = nil
    ) -> CMVideoDimensions? {
        let valid = supported.filter { dim in
            guard dim.width > 0 && dim.height > 0 else { return false }
            if let ceil = outputCeiling, ceil.width > 0 && ceil.height > 0 {
                return Int64(dim.width) * Int64(dim.height) <= Int64(ceil.width) * Int64(ceil.height)
            }
            return true
        }
        guard !valid.isEmpty else { return nil }
        let targetPixels = Double(preference.targetMegapixels) * 1_000_000.0
        return valid.min { a, b in
            let da = abs(Double(Int64(a.width) * Int64(a.height)) - targetPixels)
            let db = abs(Double(Int64(b.width) * Int64(b.height)) - targetPixels)
            return da < db
        }
    }

    private static func rearLensMetadata(for device: AVCaptureDevice) -> (String, Double, String) {
        switch device.deviceType {
        case .builtInUltraWideCamera:
            return ("0.5×", 13.0, "ƒ/2.2")
        case .builtInWideAngleCamera:
            return ("1×", 24.0, "ƒ/1.78")
        case .builtInTelephotoCamera:
            return ("4×", 100.0, "ƒ/2.8")
        default:
            return ("1×", 24.0, "ƒ/1.8")
        }
    }

    private static func deviceSupportsRAW(_ device: AVCaptureDevice) -> (bayer: Bool, proRAW: Bool) {
        let session = AVCaptureSession()
        let output = AVCapturePhotoOutput()
        guard let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input),
              session.canAddOutput(output) else {
            return (false, false)
        }
        session.beginConfiguration()
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
        let bayer = output.availableRawPhotoPixelFormatTypes.contains { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }
        let pro = output.isAppleProRAWSupported
        return (bayer, pro)
    }

    private static func deviceSupportsDepth(_ device: AVCaptureDevice) -> Bool {
        device.formats.contains { !$0.supportedDepthDataFormats.isEmpty }
    }

    private static func videoCapabilities(for device: AVCaptureDevice) -> [AGVideoFormatCapability] {
        var results: [AGVideoFormatCapability] = []
        for fmt in device.formats {
            let desc = CMVideoFormatDescriptionGetDimensions(fmt.formatDescription)
            let res: AGVideoResolution
            if desc.width >= 3840 {
                res = .k4
            } else if desc.width >= 1920 {
                res = .p1080
            } else {
                continue
            }
            let maxFPS = Int((fmt.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 30).rounded())
            let subType = CMFormatDescriptionGetMediaSubType(fmt.formatDescription)
            let hdr10 = (subType == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
            let hasLog = fmt.supportedColorSpaces.contains(.appleLog)
            var hasLog2 = false
            if #available(iOS 26.0, *) {
                hasLog2 = fmt.supportedColorSpaces.contains(.appleLog2)
            }
            let hasProRes = (subType == kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange)
            results.append(
                AGVideoFormatCapability(
                    id: "\(res.rawValue)_\(maxFPS)_\(subType)",
                    resolution: res,
                    maxFPS: maxFPS,
                    supportsHDR10Bit: hdr10,
                    supportsAppleLog: hasLog,
                    supportsAppleLog2: hasLog2,
                    supportsProRes: hasProRes
                )
            )
        }
        return results
    }

    public static func preferredPixelFormat(from available: [OSType], prefer10Bit: Bool) -> OSType {
        if prefer10Bit, available.contains(kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange) {
            return kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        }
        // TN3121 recommendation: prefer native bi-planar YUV 420f over 32BGRA (~2.6× lower bandwidth).
        if available.contains(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) {
            return kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        }
        if available.contains(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) {
            return kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        }
        return available.first ?? kCVPixelFormatType_32BGRA
    }

    public static func hardwareIdentifier() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let mirror = Mirror(reflecting: systemInfo.machine)
        let id = mirror.children.reduce("") { acc, elem in
            guard let value = elem.value as? Int8, value != 0 else { return acc }
            return acc + String(UnicodeScalar(UInt8(value)))
        }
        return id.isEmpty ? "iPhone" : id
    }
}
