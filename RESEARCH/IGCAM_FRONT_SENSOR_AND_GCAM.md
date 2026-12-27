# igcam Research Notes — Front Square Sensor Bug, 18MP vs 24MP & GCam Suite

## 1. Root Cause of the `agiphone-camera` Front-Camera Bug (90° Rotated & Zoomed)

Inspection of `agiphone-camera` identified **four** distinct bugs on the iPhone 17 Pro Max front **square Center Stage sensor**:

1. **Hardcoded `conn.videoRotationAngle = 90`** (`AGCameraEngine.swift`):
   - Legacy rectangular iPhone front cameras use a 90° sensor orientation relative to portrait.
   - The **iPhone 17 Pro Max square Center Stage front sensor** reports a **0°** horizon-level portrait angle via `AVCaptureDevice.RotationCoordinator`. Hardcoding `90°` rotates the preview and capture sideways by 90°.
2. **Aspect-Fill over-zoom in `AGMetalView.swift`**:
   - Using `scale = max(scaleX, scaleY)` (`.fill`) on a 90°-rotated frame or a 1:1 square sensor inside a tall 19.5:9 portrait display crops aggressively and makes the viewfinder appear severely zoomed in.
   - **Fix:** Default to `.fit` (with a one-tap **Fit / Fill** toggle) and reset `device.videoZoomFactor` to `minAvailableVideoZoomFactor` on camera switches.
3. **Hardcoded 90° Focus/Exposure POI mapping**:
   - `CGPoint(x: point.y, y: 1.0 - point.x)` assumed a 90° sensor rotation with no mirroring.
   - **Fix:** `AGMath.devicePointForViewPoint(_:rotationAngle:isMirrored:)` computes exact coordinates for `0°`, `90°`, `180°`, and `270°` plus front mirroring.
4. **Missing `AVCaptureDevice.RotationCoordinator` & `photoOutput` sync**:
   - `igcam` observes `videoRotationAngleForHorizonLevelCapture` dynamically and applies it to both `videoDataOutput` and `photoOutput`.

## 2. iPhone 17 Pro Max Front Square Sensor — 18MP vs. 24MP

- Hardware analyses describe the iPhone 17 Pro Max Center Stage front camera as a **24MP-class square sensor** with a ~95° FOV, enabling portrait (`3:4`), landscape (`4:3`), widescreen (`9:16` / `16:9`), and square (`1:1`) framing without turning the phone.
- Apple officially outputs **18MP** photos natively in the Camera app to reserve crop/stabilization margin for Center Stage framing.
- **Public API rule:** AVFoundation caps still capture strictly to the dimensions advertised in `device.activeFormat.supportedMaxPhotoDimensions`. No public API can override that ISP ceiling.
- **`igcam` solution:**
  1. Iterates **every** format in `device.formats` (`selectHighestResolutionPhotoFormatLocked`) so if iOS exposes 24MP (e.g., `4896×4896` or `5712×4284`) on any format, `igcam` automatically selects it.
  2. Exposes `AVCaptureDevice.setDynamicAspectRatio(_:)` (iOS 26+) for seamless `3:4`, `4:3`, `16:9`, and `1:1` full-square switching without restarting `AVCaptureSession`.
  3. Exposes `AVCaptureSmartFramingMonitor` (iOS 26+) as an optional **Auto-Framing (Center Stage)** toggle.
  4. Provides an optional, explicitly labeled **“Upscale Front to 24MP”** export step (`IGSuperResEngine`) using Lanczos scaling + gentle micro-detail recovery whenever hardware caps native output below 24MP.

## 3. All Rear Cameras on iPhone 17 Pro Max

| Camera | Focal Length / Aperture | Max Native Resolution | Notes |
|---|---|---|---|
| **Fusion Ultra Wide** | 13 mm, `ƒ/2.2` | 48MP (`8064×6048`) / 24MP / 12MP | Macro capable |
| **Fusion Main** | 24 mm, `ƒ/1.78` (fixed) | 48MP / 24MP / 12MP + 2× (48mm, 12MP crop) | Primary sensor |
| **Fusion Telephoto** | 100 mm (4×), `ƒ/2.8` | 48MP / 24MP / 12MP + 8× (200mm, 12MP crop) | Tetraprism |
| **Center Stage Front** | ~23 mm, `ƒ/1.9` | 18MP native (square sensor, dynamic ratios) | Auto-unlocks higher if exposed |

## 4. GCam Pipeline Features Implemented on A19 Pro

- **Face Retouching (`Off / Natural / Smooth`):** Hybrid Vision/semantic segmentation mask + Metal bilateral filter + frequency separation (evens blotches/redness while keeping natural pores; protects eyes, lashes, brows, lips, hair).
- **Dual Exposure:** Live independent **Highlights** & **Shadows** sliders on the viewfinder.
- **GPU Metal HDR+ (`RGBA16Float`):** Exposure bracket capture + Vision alignment + GPU ghost-rejected exposure merge (clean-room shader, no GPLv3 code).
- **Night Sight & Astrophotography:** CoreMotion tripod stability score (`>= 0.94`) + multi-frame stacking + GPU chroma-first denoising.
- **Action Pan:** Vision person segmentation + GPU directional background motion blur.
- **Top Shot:** Burst ranking via Vision `VNDetectFaceCaptureQualityRequest` + Laplacian edge sharpness.
- **Shareable `.igcam` Configs:** JSON config export/import analogous to GCam XML files.
- **Apple Styles 3 Bridge (`Vendor/StylePortCore`):** One-tap iOS 27 Photos Styles 3 unlock (`texture_styles` + semantic mattes + Vision people detection fallback).
