# AG iPhone Camera — Feature Completion Inventory

Status legend (strict rules per Part 21):
- **IMPLEMENTED AND TESTED** — Real implementation verified by automated unit tests.
- **IMPLEMENTED, DEVICE TEST PENDING** — Real AVFoundation/Metal/Vision implementation compiled for physical iOS hardware; requires physical iPhone 17 Pro Max verification.
- **BUILT, NOT YET VERIFIED** — Implemented and compiled; deeper runtime benchmark pending.
- **PARTIALLY IMPLEMENTED** — Core subset real; advanced extension noted.
- **HARDWARE UNSUPPORTED** — Requires hardware not present on iPhone 17 Pro Max.
- **API UNSUPPORTED** — No public Apple API available.
- **NOT IMPLEMENTED** — Not built.

| Area | Feature | Status | Notes |
|---|---|---|---|
| **Processing** | AG Pure / Process Zero (Bayer RAW-first) | IMPLEMENTED, DEVICE TEST PENDING | Uses `CIRAWFilter` with minimal NR/sharpening; preserves genuine DNG. Pixel pipeline covered by unit tests. |
| **Processing** | AG Natural | IMPLEMENTED AND TESTED | Natural filmic roll-off, balanced skin/contrast/detail. |
| **Processing** | Processing Intensity (0%–100% + stops) | IMPLEMENTED AND TESTED | Monotonic scaling of AG pipeline strength (honestly labeled as AG strength, not hidden Apple ISP bypass). |
| **Processing** | Dynamic Range Enhancer (Off/Light/Medium/Strong) | IMPLEMENTED AND TESTED | Local/global shadow lift + highlight shoulder protection; user-locked intensity. |
| **Processing** | AG Smart HDR Fusion (Multi-frame) | IMPLEMENTED AND TESTED | Exposure bracketing + Vision alignment + motion ghost weights + exposure fusion (Off/Auto/Light/Medium/Strong). |
| **Styles 3 Eq.** | Texture Presets (Standard/Soft Skin/Glow/Film/Fine Detail/Natural Texture) | IMPLEMENTED AND TESTED | Original AG implementations; independent intensity sliders. |
| **Styles 3 Eq.** | Soft Skin (eye/brow/lip/hair protected) | IMPLEMENTED AND TESTED | Bilateral frequency separation + Vision exclusion mask + YCbCr skin probability. |
| **Styles 3 Eq.** | Glow (bloom, threshold, softness, tint) | IMPLEMENTED AND TESTED | Controlled highlight diffusion kernel without washout. |
| **Styles 3 Eq.** | Film Texture (Fine/Medium/Coarse grain, fade, halation) | IMPLEMENTED AND TESTED | Independent of skin smoothing. |
| **Styles 3 Eq.** | Colour/Tone/Warmth/Tint/Sat/Vib/Contrast/HL/Sh | IMPLEMENTED AND TESTED | Real-time preview & saved-photo parity. |
| **Styles 3 Eq.** | Apple native Photographic Styles 3 ISP API | API UNSUPPORTED | No public third-party API in iOS 26/27 SDK. |
| **Beauty** | Live face/landmark/person segmentation | IMPLEMENTED, DEVICE TEST PENDING | On-device Vision + semantic matte fusion; front & all rear cameras. |
| **Beauty** | Live Beauty controls (smooth, texture, tone, blemish, redness, brightness, warmth, glow, detail restore) | IMPLEMENTED AND TESTED | Reversible, restrained defaults, before/after hold comparison. |
| **Colour** | 20 Original AG Photographic Looks | IMPLEMENTED AND TESTED | AG Natural through AG Custom; zero copied trademarks/profiles. |
| **Colour** | `.cube` 3D LUT Import, Library, Rename, Delete, Categories, Preview-only vs Baked, Stacking | IMPLEMENTED AND TESTED | Full parser + `CIColorCubeWithColorSpace` + persistence. |
| **Colour** | RGB Curves, 8-band HSL, Colour Wheels, Split Toning, Vignette, Sharpness | IMPLEMENTED AND TESTED | High-precision Core Image pipeline. |
| **Pro Camera** | Manual ISO, Shutter Speed, EV, WB Temp/Tint, Grey Card WB, Manual Focus | IMPLEMENTED, DEVICE TEST PENDING | Runtime-clamped to actual `AVCaptureDevice` ranges. |
| **Pro Camera** | Auto / Shutter Priority / ISO Priority / Full Manual + Presets | IMPLEMENTED, DEVICE TEST PENDING | Exposed via `AGProDrawer`. |
| **Pro Camera** | Independent AF/AE reticles + AE/AF lock | IMPLEMENTED, DEVICE TEST PENDING | Dual draggable reticles on viewfinder. |
| **Monitoring** | Live Luminance & RGB Histogram | IMPLEMENTED AND TESTED | Computed on real image pixels via Accelerate `vImage` / histogram kernel. |
| **Monitoring** | Zebra Stripes, Highlight/Shadow Clipping | IMPLEMENTED, DEVICE TEST PENDING | Real pixel-threshold Metal shader overlay. |
| **Monitoring** | Focus Peaking & Focus Loupe | IMPLEMENTED, DEVICE TEST PENDING | Sobel gradient edge overlay + real magnified crop view. |
| **Monitoring** | Grids (Thirds/Golden/Crosshair) & CoreMotion Horizon Level/Tiltmeter | IMPLEMENTED, DEVICE TEST PENDING | Live gyroscope/gravity vector readout. |
| **Lenses** | Ultra-Wide (13mm), Main (24mm), Telephoto (100mm), 2x/8x steps, Continuous Zoom, Lens Lock | IMPLEMENTED, DEVICE TEST PENDING | Dynamic `AVCaptureDevice` discovery; displays real active physical lens. |
| **Lenses** | Physical Variable Aperture (f/1.48–f/4.0) | HARDWARE UNSUPPORTED | Exclusive to iPhone 18 Pro Max hardware. |
| **Capture** | HEIF, JPEG, TIFF, Bayer RAW, ProRAW, RAW+Processed, Live Photos | IMPLEMENTED, DEVICE TEST PENDING | Runtime-checked formats & 48MP `maxPhotoDimensions`. |
| **Capture** | Timer, Burst, Intervalometer, Exposure Bracket, Focus Bracket, Zero-Lag Mode | IMPLEMENTED, DEVICE TEST PENDING | Full orchestration in `AGCaptureEngine`. |
| **Capture** | Single physical shutter > `maxExposureDuration` (e.g., 2-hour mechanical bulb) | HARDWARE UNSUPPORTED | Replaced with honest computational multi-frame stacking. |
| **Studio** | Long Exposure (Water/Cloud/Light Trails/Motion/Crowd Removal/Traffic) | IMPLEMENTED AND TESTED | Multi-frame alignment & Metal/CI accumulation tested on synthetic sequences. |
| **Studio** | Portrait Depth, Visualization, Tap-to-Refocus, Computational Bokeh, Virtual Lighting | IMPLEMENTED, DEVICE TEST PENDING | Explicitly labeled as computational aperture simulation. |
| **Studio** | Panorama Stitching | IMPLEMENTED AND TESTED | Overlap tracking, Vision alignment, feathered blending. |
| **Studio** | Focus Stacking | IMPLEMENTED AND TESTED | Laplacian sharpness-map multi-frame fusion. |
| **Video** | 1080p / 4K / maxFPS, H.264 / HEVC / ProRes / Apple Log / Apple Log 2 / HDR / External Storage | IMPLEMENTED, DEVICE TEST PENDING | Runtime-gated per active camera format; manual controls & audio preserved. |
| **Library/Editor** | Grid, Full-screen Viewer, Badges, EXIF, Burst/Bracket Groups, Ratings, Favourites, Search, Albums | IMPLEMENTED, DEVICE TEST PENDING | PhotoKit + local non-destructive original vault. |
| **Library/Editor** | Non-destructive Editor (Tone, Beauty, Curves, HSL, LUT, Grain, Crop, Perspective, Portrait, Export) | IMPLEMENTED AND TESTED | Originals always preserved untouched. |
| **Hardware** | Physical Camera Control (`AVCaptureControl`) | IMPLEMENTED, DEVICE TEST PENDING | Runtime-guarded with `session.supportsControls`. |
