# igcam

<p align="center">
  <strong>GCam Suite + Photographic Styles 3 Bridge for iPhone 17 Pro Max (iOS 26 / iOS 27)</strong><br/>
  Native Swift · SwiftUI · AVFoundation · Metal (16-bit Half-Float) · Core Image · Vision · StylePortCore
</p>

`igcam` builds on the proven modular architecture of `agiphone-camera` and upgrades it into a **GPU-first GCam + iPhone 18 Pro Max–style camera & editor** tailored for **iPhone 17 Pro Max (A19 Pro)**:

- **Front Square Center Stage Sensor Fix (Root-Cause Fixed):**
  - Replaces hardcoded `videoRotationAngle = 90` (the bug that rotated the iPhone 17 Pro Max square front camera sideways by 90° and zoomed it via aspect-fill cropping) with dynamic **`AVCaptureDevice.RotationCoordinator`**.
  - Replaces hardcoded 90° focus/exposure POI coordinate math with rotation- and mirror-aware **`AGMath.devicePointForViewPoint`**.
  - Resets `videoZoomFactor` to `minAvailableVideoZoomFactor` on camera switch and defaults the viewfinder to **Fit** (with a one-tap **Fit / Fill** toggle).
  - Queries **all** `device.formats` to select the **maximum native photo resolution exposed by Apple** (18MP native, or up to 24MP if unlocked in iOS `supportedMaxPhotoDimensions`) plus **`AVCaptureDevice.setDynamicAspectRatio`** (`3:4`, `4:3`, `9:16`, `16:9`, **`1:1` full square sensor**) and optional **`AVCaptureSmartFramingMonitor`** (Center Stage Auto-Framing).
  - Includes an honest optional **“Upscale Front to 24MP (Labeled)”** toggle (Lanczos + micro-detail) only when Apple caps native output below 24MP.
- **GCam Feature Suite (A19 Pro GPU Metal 16-bit Half-Float):**
  - **Face Retouching (`Off / Natural / Smooth`) + Soft Skin:** Vision face/landmark exclusion masks + semantic segmentation mattes (`.skin`, `.hair`, `.teeth`, `.glasses`) + frequency-separated bilateral smoothing that evens blotchiness and redness while keeping natural pores.
  - **Dual Exposure Live Sliders:** Independent **Highlights** and **Shadows** sliders right on the viewfinder.
  - **GPU Metal HDR+ Multi-Frame Merge (`RGBA16Float`):** Ghost-rejected Mertens-style multi-frame exposure fusion running in Metal compute shaders (with CPU fallback for Simulator tests).
  - **Night Sight & Astrophotography:** Handheld low-light stacking + CoreMotion tripod stability indicator + extended stacking + GPU chroma-first denoising.
  - **Action Pan:** Vision person segmentation + GPU directional background motion blur.
  - **Top Shot Analyzer:** Ranks burst frames by Vision face capture quality and Laplacian edge sharpness.
  - **Shareable `.igcam` JSON Presets:** GCam XML-style export/import of looks, dual exposure, skin retouching, texture, grain, and lens preferences.
  - **24 Colour Looks + `.cube` 3D LUT Studio:** Original AG looks plus 4 new IG looks (*IG Crisp HDR*, *IG True Skin*, *IG Moody Cinema*, *IG Soft Daylight*), RGB Curves, 8-band HSL, Glow/Bloom, Film Grain/Fade/Halation.
- **Real Apple Photographic Styles 3 Bridge (`Vendor/StylePortCore`):**
  - One-tap **“Unlock in Apple Photos (Styles 3)”** action in the Editor (plus optional auto-unlock toggle) powered by `nathanatgit/Shalielie`’s `StylePortCore` (vendored under **`MITNC-1.0`**, see [NOTICE.md](NOTICE.md)).
  - Patches HEIC ISO-BMFF item graphs (`texture_styles` + semantic mattes + Vision face fallback) so **iOS 27 Photos** unlocks Apple’s native **Soft Skin, Glow, Film, and Grain** controls — always keeping untouched originals backed up.

## Honest Hardware & API Boundaries
- Physical **variable aperture (`ƒ/1.48–ƒ/4.0`)**, **A20 Pro 2nm SoC**, and **Dual 16-core Neural Engine** are exclusive to iPhone 18 Pro Max hardware.
- Apple’s private `CMImaging` / `CMCapture` live Photographic Styles 3 ISP API is not exposed to third-party apps; `igcam` combines its own **real-time Metal/Vision/Core Image engine** with the optional **iOS 27 Photos `StylePortCore` bridge**.
- On the iPhone 17 Pro Max’s square front sensor, `igcam` automatically unlocks the **highest native resolution Apple exposes in `supportedMaxPhotoDimensions`**. It cannot bypass AVFoundation’s ISP cap; the 24MP toggle clearly labels software upscaling when hardware caps output at 18MP.

## Building & Installing (Unsigned IPA via GitHub Actions)
This repo includes `.github/workflows/ios-build.yml` targeting `macos-26-intel` (XcodeGen → unit tests → `arm64` Release build → unsigned `igcam.ipa` + SHA-256 + `BUILD_INFO.txt`).

Sign the downloaded unsigned `igcam.ipa` using **SideStore**, **AltStore**, **Sideloadly**, or **Feather** before installing on your iPhone 17 Pro Max.

## License & Third-Party Notices
- Original `igcam` code (and reused `agiphone-camera` code): **MIT License** — see [LICENSE](LICENSE).
- **`Vendor/StylePortCore/`** (from [nathanatgit/Shalielie](https://github.com/nathanatgit/Shalielie)): licensed separately under **`MIT + NO CLAUDE License (MITNC-1.0)`** — see [Vendor/StylePortCore/LICENSE](Vendor/StylePortCore/LICENSE) and [NOTICE.md](NOTICE.md).
