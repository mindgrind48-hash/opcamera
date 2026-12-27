# Apple Hardware & API Compatibility Report

## iPhone 17 Pro Max vs. iPhone 18 Pro Max (Verified December 2026)

> **Primary Target Hardware:** iPhone 17 Pro Max  
> **Runtime OS:** iOS 27.3 (Deployment Target: iOS 26.0+)  
> **Reference Specs:**
> - Apple Support — iPhone 17 Pro / 17 Pro Max (`125090`): https://support.apple.com/en-in/125090
> - Apple — iPhone 18 Pro / Pro Max Specs: https://www.apple.com/in/iphone-18-pro/specs/
> - Apple Support — iOS 27 Photographic Styles: https://support.apple.com/en-in/guide/iphone/iph629d2cd37/27/ios/27

---

## Hardware Comparison Matrix

| Specification | iPhone 17 Pro Max *(Target Device)* | iPhone 18 Pro Max *(Comparison Reference)* | Compatibility Classification |
|---|---|---|---|
| **System on Chip** | **A19 Pro** (3nm-class, 6-core CPU, 6-core GPU, 16-core Neural Engine) | **A20 Pro** (2nm-class, 6-core CPU, upgraded GPU w/ Neural Accelerators, dual 16-core Neural Engine) | Requires iPhone 18 Pro Max hardware (AG optimizes shaders/Metal for A19 Pro) |
| **Main Camera (Wide)** | 48MP Fusion Main, **24 mm**, **fixed ƒ/1.78**, 2nd-gen sensor-shift OIS, 100% Focus Pixels, 24MP/48MP + 12MP 2x (48 mm) optical-quality | 48MP Fusion Main, **24 mm**, **physical variable aperture (ƒ/1.48, ƒ/1.8, ƒ/2.8, ƒ/4.0)**, 2nd-gen sensor-shift OIS, 100% Focus Pixels | **Variable aperture: Requires iPhone 18 Pro Max hardware.** Optical depth-of-field / sunstar diffraction cannot be changed physically on 17 Pro Max; computational bokeh is *partially reproducible* in software. |
| **Ultra Wide Camera** | 48MP Fusion Ultra Wide, **13 mm**, **ƒ/2.2**, 120° FOV, Hybrid Focus Pixels, 48MP + Macro | 48MP Fusion Ultra Wide, **13 mm**, **ƒ/2.2**, 120° FOV, Hybrid Focus Pixels | **Natively available on iPhone 17 Pro Max** |
| **Telephoto Camera** | 48MP Fusion Telephoto, **100 mm (4x)** tetraprism, **ƒ/2.8**, 3D sensor-shift OIS, autofocus, Hybrid Focus Pixels + **8x (200 mm)** optical-quality sensor-crop | 48MP Fusion Telephoto, **100 mm (4x)** tetraprism, **ƒ/2.8**, 3D sensor-shift OIS, autofocus + **8x (200 mm)** optical-quality | **Natively available on iPhone 17 Pro Max** |
| **Front Camera** | **18MP Center Stage** square-sensor camera, **ƒ/1.9**, autofocus w/ Focus Pixels, Retina Flash | **18MP Center Stage** camera, **ƒ/1.9**, autofocus w/ Focus Pixels, Retina Flash | **Natively available on iPhone 17 Pro Max** |
| **Photographic Styles** | Photographic Styles 2 natively in Apple Camera (iOS 27 OS runs on device) | **Photographic Styles 3** (texture presets: Soft Skin, Glow, Film + Grain + Tone/Undertone) powered by A20 Pro pipeline | **Official API: Not accessible through public Apple APIs.** AG creates an original, independently controllable **AG Photographic Styles Engine** (*can be recreated through software* via Metal + Core Image + Vision). |
| **Pro Video Formats** | Up to 4K 120 fps, ProRes (up to 4K 120 w/ external storage), **Apple Log 2**, **ProRes RAW** (external media), Dolby Vision HDR, Genlock | Equivalent + A20 Pro pipeline refinements | **Natively available on iPhone 17 Pro Max** *(gated at runtime by `AVCaptureDevice.activeFormat`, `supportedColorSpaces`, and external media availability)* |
| **Physical Camera Control** | Side capacitive Camera Control button | Side capacitive Camera Control button | **Natively available** via `AVCaptureControl` public API (iOS 18+) |

---

## Five-Tier Compatibility Classification

