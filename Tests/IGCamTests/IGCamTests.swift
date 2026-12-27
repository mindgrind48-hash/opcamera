import XCTest
import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import ImageIO
@testable import OPcamera

final class IGCamTests: XCTestCase {
    func testDevicePointMappingForSquareFrontSensorAndRearSensor() {
        // iPhone 17 Pro Max square Center Stage front sensor in portrait has rotationAngle = 0°
        let p = CGPoint(x: 0.25, y: 0.40)

        let front0Mirrored = AGMath.devicePointForViewPoint(p, rotationAngle: 0, isMirrored: true)
        XCTAssertEqual(front0Mirrored.x, 0.75, accuracy: 0.001)
        XCTAssertEqual(front0Mirrored.y, 0.40, accuracy: 0.001)

        let front0Unmirrored = AGMath.devicePointForViewPoint(p, rotationAngle: 0, isMirrored: false)
        XCTAssertEqual(front0Unmirrored.x, 0.25, accuracy: 0.001)
        XCTAssertEqual(front0Unmirrored.y, 0.40, accuracy: 0.001)

        // Rear camera in portrait typically uses rotationAngle = 90°
        let rear90 = AGMath.devicePointForViewPoint(p, rotationAngle: 90, isMirrored: false)
        XCTAssertEqual(rear90.x, 0.40, accuracy: 0.001)
        XCTAssertEqual(rear90.y, 0.75, accuracy: 0.001)

        // Landscape angles
        let rot180 = AGMath.devicePointForViewPoint(p, rotationAngle: 180, isMirrored: false)
        XCTAssertEqual(rot180.x, 0.75, accuracy: 0.001)
        XCTAssertEqual(rot180.y, 0.60, accuracy: 0.001)

        let rot270 = AGMath.devicePointForViewPoint(p, rotationAngle: 270, isMirrored: false)
        XCTAssertEqual(rot270.x, 0.60, accuracy: 0.001)
        XCTAssertEqual(rot270.y, 0.25, accuracy: 0.001)
    }

    func testGCamFaceRetouchPresets() {
        var beauty = AGBeautySettings()
        beauty.apply(preset: .natural)
        XCTAssertTrue(beauty.isEnabled)
        XCTAssertGreaterThan(beauty.skinTexture, beauty.skinSmoothing, "Natural preset should prioritize pore retention over smoothing")

        beauty.apply(preset: .smooth)
        XCTAssertTrue(beauty.isEnabled)
        XCTAssertGreaterThan(beauty.skinSmoothing, 0.6)

        beauty.apply(preset: .off)
        XCTAssertFalse(beauty.isEnabled)
        XCTAssertFalse(beauty.hasActiveEffect)
    }

    func testConfigPresetJSONRoundTrip() throws {
        var cfg = AGRenderConfiguration.naturalDefault
        cfg.dualExposureHighlights = -0.35
        cfg.dualExposureShadows = 0.45
        cfg.beauty.apply(preset: .natural)
        cfg.style.look = .igTrueSkin

        let preset = IGConfigPreset(
            name: "Daylight Portrait",
            renderConfig: cfg,
            preferredCaptureFormat: .heif,
            preferredAspectRatio: .threeFour
        )
        let data = try JSONEncoder().encode(preset)
        let decoded = try JSONDecoder().decode(IGConfigPreset.self, from: data)
        XCTAssertEqual(decoded.name, "Daylight Portrait")
        XCTAssertEqual(decoded.renderConfig.dualExposureHighlights, -0.35, accuracy: 0.001)
        XCTAssertEqual(decoded.renderConfig.dualExposureShadows, 0.45, accuracy: 0.001)
        XCTAssertEqual(decoded.renderConfig.style.look, .igTrueSkin)
        XCTAssertEqual(decoded.preferredAspectRatio, .threeFour)
    }

    func testTopShotSharpnessRanksSharpFrameHigher() {
        let w = 16, h = 16
        let flat = [UInt8](repeating: 120, count: w * h * 4)
        var sharp = flat
        for y in 4..<12 {
            for x in 4..<12 {
                let v: UInt8 = ((x + y) % 2 == 0) ? 245 : 15
                let off = (y * w + x) * 4
                sharp[off] = v; sharp[off + 1] = v; sharp[off + 2] = v; sharp[off + 3] = 255
            }
        }
        let sFlat = IGTopShotAnalyzer.computeSharpness(bytes: flat, width: w, height: h)
        let sSharp = IGTopShotAnalyzer.computeSharpness(bytes: sharp, width: w, height: h)
        XCTAssertGreaterThan(sSharp, sFlat + 50.0)
    }