### 1. Natively Available on iPhone 17 Pro Max
- Full triple 48MP rear camera system (13mm ƒ/2.2 UW, 24mm ƒ/1.78 Main, 100mm ƒ/2.8 Tele) + 2x (48mm) and 8x (200mm) optical-quality sensor-crop zooms (discovered dynamically via `AVCaptureDevice.virtualDeviceSwitchOverVideoZoomFactors` and physical device query).
- 18MP ƒ/1.9 autofocus Center Stage front camera.
- Bayer RAW (`DNG`) capture on supported formats (`availableRawPhotoPixelFormatTypes` — typically 12MP single-frame Bayer RAW on main/UW/tele).
- Apple ProRAW (`DNG`, 12MP and 48MP where reported by `isAppleProRAWSupported` / `maxPhotoDimensions`).
- `HEIF`, `JPEG`, `TIFF` export via `AVFoundation` + `ImageIO`.
- `Live Photos` (`isLivePhotoCaptureSupported`).
- Full manual ISO, shutter duration, EV bias, white balance gains/CCT, manual lens position, and AE/AF lock.
- Macro close-focus via Ultra Wide lens switching & minimum focus distance control.
- 1080p / 4K video recording, H.264 / HEVC / ProRes / Apple Log / Apple Log 2 (`#available(iOS 26.0, *)` + runtime check) / HDR HLG BT.2020 where `activeFormat` reports support.
- `AVCaptureDepthDataOutput` / portrait segmentation mattes (`.skin`, `.hair`, `.teeth`, `.glasses`) on supported capture paths.
- Hardware Camera Control integration (`AVCaptureSystemZoomSlider`, `AVCaptureSystemExposureBiasSlider`, `AVCaptureIndexPicker`) guarded at runtime.
- CoreMotion gyroscope / accelerometer for real-time horizon level and tiltmeter.

### 2. Can Be Recreated Through Software (Original AG Implementations)
- **AG Photographic Styles Engine** (Photographic Styles 3 equivalent): *Standard*, *Soft Skin*, *Glow*, *Film*, *Fine Detail*, *Natural Texture* with independent intensity, warmth, tint, tone, colour, saturation, vibrance, contrast, highlights, shadows.
- **AG Soft Skin & Live Beauty Engine**: On-device `Vision` face detection + facial landmarks + `VNGeneratePersonSegmentationRequest` + semantic skin-matte fusion + YCbCr/Lab-space skin-probability refinement driving bilateral frequency separation (preserves pores, eyes, eyebrows, eyelashes, lips, hair).
- **AG Glow & Halation**: Highlight-threshold bloom diffusion with independent softness, intensity, threshold, and warm/neutral/custom tint.
- **AG Film Texture**: Procedural luminance/chroma grain (Fine / Medium / Coarse, size, strength, fade) and halation.
- **AG Colour Science & Film Studio**: 20 original colour profiles, RGB curves, 8-band HSL, 3-way colour wheels, split toning, vignette, custom `.cube` 3D LUT importer/library/stacking.
- **AG Dynamic Range Enhancer**: Multi-scale local/global tone mapping + filmic highlight roll-off + shadow recovery (`Off / Light / Medium / Strong`).
- **AG Exposure Tools**: Live RGB & luminance histogram (Metal/Accelerate), zebra stripes, highlight/shadow clipping masks, Sobel focus peaking, magnified focus loupe.
- **AG Long Exposure Studio**: Multi-frame registration (`Vision`) + Metal accumulation (*Water Smoothing*, *Cloud Motion*, *Light Trails*, *Moving Object Blur*, *Crowd Removal*, *Night Traffic Trails*).
- **AG Focus Stacking & Panorama**: Laplacian sharpness-map focus fusion and translational/homographic panorama stitching with feather blending.

### 3. Partially Reproducible in Software
- **Shallow Depth-of-Field / Wide Aperture Simulation (ƒ/1.48–ƒ/16)**: Software computational bokeh using depth maps & person segmentation approximates shallow DoF and aperture shapes, **but cannot reproduce true optical light gathering, natural ƒ/1.48 low-light noise advantage, physical lens aberration, or mechanical ƒ/4.0 diffraction sunstars**.
- **Low-Processing "Process Zero" Look**: Developing single-frame Bayer RAW DNG through `CIRAWFilter` with minimal sharpening/denoising yields significantly more organic output than Apple's default HEIF pipeline, **but Apple's analogue gain, optical shading correction, sensor readout noise, and baseline black-level linearization still occur beneath AVFoundation**.
- **Multi-Frame Smart HDR Fusion**: Exposure bracketing (`AVCapturePhotoBracketSettings`) + alignment + Mertens/exposure fusion recovers real multi-exposure scene detail, **but operates in software post-capture without access to Apple's proprietary Deep Fusion/raw-quad-Bayer neural ISP timing**.
- **Extended Bulb Exposure**: Multi-frame accumulation simulates multi-second to multi-minute exposures, **not a single continuously open physical shutter**.