    func testSuperRes24MPHonestLabeling() {
        // Simulated 18MP front photo (4242x4242 ≈ 17.99MP)
        let img18 = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 4242, height: 4242))
        let res18 = IGSuperResEngine.upscaleTo24MPIfNeeded(img18)
        XCTAssertTrue(res18.wasUpscaled)
        XCTAssertTrue(res18.label.contains("Upscaled"))

        // Simulated native 24MP photo (5712x4284 ≈ 24.47MP)
        let img24 = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 5712, height: 4284))
        let res24 = IGSuperResEngine.upscaleTo24MPIfNeeded(img24)
        XCTAssertFalse(res24.wasUpscaled)
        XCTAssertTrue(res24.label.contains("Native"))
    }

    func testAstroTripodDetection() {
        XCTAssertTrue(IGAstrophotographyEngine.isTripodSteady(stabilityScore: 0.98))
        XCTAssertFalse(IGAstrophotographyEngine.isTripodSteady(stabilityScore: 0.72))
    }

    func testStyles3BridgeHandlesInvalidDataGracefully() {
        let bridge = IGStyles3Bridge()
        XCTAssertEqual(bridge.eligibility(of: Data("not-a-heic".utf8)), .unsupported)
    }

    func testBundledStylePortDonorProfilesExist() {
        XCTAssertNotNil(Bundle.main.url(forResource: "manifest", withExtension: "json", subdirectory: "Profiles/48-12"))
        XCTAssertNotNil(Bundle.main.url(forResource: "manifest", withExtension: "json", subdirectory: "Profiles/45-15"))
    }

    func testStockDefaultIsZeroOverheadPassthrough() {
        let cfg = AGRenderConfiguration.stockDefault
        XCTAssertEqual(cfg.processingMode, .stockOff)
        XCTAssertFalse(cfg.hasAnyActiveProcessing)
        XCTAssertFalse(cfg.beauty.hasActiveEffect)
        XCTAssertFalse(cfg.style.hasActiveEffect)
        XCTAssertFalse(cfg.grading.hasActiveEffect)

        let pipeline = AGImagePipeline()
        let src = CIImage(color: CIColor(red: 0.5, green: 0.4, blue: 0.3)).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32))
        let out = pipeline.process(src, configuration: cfg, isFinalCapture: false)
        XCTAssertTrue(out === src, "Stock default live preview must bypass every Core Image filter!")
    }

    func testLiveBeautyWithoutMaskDoesNotAllocateOrCrash() {
        let beauty = AGBeautyEngine()
        var settings = AGBeautySettings()
        settings.apply(preset: .smooth)
        let src = CIImage(color: CIColor(red: 0.8, green: 0.65, blue: 0.55)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
        let out = beauty.apply(src, settings: settings, skinMask: nil, isLivePreview: true)
        XCTAssertTrue(out === src, "Live beauty must safely return input while async Vision mask computes")
    }

    @MainActor
    func testSettingsRememberToggleAndResetAll() {
        let suite = "igcam.test.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suite)!
        defer { ud.removePersistentDomain(forName: suite) }

        let s1 = AGSettingsStore(defaults: ud)
        XCTAssertFalse(s1.persistSettingsAcrossLaunches)
        XCTAssertTrue(s1.autoUnlockStyles3OnSave, "Still-photo Styles 3 metadata unlock should be enabled by default")
        XCTAssertEqual(s1.renderConfig.processingMode, .stockOff)
        XCTAssertFalse(s1.needsGPUViewfinder)

        // With Remember OFF, fresh launch reverts to pure stock camera
        s1.renderConfig.style.look = .igMoodyCinema
        s1.renderConfig.style.lookIntensity = 0.8
        s1.save()
        let s2 = AGSettingsStore(defaults: ud)
        XCTAssertEqual(s2.renderConfig.processingMode, .stockOff)
        XCTAssertFalse(s2.needsGPUViewfinder)

        // With Remember ON, settings persist across launches
        s2.persistSettingsAcrossLaunches = true
        s2.applyFaceRetouchPreset(.smooth)
        s2.autoUnlockStyles3OnSave = true
        s2.save()
        let s3 = AGSettingsStore(defaults: ud)
        XCTAssertTrue(s3.persistSettingsAcrossLaunches)
        XCTAssertTrue(s3.renderConfig.beauty.isEnabled)
        XCTAssertTrue(s3.autoUnlockStyles3OnSave)

        // Reset whole camera clears everything cleanly
        s3.resetAllToStockDefaults()
        XCTAssertFalse(s3.persistSettingsAcrossLaunches)
        XCTAssertFalse(s3.renderConfig.hasAnyActiveProcessing)
        XCTAssertTrue(s3.autoUnlockStyles3OnSave, "Reset should restore the still-photo Styles 3 default")
        XCTAssertFalse(s3.needsGPUViewfinder)
    }

    func testBestPhotoDimensionsSelectionMatches12_24_48MP() {
        let supported = [
            CMVideoDimensions(width: 4032, height: 3024), // ~12.2MP
            CMVideoDimensions(width: 5712, height: 4284), // ~24.5MP
            CMVideoDimensions(width: 8064, height: 6048)  // ~48.8MP
        ]
        XCTAssertEqual(AGCapabilityManager.bestPhotoDimensions(from: supported, preference: .standard12MP)?.width, 4032)
        XCTAssertEqual(AGCapabilityManager.bestPhotoDimensions(from: supported, preference: .balanced24MP)?.width, 5712)
        XCTAssertEqual(AGCapabilityManager.bestPhotoDimensions(from: supported, preference: .max48MP)?.width, 8064)
        // Output ceiling clamp must never pick a dimension larger than output ceiling
        let ceiling = CMVideoDimensions(width: 5712, height: 4284)
        XCTAssertEqual(AGCapabilityManager.bestPhotoDimensions(from: supported, preference: .max48MP, outputCeiling: ceiling)?.width, 5712)
    }

    func testFitAndFillFocusCoordinateRoundTrip() {
        // Square front sensor (1000x1000) fitted inside tall portrait screen (400x800)
        let sqImg = CGSize(width: 1000, height: 1000)
        let screen = CGSize(width: 400, height: 800)

        let fitRect = AGMath.imageDisplayRect(imageSize: sqImg, containerSize: screen, fitMode: .fit)
        XCTAssertEqual(fitRect.minY, 200, accuracy: 0.5)
        XCTAssertEqual(fitRect.height, 400, accuracy: 0.5)

        // Tap inside top letterbox bar in Fit mode must return nil
        XCTAssertNil(AGMath.normalizedImagePoint(fromViewTap: CGPoint(x: 200, y: 50), imageSize: sqImg, containerSize: screen, fitMode: .fit))

        // Tap inside displayed square image maps accurately and round-trips to same screen pixel
        let tap = CGPoint(x: 100, y: 300) // 25% across, 25% down inside the fitted square
        let norm = AGMath.normalizedImagePoint(fromViewTap: tap, imageSize: sqImg, containerSize: screen, fitMode: .fit)!
        XCTAssertEqual(norm.x, 0.25, accuracy: 0.001)
        XCTAssertEqual(norm.y, 0.25, accuracy: 0.001)
        let back = AGMath.viewPoint(fromNormalizedImagePoint: norm, imageSize: sqImg, containerSize: screen, fitMode: .fit)
        XCTAssertEqual(back.x, tap.x, accuracy: 0.5)
        XCTAssertEqual(back.y, tap.y, accuracy: 0.5)
    }

    func testPortraitWithoutDepthOrPersonMaskDoesNotInventFakeCircleBlur() throws {
        let engine = AGPortraitEngine()
        let renderer = AGMetalRenderer()
        let src = CIImage(color: CIColor(red: 0.3, green: 0.6, blue: 0.9)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
        var settings = AGPortraitSettings()
        settings.isEnabled = true
        settings.simulatedFStop = 1.4
        let out = engine.apply(src, settings: settings, depthMap: nil, personMask: nil)
        XCTAssertEqual(out.extent, src.extent)
        let inPx = try XCTUnwrap(renderer.renderToRGBA8(src))
        let outPx = try XCTUnwrap(renderer.renderToRGBA8(out))
        XCTAssertEqual(inPx.bytes, outPx.bytes)
    }

    @MainActor
    func testAllPreferencesPersistWhenRememberIsEnabled() {
        let suite = "igcam.prefs.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suite)!
        defer { ud.removePersistentDomain(forName: suite) }

        let s1 = AGSettingsStore(defaults: ud)
        s1.persistSettingsAcrossLaunches = true
        s1.captureFormat = .proRAW
        s1.resolution = .max48MP
        s1.aspectRatio = .oneOne
        s1.previewFitMode = .fill
        s1.videoResolution = .k4
        s1.videoFPS = 60
        s1.mirrorFrontCamera = false
        s1.livePhotoEnabled = true
        s1.save()

        let s2 = AGSettingsStore(defaults: ud)
        XCTAssertEqual(s2.captureFormat, .proRAW)
        XCTAssertEqual(s2.resolution, .max48MP)
        XCTAssertEqual(s2.aspectRatio, .oneOne)
        XCTAssertEqual(s2.previewFitMode, .fill)
        XCTAssertEqual(s2.videoResolution, .k4)
        XCTAssertEqual(s2.videoFPS, 60)
        XCTAssertFalse(s2.mirrorFrontCamera)
        XCTAssertTrue(s2.livePhotoEnabled)
    }

    func testConsolidatedModesRemoveDuplicateNightAndPro() {
        let names = AGCameraMode.allCases.map { $0.rawValue }
        XCTAssertTrue(names.contains("Night Sight"))
        XCTAssertFalse(names.contains("Night"))
        XCTAssertFalse(names.contains("Pro"))
    }

    func testVideoWriterPreserves10BitForHDRAndLog() {
        XCTAssertEqual(AGVideoEngine.preferredWriterPixelFormat(for: .sdr), kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        XCTAssertEqual(AGVideoEngine.preferredWriterPixelFormat(for: .hdrHLG), kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
        XCTAssertEqual(AGVideoEngine.preferredWriterPixelFormat(for: .appleLog), kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
        XCTAssertEqual(AGVideoEngine.preferredWriterPixelFormat(for: .appleLog2), kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
    }

    func testVideoWriterRespectsPortraitAndLandscapeDimensions() {
        let land = AGVideoEngine.resolvedDimensions(for: .k4, portrait: false)
        XCTAssertEqual(land.width, 3840)
        XCTAssertEqual(land.height, 2160)

        let port = AGVideoEngine.resolvedDimensions(for: .k4, portrait: true)
        XCTAssertEqual(port.width, 2160)
        XCTAssertEqual(port.height, 3840)
    }

    func testSquareSensorVideoOrientationUsesDeviceOrientation() {
        let square = CGSize(width: 1920, height: 1920)
        XCTAssertTrue(AGVideoEngine.isPortraitOrientation(imageSize: square, deviceOrientation: .portrait))
        XCTAssertTrue(AGVideoEngine.isPortraitOrientation(imageSize: square, deviceOrientation: .faceUp))
        XCTAssertFalse(AGVideoEngine.isPortraitOrientation(imageSize: square, deviceOrientation: .landscapeLeft))
        XCTAssertFalse(AGVideoEngine.isPortraitOrientation(imageSize: square, deviceOrientation: .landscapeRight))

        // Non-square rear sensor still trusts actual rotated frame aspect
        XCTAssertTrue(AGVideoEngine.isPortraitOrientation(imageSize: CGSize(width: 1080, height: 1920), deviceOrientation: .landscapeLeft))
        XCTAssertFalse(AGVideoEngine.isPortraitOrientation(imageSize: CGSize(width: 1920, height: 1080), deviceOrientation: .portrait))
    }

    func testAppleLogColorHandlingBypassesRec709Conversion() {
        XCTAssertFalse(AGVideoEngine.shouldBypassColorConversion(for: .sdr))
        XCTAssertFalse(AGVideoEngine.shouldBypassColorConversion(for: .hdrHLG))
        XCTAssertTrue(AGVideoEngine.shouldBypassColorConversion(for: .appleLog))
        XCTAssertTrue(AGVideoEngine.shouldBypassColorConversion(for: .appleLog2))
        XCTAssertNotNil(AGVideoEngine.preferredColorProperties(for: .hdrHLG))
        XCTAssertNil(AGVideoEngine.preferredColorProperties(for: .appleLog), "Apple Log leaves nclc unset so hardware LogTransferFunction stays authoritative")
        XCTAssertNil(AGVideoEngine.preferredColorProperties(for: .appleLog2), "Apple Log 2 uses Apple Gamut from hardware attachments, not hardcoded BT.2020")
    }

    func testVideoCodecPromotionFor10BitProfiles() {
        let promoted = AGVideoEngine.resolvedCodec(requested: .h264, colorProfile: .appleLog)
        XCTAssertEqual(promoted.codec, .hevc)
        XCTAssertTrue(promoted.didPromote)

        let hlgHEVC = AGVideoEngine.resolvedCodec(requested: .hevc, colorProfile: .hdrHLG)
        XCTAssertEqual(hlgHEVC.codec, .hevc)
        XCTAssertFalse(hlgHEVC.didPromote)

        let sdrH264 = AGVideoEngine.resolvedCodec(requested: .h264, colorProfile: .sdr)
        XCTAssertEqual(sdrH264.codec, .h264)
        XCTAssertFalse(sdrH264.didPromote)
    }

    func testBalancedBracketTrimKeepsZeroEVCentered() {
        let offsets: [Float] = [-2.0, -1.0, 0.0, 1.0, 2.0]
        let trimmed = AGMath.trimBracketOffsetsBalanced(offsets, maxCount: 3)
        XCTAssertEqual(trimmed, [-1.0, 0.0, 1.0])
        XCTAssertEqual(AGMath.trimBracketOffsetsBalanced(offsets, maxCount: 1), [0.0])
        XCTAssertEqual(AGMath.trimBracketOffsetsBalanced(offsets, maxCount: 5), offsets)
    }

    func testCropAwareFocusPointMapsInsideSensorBounds() {
        // 4:3 portrait sensor cropped to 1:1 square inside 400x800 screen
        let sensor = CGSize(width: 3000, height: 4000)
        let screen = CGSize(width: 400, height: 800)
        let centerTap = CGPoint(x: 200, y: 400)
        let norm = AGMath.cropAwareNormalizedImagePoint(fromViewTap: centerTap, imageSize: sensor, aspectRatio: 1.0, containerSize: screen, fitMode: .fit)!
        XCTAssertEqual(norm.x, 0.5, accuracy: 0.001)
        XCTAssertEqual(norm.y, 0.5, accuracy: 0.001)

        // Top edge of 1:1 crop corresponds to y = 500/4000 = 0.125 in full 3000x4000 sensor
        let topEdge = AGMath.cropAwareNormalizedImagePoint(fromViewTap: CGPoint(x: 200, y: 200), imageSize: sensor, aspectRatio: 1.0, containerSize: screen, fitMode: .fit)!
        XCTAssertEqual(topEdge.y, 0.125, accuracy: 0.005)
        let roundTrip = AGMath.cropAwareViewPoint(fromNormalizedImagePoint: topEdge, imageSize: sensor, aspectRatio: 1.0, containerSize: screen, fitMode: .fit)
        XCTAssertEqual(roundTrip.y, 200, accuracy: 1.0)
    }

    @MainActor
    func testResetAllAlsoResetsVideoAndStoragePreferences() {
        let suite = "igcam.resetvideo.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suite)!
        defer { ud.removePersistentDomain(forName: suite) }

        let s = AGSettingsStore(defaults: ud)
        s.videoResolution = .p1080
        s.videoFPS = 60
        s.videoCodec = .proRes422
        s.videoColorProfile = .appleLog
        s.videoStabilizationEnabled = false
        s.applyEffectsToVideo = true
        s.controlPanelPlacement = .top
        s.recordToExternalStorage = true
        s.externalStoragePath = "/tmp/fake"
        s.resetAllToStockDefaults()

        XCTAssertEqual(s.videoResolution, .k4)
        XCTAssertEqual(s.videoFPS, 30)
        XCTAssertEqual(s.videoCodec, .hevc)
        XCTAssertEqual(s.videoColorProfile, .sdr)
        XCTAssertTrue(s.videoStabilizationEnabled)
        XCTAssertFalse(s.applyEffectsToVideo)
        XCTAssertEqual(s.controlPanelPlacement, .top)
        XCTAssertFalse(s.recordToExternalStorage)
        XCTAssertNil(s.externalStoragePath)
        XCTAssertNil(s.externalStorageBookmark)
        XCTAssertEqual(s.astroMaxSeconds, 24.0)
        XCTAssertEqual(s.longExposureDurationSeconds, 4.0)
        XCTAssertEqual(s.longExposureMode, .waterSmoothing)
        XCTAssertEqual(s.exposureBracketCount, 3)
        XCTAssertEqual(s.focusBracketCount, 5)
        XCTAssertEqual(s.intervalometerSeconds, 3.0)
        XCTAssertEqual(s.intervalometerCount, 5)
        XCTAssertTrue(s.preserveOriginals)
        XCTAssertTrue(s.hapticsEnabled)
    }

    func testLegacyCameraModeNamesDecodeCleanly() throws {
        let night = try JSONDecoder().decode(AGCameraMode.self, from: Data("\"Night\"".utf8))
        XCTAssertEqual(night, .nightSight)
        let pro = try JSONDecoder().decode(AGCameraMode.self, from: Data("\"Pro\"".utf8))
        XCTAssertEqual(pro, .photo)
    }

    func testEncodeImageNormalizesEXIFAndTIFFOrientationForRenderedPixels() throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 160, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let cg = ctx.makeImage() else {
            return XCTFail("Failed creating synthetic CGImage")
        }
        // encodeImage receives an already-oriented CGImage, so metadata must not rotate it again.
        let metadata: [String: Any] = [
            kCGImagePropertyOrientation as String: 6,
            kCGImagePropertyTIFFDictionary as String: [kCGImagePropertyTIFFOrientation as String: 6]
        ]
        let encoded = try XCTUnwrap(AGCaptureEngine.encodeImage(cg, as: .jpeg, metadata: metadata))
        let dimensions = try XCTUnwrap(AGCaptureEngine.imageDimensions(from: encoded))
        XCTAssertEqual(dimensions.width, 40)
        XCTAssertEqual(dimensions.height, 20)

        let source = try XCTUnwrap(CGImageSourceCreateWithData(encoded as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual((properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue, 1)
        let tiff = try XCTUnwrap(properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])
        XCTAssertEqual((tiff[kCGImagePropertyTIFFOrientation] as? NSNumber)?.intValue, 1)
    }

    func testPortraitSettingsNeverForceSoftwareBlurOverNativeDepthCapture() {
        var settings = AGPortraitSettings()
        settings.isEnabled = true
        XCTAssertFalse(AGPortraitEngine.requiresSoftwareRender(for: settings))

        settings.simulatedFStop = 1.4
        XCTAssertFalse(AGPortraitEngine.requiresSoftwareRender(for: settings), "Keep native depth/ƒ editing in Apple Photos")

        settings.simulatedFStop = 2.8
        settings.lightPreset = .contour
        XCTAssertFalse(AGPortraitEngine.requiresSoftwareRender(for: settings), "Do not bake fake Portrait lighting into source pixels")

        settings.lightPreset = .none
        settings.showDepthMap = true
        XCTAssertFalse(AGPortraitEngine.requiresSoftwareRender(for: settings), "Depth-map inspection is an overlay, not a blur stage")
    }

    // MARK: - Round 7 Regression Tests

    func testCaptureOperationBlocksCameraChangesAndFlagsCancellable() {
        XCTAssertFalse(IGCaptureOperation.idle.blocksCameraChanges)
        XCTAssertTrue(IGCaptureOperation.stillCapture.blocksCameraChanges)
        XCTAssertTrue(IGCaptureOperation.focusStack.blocksCameraChanges)
        XCTAssertTrue(IGCaptureOperation.longExposure.blocksCameraChanges)
        XCTAssertTrue(IGCaptureOperation.astro.blocksCameraChanges)
        XCTAssertTrue(IGCaptureOperation.panorama.blocksCameraChanges)
        XCTAssertTrue(IGCaptureOperation.videoRecording.blocksCameraChanges)
        XCTAssertTrue(IGCaptureOperation.videoFinishing.blocksCameraChanges)

        XCTAssertTrue(IGCaptureOperation.focusStack.isCancellable)
        XCTAssertTrue(IGCaptureOperation.videoRecording.isCancellable)
        XCTAssertFalse(IGCaptureOperation.stillCapture.isCancellable)
        XCTAssertFalse(IGCaptureOperation.videoFinishing.isCancellable)
    }

    func testPanoramaSessionTrackerIsolatesLateRendersAndFinalizesOnce() {
        let tracker = IGPanoramaSessionTracker()
        let s1 = tracker.beginSession(maxFrames: 2)
        XCTAssertTrue(tracker.requestFrame(sessionID: s1))
        XCTAssertTrue(tracker.requestFrame(sessionID: s1))
        XCTAssertFalse(tracker.requestFrame(sessionID: s1))

        XCTAssertEqual(tracker.claimPendingFrame(), s1)
        XCTAssertEqual(tracker.claimPendingFrame(), s1)
        XCTAssertNil(tracker.claimPendingFrame())

        // Finalize session 1 (idempotent: returns true exactly once!)
        XCTAssertTrue(tracker.finalizeSession(sessionID: s1))
        XCTAssertFalse(tracker.finalizeSession(sessionID: s1))

        // Start session 2 while both s1 renders are still in flight
        let s2 = tracker.beginSession(maxFrames: 2)
        XCTAssertTrue(tracker.requestFrame(sessionID: s2))
        XCTAssertEqual(tracker.claimPendingFrame(), s2)

        // Late s1 renders finish: rejected, s1 pruned, s2 inFlight untouched!
        XCTAssertFalse(tracker.completeRender(sessionID: s1, succeeded: true))
        XCTAssertFalse(tracker.completeRender(sessionID: s1, succeeded: true))
        XCTAssertEqual(tracker.snapshot(sessionID: s2)?.inFlight, 1)
        XCTAssertEqual(tracker.snapshot(sessionID: s2)?.accepted, 0)
        XCTAssertNil(tracker.snapshot(sessionID: s1))

        // Completing s2 render accepts frame cleanly
        XCTAssertTrue(tracker.completeRender(sessionID: s2, succeeded: true))
        XCTAssertEqual(tracker.snapshot(sessionID: s2)?.accepted, 1)
        XCTAssertEqual(tracker.snapshot(sessionID: s2)?.inFlight, 0)
        XCTAssertTrue(tracker.finalizeSession(sessionID: s2))
        XCTAssertEqual(tracker.trackedSessionCount, 0)
    }

    func testCallbackRegistryAllowsReEntrantClearAndConcurrentDelivery() {
        let registry = IGCameraCallbackRegistry()
        let exp = expectation(description: "re-entrant clear did not deadlock")
        var hitCount = 0

        registry.setLifecycleHandler { _ in
            hitCount += 1
            registry.setLifecycleHandler(nil)
            exp.fulfill()
        }
        registry.invokeLifecycleEvent(.interrupted("test"))
        wait(for: [exp], timeout: 2.0)
        XCTAssertEqual(hitCount, 1)

        registry.invokeLifecycleEvent(.interruptionEnded)
        XCTAssertEqual(hitCount, 1)

        let group = DispatchGroup()
        for i in 0..<200 {
            group.enter()
            DispatchQueue.global(qos: .userInteractive).async {
                if i % 3 == 0 {
                    registry.setLifecycleHandler { _ in }
                } else if i % 3 == 1 {
                    registry.invokeLifecycleEvent(.runtimeError("err"))
                } else {
                    registry.clearAll()
                }
                group.leave()
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 5.0), .success)
        registry.clearAll()
    }

    func testVideoBackpressureTrackerMonotonicPTSAndDrops() {
        let tracker = IGVideoBackpressureTracker()
        tracker.reset(requestedFPS: 60)

        for i in 0...60 {
            let pts = CMTime(value: CMTimeValue(i), timescale: 60)
            XCTAssertTrue(tracker.acceptVideoTimestamp(pts))
            tracker.recordVideoAppended(pts: pts)
        }
        XCTAssertFalse(tracker.acceptVideoTimestamp(CMTime(value: 30, timescale: 60)))
        XCTAssertFalse(tracker.acceptVideoTimestamp(.invalid))

        tracker.recordVideoWriterBusyDrop()
        tracker.recordBakeQueueFullDrop()

        let a0 = CMTime(value: 0, timescale: 48000)
        let a1 = CMTime(value: 1024, timescale: 48000)
        XCTAssertTrue(tracker.acceptAudioTimestamp(a0))
        tracker.recordAudioAppended(pts: a0)
        XCTAssertTrue(tracker.acceptAudioTimestamp(a1))
        tracker.recordAudioAppended(pts: a1)
        // Duplicate/equal audio timestamp MUST be rejected just like video
        XCTAssertFalse(tracker.acceptAudioTimestamp(a1))
        XCTAssertFalse(tracker.acceptAudioTimestamp(CMTime(value: 512, timescale: 48000)))
        tracker.recordAudioWriterBusyDrop()

        let snap = tracker.snapshot()
        XCTAssertEqual(snap.videoFramesAppended, 61)
        XCTAssertEqual(snap.effectiveVideoFPS, 60.0, accuracy: 0.5)
        XCTAssertEqual(snap.videoFramesDroppedOutOfOrder, 2)
        XCTAssertEqual(snap.videoFramesDroppedWriterBusy, 1)
        XCTAssertEqual(snap.videoFramesDroppedBakeQueueFull, 1)
        XCTAssertEqual(snap.totalVideoDrops, 4)
        XCTAssertEqual(snap.audioSamplesAppended, 2)
        XCTAssertEqual(snap.audioSamplesDroppedOutOfOrder, 2)
        XCTAssertEqual(snap.audioSamplesDroppedWriterBusy, 1)
        XCTAssertEqual(snap.totalAudioDrops, 3)
    }

    func testExternalStorageAccessHandlesRevokedStaleRepeatedAndReplacement() throws {
        var starts: [URL] = []
        var stops: [URL] = []
        var allowAccess = true
        var writable = true
        var stale = false
        let urlA = URL(fileURLWithPath: "/tmp/ssdA")
        let urlB = URL(fileURLWithPath: "/tmp/ssdB")
        let bmA = Data("A".utf8)
        let bmB = Data("B".utf8)

        let mgr = IGExternalStorageAccess(
            resolveBookmark: { data in
                if data == bmA { return (urlA, stale) }
                if data == bmB { return (urlB, stale) }
                return nil
            },
            createBookmark: { url in
                url == urlA ? Data("A-new".utf8) : Data("B-new".utf8)
            },
            startAccess: { url in
                guard allowAccess else { return false }
                starts.append(url)
                return true
            },
            stopAccess: { url in
                stops.append(url)
            },
            isWritable: { _ in writable }
        )

        let r1 = mgr.resolve(enabled: true, bookmarkData: bmA, fallbackPath: nil)
        let r2 = mgr.resolve(enabled: true, bookmarkData: bmA, fallbackPath: nil)
        XCTAssertEqual(r1.url, urlA)
        XCTAssertTrue(r1.usedExternal)
        XCTAssertEqual(r2.url, urlA)
        XCTAssertEqual(starts.count, 1)
        XCTAssertEqual(stops.count, 0)

        stale = true
        let rStale = mgr.resolve(enabled: true, bookmarkData: bmA, fallbackPath: nil)
        XCTAssertEqual(rStale.refreshedBookmark, Data("A-new".utf8))
        stale = false

        let rB = mgr.resolve(enabled: true, bookmarkData: bmB, fallbackPath: nil)
        XCTAssertEqual(rB.url, urlB)
        XCTAssertEqual(stops, [urlA])
        XCTAssertEqual(starts, [urlA, urlB])

        writable = false
        let rDead = mgr.resolve(enabled: true, bookmarkData: bmB, fallbackPath: nil)
        XCTAssertNil(rDead.url)
        XCTAssertFalse(rDead.usedExternal)
        XCTAssertNotNil(rDead.warning)
        writable = true

        allowAccess = false
        let rRevoked = mgr.resolve(enabled: true, bookmarkData: bmA, fallbackPath: nil)
        XCTAssertNil(rRevoked.url)
        XCTAssertFalse(rRevoked.usedExternal)
        XCTAssertTrue(rRevoked.warning?.lowercased().contains("revoked") == true)

        let rOff = mgr.resolve(enabled: false, bookmarkData: bmA, fallbackPath: nil)
        XCTAssertNil(rOff.url)
        XCTAssertNil(rOff.warning)

        // Unbookmarked path outside app sandbox MUST be rejected cleanly!
        let rNoBM = mgr.resolve(enabled: true, bookmarkData: nil, fallbackPath: "/Volumes/ExternalSSD/igcam")
        XCTAssertNil(rNoBM.url)
        XCTAssertFalse(rNoBM.usedExternal)
        XCTAssertTrue(rNoBM.warning?.lowercased().contains("bookmark") == true)
    }

    @MainActor
    func testCameraViewDisappearDoesNotClearCaptureOperationState() {
        let state = AppState()
        state.onCameraViewAppear()
        XCTAssertTrue(state.isCameraViewVisible)
        state.onCameraViewDisappear()
        XCTAssertFalse(state.isCameraViewVisible)
        XCTAssertEqual(state.activeCaptureOperation, .idle)
        // Calling interruption finalization when idle or pending safely restores .idle
        state.finalizeActiveCaptureForInterruption(reason: "test interruption")
        XCTAssertEqual(state.activeCaptureOperation, .idle)
    }

    func testPendingVideoStartTrackerCancelsOnInterruption() {
        var tracker = IGPendingVideoStartTracker()
        XCTAssertFalse(tracker.hasPending)

        let id1 = tracker.begin()
        XCTAssertTrue(tracker.hasPending)
        // Simulated interruption / background cancels pending start before format confirmation finishes
        tracker.cancel()
        XCTAssertFalse(tracker.hasPending)
        XCTAssertFalse(tracker.consumeIfValid(id1))

        // Uninterrupted start succeeds exactly once; duplicate/stale IDs are rejected
        let id2 = tracker.begin()
        XCTAssertFalse(tracker.consumeIfValid(id1))
        XCTAssertTrue(tracker.consumeIfValid(id2))
        XCTAssertFalse(tracker.consumeIfValid(id2))
        XCTAssertFalse(tracker.hasPending)
    }

    func testFocusBracketRetriesOnceAbortsOnUnconfirmedAndAlwaysRestoresAF() async throws {
        // Case 1: first attempt unconfirmed, retry confirms -> succeeds & restores AF once
        var attempts: [Float] = []
        var restoreCount = 0
        var capturedCount = 0
        let okFrames = try await AGCaptureEngine.runFocusBracketSequence(
            steps: 3,
            dampingNanoseconds: 0,
            setFocus: { pos in
                attempts.append(pos)
                // Fail only the very first call to step 0
                return attempts.count != 1
            },
            captureFrame: {
                capturedCount += 1
                return capturedCount
            },
            restoreAutoFocus: { restoreCount += 1 }
        )
        XCTAssertEqual(okFrames, [1, 2, 3])
        XCTAssertEqual(attempts.count, 4) // step 0 retried once, steps 1 & 2 once each
        XCTAssertEqual(restoreCount, 1)

        // Case 2: two consecutive unconfirmed attempts -> throws focusLockTimedOut & restores AF without capturing
        var failRestore = 0
        var failCaptures = 0
        do {
            _ = try await AGCaptureEngine.runFocusBracketSequence(
                steps: 3,
                dampingNanoseconds: 0,
                setFocus: { _ in false },
                captureFrame: {
                    failCaptures += 1
                    return failCaptures
                },
                restoreAutoFocus: { failRestore += 1 }
            )
            XCTFail("Expected focusLockTimedOut when lens never confirms focus lock")
        } catch let err as AGCaptureError {
            if case .focusLockTimedOut = err {
                // expected
            } else {
                XCTFail("Unexpected AGCaptureError: \(err)")
            }
        }
        XCTAssertEqual(failCaptures, 0)
        XCTAssertEqual(failRestore, 1)
    }

    func testBoundedRetryQueuePreservesAudioVideoSyncAndCountsDiscards() {
        var audioQ = IGBoundedRetryQueue<CMTime>(maxItems: 4)
        let tracker = IGVideoBackpressureTracker()
        tracker.reset(requestedFPS: 60)

        // Simulated 5-sample audio stall -> oldest evicted, remaining 4 stay FIFO
        XCTAssertFalse(audioQ.enqueue(CMTime(value: 0, timescale: 48000)))
        XCTAssertFalse(audioQ.enqueue(CMTime(value: 1024, timescale: 48000)))
        XCTAssertFalse(audioQ.enqueue(CMTime(value: 2048, timescale: 48000)))
        XCTAssertFalse(audioQ.enqueue(CMTime(value: 3072, timescale: 48000)))
        XCTAssertTrue(audioQ.enqueue(CMTime(value: 4096, timescale: 48000)))
        tracker.recordAudioWriterBusyDrop()
        XCTAssertEqual(audioQ.count, 4)

        // Simulated multi-tick stop drain: writer accepts 2 samples, stalls, then accepts final 2
        var appendedAudio: [CMTime] = []
        var ticksRemaining = 2
        let pass1 = audioQ.drain(
            isReady: { ticksRemaining > 0 },
            append: { pts in
                ticksRemaining -= 1
                appendedAudio.append(pts)
                tracker.recordAudioAppended(pts: pts)
                return true
            }
        )
        XCTAssertEqual(pass1.appended, 2)
        XCTAssertFalse(pass1.failed)
        XCTAssertEqual(audioQ.count, 2) // NOT discarded while writer temporarily backpressured!

        // Writer becomes ready again -> remaining 2 drained in strict chronological order
        let pass2 = audioQ.drain(
            isReady: { true },
            append: { pts in
                appendedAudio.append(pts)
                tracker.recordAudioAppended(pts: pts)
                return true
            }
        )
        XCTAssertEqual(pass2.appended, 2)
        XCTAssertFalse(pass2.failed)
        XCTAssertTrue(audioQ.isEmpty)
        XCTAssertEqual(appendedAudio, [
            CMTime(value: 1024, timescale: 48000),
            CMTime(value: 2048, timescale: 48000),
            CMTime(value: 3072, timescale: 48000),
            CMTime(value: 4096, timescale: 48000)
        ])

        // Simulated video + audio alignment check after draining
        var videoQ = IGBoundedRetryQueue<CMTime>(maxItems: 3)
        XCTAssertFalse(videoQ.enqueue(CMTime(value: 2, timescale: 60)))
        XCTAssertFalse(videoQ.enqueue(CMTime(value: 3, timescale: 60)))
        XCTAssertFalse(videoQ.enqueue(CMTime(value: 4, timescale: 60)))
        // Failed append MUST keep the failed item in the queue so discardAll() includes it (no off-by-one!)
        let failedDrain = videoQ.drain(isReady: { true }, append: { _ in false })
        XCTAssertEqual(failedDrain.appended, 0)
        XCTAssertTrue(failedDrain.failed)
        XCTAssertEqual(videoQ.count, 3)
        // Forced deadline/failure discard explicitly counts all 3 un-appended frames
        let discarded = videoQ.discardAll()
        XCTAssertEqual(discarded, 3)
        tracker.recordVideoWriterBusyDrops(discarded)

        let snap = tracker.snapshot()
        XCTAssertEqual(snap.audioSamplesAppended, 4)
        XCTAssertEqual(snap.audioSamplesDroppedWriterBusy, 1)
        XCTAssertEqual(snap.videoFramesDroppedWriterBusy, 3)
    }

    func testPanoramaAtomicFrameStorageNeverDropsAcceptedFrame() {
        let tracker = IGPanoramaSessionTracker()
        let s1 = tracker.beginSession(maxFrames: 3)
        XCTAssertTrue(tracker.requestFrame(sessionID: s1))
        XCTAssertTrue(tracker.requestFrame(sessionID: s1))
        XCTAssertEqual(tracker.claimPendingFrame(), s1)
        XCTAssertEqual(tracker.claimPendingFrame(), s1)

        // Frame 1 completes and is stored atomically; stop happens IMMEDIATELY with zero MainActor hop!
        XCTAssertEqual(tracker.completeRenderAndStore(sessionID: s1, frame: "f1"), 1)
        // Even if frame 2 finishes before finalize runs, finalizeAndTakeFrames returns BOTH accepted frames
        XCTAssertEqual(tracker.completeRenderAndStore(sessionID: s1, frame: "f2"), 2)
        let taken = tracker.finalizeAndTakeFrames(sessionID: s1, as: String.self)
        XCTAssertEqual(taken, ["f1", "f2"])
        // Repeated finalize returns nil (idempotent)
        XCTAssertNil(tracker.finalizeAndTakeFrames(sessionID: s1, as: String.self))

        // Late render completing into a new session is rejected and cannot contaminate s2
        let s2 = tracker.beginSession(maxFrames: 3)
        XCTAssertTrue(tracker.requestFrame(sessionID: s2))
        XCTAssertEqual(tracker.claimPendingFrame(), s2)
        XCTAssertNil(tracker.completeRenderAndStore(sessionID: s1, frame: "stale"))
        XCTAssertEqual(tracker.completeRenderAndStore(sessionID: s2, frame: "fresh"), 1)
        XCTAssertEqual(tracker.finalizeAndTakeFrames(sessionID: s2, as: String.self), ["fresh"])
        XCTAssertEqual(tracker.trackedSessionCount, 0)
    }

    func testRuntimeErrorClassificationAndRecoveryBudget() {
        let reset = IGRuntimeErrorDecision.classify(errorCode: AVError.Code.mediaServicesWereReset.rawValue)
        XCTAssertTrue(reset.recoverable)
        XCTAssertTrue(reset.needsReconfigure)

        let denied = IGRuntimeErrorDecision.classify(errorCode: AVError.Code.applicationIsNotAuthorizedToUseDevice.rawValue)
        XCTAssertFalse(denied.recoverable)
        XCTAssertNotNil(denied.userGuidance)

        let disconnected = IGRuntimeErrorDecision.classify(errorCode: AVError.Code.deviceNotConnected.rawValue)
        XCTAssertFalse(disconnected.recoverable)
        XCTAssertTrue(disconnected.needsReconfigure)

        let interrupted = IGRuntimeErrorDecision.classify(errorCode: AVError.Code.sessionWasInterrupted.rawValue)
        XCTAssertFalse(interrupted.recoverable)
        XCTAssertFalse(interrupted.needsReconfigure)

        var budget = IGRuntimeRecoveryBudget(maxAttempts: 2, windowSeconds: 10.0)
        XCTAssertTrue(budget.consumeIfAllowed(now: 1.0))
        XCTAssertTrue(budget.consumeIfAllowed(now: 3.0))
        XCTAssertFalse(budget.consumeIfAllowed(now: 5.0)) // capped inside 10s window
        XCTAssertTrue(budget.consumeIfAllowed(now: 12.0)) // allowed again once first attempt ages out
    }

    func testPanoramaStopWaitsForInFlightRenderBeforeFinalizing() async {
        let tracker = IGPanoramaSessionTracker()
        let sid = tracker.beginSession(maxFrames: 4)
        XCTAssertTrue(tracker.requestFrame(sessionID: sid))
        XCTAssertTrue(tracker.requestFrame(sessionID: sid))
        XCTAssertEqual(tracker.claimPendingFrame(), sid)
        XCTAssertEqual(tracker.claimPendingFrame(), sid)

        // Frame 1 finishes before stop; frame 2 finishes 60ms AFTER stop starts draining
        XCTAssertEqual(tracker.completeRenderAndStore(sessionID: sid, frame: "f1"), 1)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.06) {
            _ = tracker.completeRenderAndStore(sessionID: sid, frame: "f2")
        }

        let frames = await tracker.waitForInFlightAndFinalize(sessionID: sid, as: String.self, timeoutSeconds: 1.0)
        XCTAssertEqual(frames, ["f1", "f2"])
        XCTAssertEqual(tracker.trackedSessionCount, 0)
    }

    func testTenBitRGBHistogramReconstructsDistinctChromaChannels() throws {
        var pb: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            8, 8,
            kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            nil,
            &pb
        )
        guard status == kCVReturnSuccess, let buffer = pb else {
            return XCTFail("Failed creating 10-bit x420 CVPixelBuffer")
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let yBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
           let uvBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) {
            let yRowWords = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) / MemoryLayout<UInt16>.stride
            let uvRowWords = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) / MemoryLayout<UInt16>.stride
            let yPtr = yBase.assumingMemoryBound(to: UInt16.self)
            let uvPtr = uvBase.assumingMemoryBound(to: UInt16.self)
            // Strong red signal: mid luma (500), low Cb (256), high Cr (880), packed in upper 10 MSBs (<< 6)
            for y in 0..<8 {
                for x in 0..<8 {
                    yPtr[y * yRowWords + x] = UInt16(500) << 6
                }
            }
            for y in 0..<4 {
                for x in 0..<4 {
                    uvPtr[y * uvRowWords + x * 2] = UInt16(256) << 6
                    uvPtr[y * uvRowWords + x * 2 + 1] = UInt16(880) << 6
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])

        let hist = AGMonitoringAnalyzer(binCount: 32).analyze(pixelBuffer: buffer, step: 1)
        XCTAssertNotEqual(hist.red, hist.blue, "10-bit x420 RGB histogram must reconstruct distinct R and B channels from CbCr plane")
        let rPeak = hist.red.enumerated().max(by: { $0.element < $1.element })?.offset ?? 0
        let bPeak = hist.blue.enumerated().max(by: { $0.element < $1.element })?.offset ?? 0
        XCTAssertGreaterThan(rPeak, bPeak)
    }

    @MainActor
    func testVaultSaveFailureReturnsNilAndDoesNotInsertBrokenItem() async throws {
        // Point vaultDirectory under a regular file so writing inside it fails deterministically
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("IGCamVaultFailure-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let blockingFile = tempRoot.appendingPathComponent("not-a-directory")
        try Data("blocker".utf8).write(to: blockingFile)

        let lib = AGPhotoLibraryEngine(directory: blockingFile.appendingPathComponent("vault", isDirectory: true))
        do {
            _ = try await lib.saveCapture(
                renderedData: Data([1, 2, 3]),
                originalData: Data([1, 2, 3]),
                rawData: nil,
                format: .jpeg,
                livePhotoMovieURL: nil,
                lensLabel: "1×",
                metadata: nil,
                recipe: .stockDefault,
                saveToSystemPhotos: false
            )
            XCTFail("Expected vault save under a regular file to throw")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
        XCTAssertTrue(lib.items.isEmpty)
        XCTAssertNotNil(lib.lastSaveError)
    }

    func testPanoramaRowCompositorBoundsAndExposureGainEqualization() {
        let a = (bytes: Array(repeating: UInt8(100), count: 16 * 16 * 4), width: 16, height: 16)
        let b = (bytes: Array(repeating: UInt8(50), count: 16 * 16 * 4), width: 16, height: 16)
        let gain = AGPanoramaEngine.estimateOverlapGain(
            prevFrame: a, prevOffset: .zero, prevGain: 1.0,
            currFrame: b, currOffset: CGPoint(x: 8, y: 0)
        )
        XCTAssertEqual(gain, 2.0, accuracy: 0.05)

        let stitched = AGPanoramaEngine.stitchRGBA8Frames([a, b], offsets: [.zero, CGPoint(x: 8, y: 0)], gains: [1.0, gain])
        XCTAssertEqual(stitched.width, 24)
        XCTAssertEqual(stitched.height, 16)
        XCTAssertEqual(stitched.bytes.count, 24 * 16 * 4)
        // Right non-overlap side of frame b should be equalized near 100!
        XCTAssertEqual(Int(stitched.bytes[(8 * 24 + 20) * 4]), 100, accuracy: 2)

        // Oversized canvas dimension must be rejected cleanly before allocation
        let rejected = AGPanoramaEngine.stitchRGBA8Frames([a, b], offsets: [.zero, CGPoint(x: 20_000, y: 0)])
        XCTAssertEqual(rejected.width, 0)
        XCTAssertEqual(rejected.height, 0)
        XCTAssertTrue(rejected.bytes.isEmpty)
    }

    func testYCbCrMatrixSelectionHonorsPixelBufferAttachment() throws {
        var pb: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, 4, 4, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, nil, &pb)
        guard status == kCVReturnSuccess, let buffer = pb else {
            throw XCTSkip("10-bit bi-planar allocation unsupported in this runtime.")
        }
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        XCTAssertEqual(AGYCbCrMatrix.resolve(from: buffer, fallback: .bt2020), .bt709)

        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
        XCTAssertEqual(AGYCbCrMatrix.resolve(from: buffer, fallback: .bt601), .bt2020)

        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_601_4, .shouldPropagate)
        XCTAssertEqual(AGYCbCrMatrix.resolve(from: buffer, fallback: .bt2020), .bt601)

        // Verify matrix coefficients yield distinct chroma output for BT.2020 vs BT.709
        let r709 = AGMonitoringAnalyzer.rgbFromYCbCr(luminance: 0.5, cb: -0.1, cr: 0.25, matrix: .bt709)
        let r2020 = AGMonitoringAnalyzer.rgbFromYCbCr(luminance: 0.5, cb: -0.1, cr: 0.25, matrix: .bt2020)
        XCTAssertNotEqual(r709.red, r2020.red)
    }

    @MainActor
    func testVaultUpdateRecipeRollsBackAndDeleteKeepsFilesWhenIndexCommitFails() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("IGCamVaultTx-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let lib = AGPhotoLibraryEngine(directory: tempRoot)
        let originalBytes = Data([10, 20, 30, 40])
        let initialRecipe = AGRenderConfiguration.stockDefault
        let saved = try await lib.saveCapture(
            renderedData: originalBytes,
            originalData: originalBytes,
            rawData: nil,
            format: .jpeg,
            livePhotoMovieURL: nil,
            lensLabel: "1×",
            metadata: nil,
            recipe: initialRecipe,
            saveToSystemPhotos: false
        )
        let renderedURL = lib.urlForRendered(saved)
        let originalURL = lib.urlForOriginal(saved)
        let sidecarURL = tempRoot.appendingPathComponent("\(saved.id.uuidString).agrecipe.json")
        let initialSidecar = try Data(contentsOf: sidecarURL)

        // Replace vault_index.json with a directory so subsequent atomic index commits fail deterministically
        let indexURL = tempRoot.appendingPathComponent("vault_index.json")
        try FileManager.default.removeItem(at: indexURL)
        try FileManager.default.createDirectory(at: indexURL, withIntermediateDirectories: true)

        var modifiedRecipe = initialRecipe
        modifiedRecipe.grading.exposureEV = 1.5
        let modifiedBytes = Data([99, 88, 77, 66])
        do {
            try lib.updateRecipe(id: saved.id, recipe: modifiedRecipe, updatedRenderedData: modifiedBytes)
            XCTFail("Expected updateRecipe to throw when vault_index.json cannot be written")
        } catch {
            XCTAssertNotNil(lib.lastSaveError)
        }
        // Rendered image, recipe sidecar, and in-memory recipe must ALL be rolled back cleanly
        XCTAssertEqual(try Data(contentsOf: renderedURL), originalBytes)
        XCTAssertEqual(try Data(contentsOf: sidecarURL), initialSidecar)
        XCTAssertEqual(lib.items.first?.recipe, initialRecipe)

        // deleteItem must fail before deleting ANY files when index commit fails
        do {
            try lib.deleteItem(id: saved.id)
            XCTFail("Expected deleteItem to throw when vault_index.json cannot be written")
        } catch {
            XCTAssertNotNil(lib.lastSaveError)
        }
        XCTAssertEqual(lib.items.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: renderedURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sidecarURL.path))

        // Once index becomes writable again, updateRecipe (crash-safe versioned swap) and deleteItem succeed
        try FileManager.default.removeItem(at: indexURL)
        let updated = try lib.updateRecipe(id: saved.id, recipe: modifiedRecipe, updatedRenderedData: modifiedBytes)
        XCTAssertEqual(updated.recipe.grading.exposureEV, 1.5, accuracy: 0.001)
        XCTAssertNotEqual(updated.fileName, saved.fileName)
        XCTAssertEqual(try Data(contentsOf: lib.urlForRendered(updated)), modifiedBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: renderedURL.path))

        try lib.deleteItem(id: saved.id)
        XCTAssertTrue(lib.items.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: lib.urlForRendered(updated).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecarURL.path))
    }

    @MainActor
    func testVaultSaveCapturePreservesLivePhotoMovieAndCleansTempFile() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("IGCamLiveVault-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let tempMovie = FileManager.default.temporaryDirectory
            .appendingPathComponent("ag_live_test_\(UUID().uuidString).mov")
        try Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70]).write(to: tempMovie)
        defer { try? FileManager.default.removeItem(at: tempMovie) }

        let lib = AGPhotoLibraryEngine(directory: tempRoot)
        let img = Data([1, 2, 3, 4])
        let saved = try await lib.saveCapture(
            renderedData: img,
            originalData: img,
            rawData: nil,
            format: .heif,
            livePhotoMovieURL: tempMovie,
            lensLabel: "1×",
            metadata: nil,
            recipe: .stockDefault,
            saveToSystemPhotos: false
        )

        XCTAssertTrue(saved.isLivePhoto)
        let vaultMovieURL = try XCTUnwrap(lib.urlForLivePhotoMovie(saved))
        XCTAssertTrue(FileManager.default.fileExists(atPath: vaultMovieURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempMovie.path))

        try lib.deleteItem(id: saved.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: vaultMovieURL.path))
    }

    func testFocusStackMemoryPlanCapsRetainedFullResolutionBuffers() throws {
        let twoFrames = try XCTUnwrap(
            AGPanoramaEngine.focusStackMemoryPlan(width: 4032, height: 3024, frameCount: 2)
        )
        XCTAssertFalse(twoFrames.didDownscale)
        XCTAssertEqual(twoFrames.width, 4032)
        XCTAssertEqual(twoFrames.height, 3024)
        XCTAssertLessThanOrEqual(twoFrames.projectedSourceByteCount, twoFrames.sourceByteBudget)

        let twelveFrames = try XCTUnwrap(
            AGPanoramaEngine.focusStackMemoryPlan(width: 4032, height: 3024, frameCount: 12)
        )
        XCTAssertTrue(twelveFrames.didDownscale)
        XCTAssertLessThan(twelveFrames.width * twelveFrames.height, 4032 * 3024)
        XCTAssertLessThanOrEqual(twelveFrames.projectedSourceByteCount, twelveFrames.sourceByteBudget)

        XCTAssertNil(AGPanoramaEngine.focusStackMemoryPlan(width: 4032, height: 3024, frameCount: 1))
        XCTAssertNil(AGPanoramaEngine.focusStackMemoryPlan(width: 0, height: 3024, frameCount: 5))
    }

    func testVideoWriterRotationConfigUsesMetadataTransformFor90And270() {
        let r90 = AGVideoEngine.writerRotationConfig(captureAngleDegrees: 90, targetPortrait: true)
        XCTAssertFalse(r90.writerPortrait)
        XCTAssertEqual(r90.transform.a, 0, accuracy: 0.001)
        XCTAssertEqual(r90.transform.b, 1, accuracy: 0.001)

        let r270 = AGVideoEngine.writerRotationConfig(captureAngleDegrees: 270, targetPortrait: true)
        XCTAssertFalse(r270.writerPortrait)
        XCTAssertEqual(r270.transform.b, -1, accuracy: 0.001)

        // Square front sensor in portrait reports 0° — must keep portrait dimensions & identity transform!
        let r0 = AGVideoEngine.writerRotationConfig(captureAngleDegrees: 0, targetPortrait: true)
        XCTAssertTrue(r0.writerPortrait)
        XCTAssertEqual(r0.transform, .identity)

        let r180 = AGVideoEngine.writerRotationConfig(captureAngleDegrees: 180, targetPortrait: false)
        XCTAssertFalse(r180.writerPortrait)
        XCTAssertEqual(r180.transform.a, -1, accuracy: 0.001)
    }

    func testEffectiveThermalStateEscalatesOnSystemPressure() {
        XCTAssertEqual(AGCameraEngine.effectiveThermalState(thermal: .nominal, pressure: .nominal), .nominal)
        XCTAssertEqual(AGCameraEngine.effectiveThermalState(thermal: .nominal, pressure: .fair), .fair)
        XCTAssertEqual(AGCameraEngine.effectiveThermalState(thermal: .nominal, pressure: .serious), .serious)
        XCTAssertEqual(AGCameraEngine.effectiveThermalState(thermal: .nominal, pressure: .critical), .critical)
        XCTAssertEqual(AGCameraEngine.effectiveThermalState(thermal: .fair, pressure: .shutdown), .critical)
        XCTAssertEqual(AGCameraEngine.effectiveThermalState(thermal: .serious, pressure: .nominal), .serious)
    }
}