### 4. Requires iPhone 18 Pro Max Hardware
- **Physical Variable Aperture (ƒ/1.48, ƒ/1.8, ƒ/2.8, ƒ/4.0)** on the 24mm Main camera.
- **A20 Pro 2nm SoC** with GPU Neural Accelerators and dual 16-core Neural Engine (higher throughput ceiling for concurrent ML models).

### 5. Not Accessible Through Public Apple APIs
- **Direct toggle / control of Apple's proprietary Photographic Styles 2/3 ISP pipeline** (no public `AVCapturePhotographicStyle` API exists in iOS 26/27 SDKs).
- **Direct switch to completely bypass all internal Apple ISP processing** on non-RAW captures.
- **Capture-time raw Quad-Bayer neural fusion buffers** used internally by Apple's stock Camera app.
- **Undocumented Camera Control haptic/gesture customization** or private camera entitlements (strictly avoided—AG uses documented public APIs only).

---

## Pixel Format & Concurrency Strategy (TN3121)

Following Apple Technical Note **TN3121** (*Selecting a pixel format for an AVCaptureVideoDataOutput*):
1. **Default Preview / Processing Format:** Prefer native bi-planar YUV (`kCVPixelFormatType_420YpCbCr8BiPlanarFullRange`, FourCC `420f`) for SDR live capture and `kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange` (`x420`) when a 10-bit HDR / Apple Log / Apple Log 2 format is active—avoiding unnecessary `32BGRA` conversion overhead (~2.6× lower memory bandwidth).
2. **Runtime Querying:** Always inspect `videoDataOutput.availableVideoPixelFormatTypes` after updating `device.activeFormat`, never hardcoding unsupported pixel formats.
3. **Zero Stale Frames:** `alwaysDiscardsLateVideoFrames = true` on a dedicated high-priority serial `videoDataQueue` (never blocking the main actor).
4. **Thread-Safe Session Management:** All `AVCaptureSession` mutations execute inside a dedicated serial `sessionQueue` actor/executor; UI state publishes back to `@MainActor`.
5. **High-Precision Still Pipeline:** Use 16-bit half-float (`RGBAh` / `CIFormat.RGBAh`) or 32-bit float (`RGBAf`) working buffers in extended linear Display P3 / linear sRGB colour spaces for tone mapping, HDR fusion, film curves, skin separation, and RAW development—preventing banding and colour shifts.

---

## API Availability & Runtime Guard Matrix

| API / Feature | Minimum iOS | Runtime Check Required |
|---|---|---|
| `AVCaptureDevice.activeColorSpace = .appleLog2` | iOS 26.0 | Check `device.activeFormat.supportedColorSpaces.contains(.appleLog2)` + `#available(iOS 26.0, *)` |
| `AVCaptureDevice.activeColorSpace = .appleLog` | iOS 17.0 | Check `supportedColorSpaces.contains(.appleLog)` |
| `AVCaptureControl` (Camera Control button) | iOS 18.0 | Check `session.supportsControls` |
| `AVCapturePhotoOutput.isAppleProRAWSupported` | iOS 14.3 | Check runtime per active device |
| `AVCapturePhotoOutput.maxPhotoDimensions` | iOS 16.0 | Check `activeFormat.supportedMaxPhotoDimensions` |
| `CIRAWFilter` | iOS 15.0 | Check Bayer RAW format availability before creating `CIRAWFilter` |
| `VNGeneratePersonSegmentationRequest` | iOS 15.0 | Graceful fallback to face-landmark + skin-chroma mask under thermal pressure |
| `AVCapturePhotoOutput.availableSemanticSegmentationMatteTypes` | iOS 13.0 | Enable `.skin`, `.hair`, `.teeth` only when supported |
| `AVCapturePhotoOutput.isDepthDataDeliverySupported` | iOS 11.0 | Check per camera & mode |
| iOS 27.x runtime enhancements | iOS 27.0 | `#available(iOS 27.0, *)` guards; zero assumptions of unpublished APIs |
