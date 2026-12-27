# AG iPhone Camera — Competitive Research Report

> **Date:** December 26, 2026  
> **Target Device:** iPhone 17 Pro Max (A19 Pro, 48MP Pro Fusion Triple Camera + 18MP Center Stage Front Camera)  
> **Target OS:** iOS 26.0+ deployment target (runtime target: iOS 27.3)  
> **Note:** All competitive findings are gathered from publicly available official websites, App Store listings, Apple documentation, and credible photography reviews. No proprietary code, paid assets, LUTs, or private algorithms were extracted or reused. All AG iPhone Camera profiles, shaders, and engines are original implementations.

---

## Executive Summary

Modern smartphone photography forces a false choice between:
1. **Heavily processed computational output** (crushed micro-contrast, oversharpened foliage, synthetic skin smoothing, harsh HDR tone mapping), and
2. **Bare-bones manual capture apps** that preserve natural rendering but lack live beauty, texture controls, portrait depth control, long-exposure stacking, and polished everyday usability.

**AG iPhone Camera** synthesizes the strongest engineering principles across **13 leading camera, colour, beauty, portrait, and computational photography apps**—plus iPhone 18 Pro Max's Photographic Styles 3 workflow—into one cohesive, native Swift/SwiftUI/Metal/AVFoundation application engineered specifically for the **iPhone 17 Pro Max**.

---

## Comprehensive Feature Comparison Matrix

Legend: `YES` = verified public feature · `PARTIAL` = limited/mode-specific · `NO` = not core focus · `PRO/IAP` = subscription or paid tier · `HW/OS` = device/OS dependent

| App | Natural / Low-Process RAW | Bayer RAW / ProRAW | Process Intensity | HDR / DR Enhancer | Manual ISO/SS/WB/MF | Monitoring (Hist/Zebra/Peak) | Live Styles / Film Looks | Custom `.cube` LUTs | Live Beauty / Skin | Portrait Depth / Bokeh | Long Exposure / Stack | Pro Video (ProRes/Log) | Built-in Editor |
|---|:---:|:---:|:---:|:---:|:---:|:---:|:---:|:---:|:---:|:---:|:---:|:---:|:---:|
| **Halide Mark III** | YES (Process Zero) | YES | Discrete (P0 / P1) | Tone Fusion (edit) | YES | YES | YES (Looks) | NO | NO | Depth view | NO | NO | YES (Photo Lab + BYO RAW) |
| **Moment Pro Camera II** | YES (Natural) | YES | 4-tier DRE | YES (Off/L/M/S) | YES (M/S/ISO) | YES | LUTs | YES (Preview/Bake) | NO | NO | Slow shutter | YES | Basic |
| **ProCamera** | PARTIAL | YES + TIFF | Preset modes | EDR / ISO-HDR / Bracket | YES (Full + Auto) | YES | Filters | NO | NO | YES | Slow shutter | YES (High bitrate/Ext) | YES |
| **Reeflex Pro Camera** | PARTIAL | YES + TIFF | Auto / Manual | Bracket / HDR | YES (ZSL) | YES | Presets | NO | NO | NO | YES (Motion/Trails/Bulb) | NO | Focus stack / Light |
| **Photon Camera** | YES (0% Process) | YES (16-bit ProRAW) | **0–100% continuous** | Blend levels | YES | YES | Basic | NO | NO | NO | NO | NO | Basic |
| **Obscura V** | PARTIAL | YES | Capture modes | Smart HDR | YES | YES | YES (Live/Custom) | NO | NO | YES | NO | YES | Library/Rate |
| **Leica LUX** | YES (Natural filmic) | YES | Look-based | Look HDR | YES | Basic | YES (Looks) | NO | Skin tones | YES (Lens sim) | NO | NO | Post Look/Lens |
| **B612** | NO | NO | Beauty strength | Basic | Minimal | Grid | YES (Live) | Custom filters | YES (Smart Beauty) | Soft blur | NO | Basic | YES (HSL/Curves) |
| **Facetune** | NO | NO | Retouch sliders | Enhance | Minimal | NO | Filters | NO | YES (Video+Photo) | Soft blur | NO | Retouch video | YES (Full retouch) |
| **Focos** | NO | Portrait/RAW | Aperture sim | Lighting | Basic | Depth map | Filters | NO | NO | YES (3D Light/Bokeh) | NO | NO | YES (Focus/Lens) |
| **VSCO** | RAW edit | Edit RAW | Recipe strength | Tone sliders | Basic cam | Grid | YES (200+ Film) | NO | AI touch-up | Blur | NO | Video grading | YES (Film X/HSL) |
| **Spectre Camera** | NO | Processed/HEIF | Duration | Multi-frame | Auto + AI | Level | NO | NO | NO | NO | YES (Crowd/Water/Trails) | Live Photo | Keyframe |
| **Camera+** | PARTIAL | YES | Clarity / ML | Auto enhance | YES | Basic | Presets | NO | NO | Depth | Slow shutter | NO | YES (Magic ML) |
| **AG iPhone Camera (Target)** | **YES (AG Pure)** | **YES (Bayer/ProRAW/TIFF)** | **0–100% + 3 Modes** | **YES (DRE + Multi-Frame)** | **YES (Full + S/ISO Pri)** | **YES (RGB Hist/Zebra/Peak/Loupe/Level)** | **YES (20 AG Looks + Styles 3 eq.)** | **YES (`.cube` Preview/Bake/Stack)** | **YES (Vision + Skin Seg Live)** | **YES (Depth/Bokeh/3D Light)** | **YES (Water/Clouds/Trails/Crowd)** | **YES (4K/Log/Log2/ProRes*)** | **YES (Non-destructive)** |

*\*ProRes RAW and external storage recording depend on runtime hardware/connected media checks.*

---

## Detailed Analysis of All 13 Reference Applications

### 1. Halide Mark III (`id885697368` — `https://www.halide.cam/`)
- **Current Verified Features:**
  - **Process Zero:** Bypasses Apple's heavy multi-frame Deep Fusion/aggressive sharpening/denoising pipeline by capturing single-frame Bayer RAW DNG data and rendering naturally with minimal digital cleanup.
  - **Looks (engineered with colorist Cullen Kelly):** Capture-time colour profiles (e.g., *Valencia*, *Rembrandt*, *Nova*, *Zephyr*, *Chroma Noir*) with HDR retention and optional film grain, halation, MTF character, and vignette—all reversible/toggleable.
  - **Tone Fusion:** Darkroom-inspired highlight recovery and shadow lift slider without artificial HDR muddiness.
  - **Photo Lab & Bring Your Own RAWs:** Post-capture Look switching, exposure/crop/Tone Fusion, plus importing third-party mirrorless/DSLR RAWs (Sony, Canon, Nikon, Leica, Fujifilm, Hasselblad).
  - **Pro Controls:** Tactile manual dials (ISO, shutter speed, WB, manual focus), focus peaking, focus loupe, macro, technical hardware readouts.
- **Image-Processing Approach:** RAW-first Bayer development with physically grounded tone curves and capture-time look rendering.
- **Public API Feasibility:** `AVCapturePhotoOutput` Bayer RAW (`availableRawPhotoPixelFormatTypes`), `CIRAWFilter` development, Metal custom tone mapping/grain/halation, `MTKView` live preview.
- **Limitations:** Cannot disable Apple's sensor-level read noise/analogue gain/optics ISP completely; Process Zero yields more luminance noise in low light and lower dynamic range than multi-frame fusion.
- **AG Adoption:** **AG Pure / Process Zero** engine with genuine Bayer RAW preservation, zero unnecessary sharpening/denoising, selectable **AG Tone Fusion** highlight/shadow recovery, and **Photo Lab-style** non-destructive look swapping.

### 2. Moment Pro Camera II (`id6748837351` — `https://www.momentprocamera.com/`)
- **Current Verified Features:**
  - **Natural Processing:** Bayer RAW-based pipeline with a subtle custom tone curve, preserving authentic grain and organic detail instead of aggressive stock sharpening.
  - **Dynamic Range Enhancer (DRE):** 4-level local tone-mapping pipeline built specifically for natural processing: **Off**, **Light**, **Medium**, **Strong**.
  - **Custom LUT Library:** Import industry-standard `.cube` 3D LUTs, organize into categories/folders, toggle **Preview-Only** (clean underlying capture) vs **Baked-In**.
  - **Pro Controls:** Full Manual, Shutter Priority, ISO Priority, manual WB, focus controls, physical lens locking, pro video & monitoring.
- **Public API Feasibility:** 100% feasible via `AVCapturePhotoOutput`, `CIColorCubeWithColorSpace` (3D `.cube` parser + Metal sampler), `AVCaptureDevice` exposure modes & lens locking via constituent device selection (`builtInWideAngleCamera`, etc.).
- **AG Adoption:** Dedicated **Dynamic Range Enhancer** (`Off / Light / Medium / Strong`) with user-locked intensity, **Shutter Priority / ISO Priority / Full Manual / Auto** exposure modes, and full **`.cube` LUT Studio** with preview-only vs baked-in flags.

### 3. ProCamera (`id694647259` — `https://www.procamera-app.com/`)
- **Current Verified Features:**
  - Auto, Semi-Auto, and Full Manual modes; independent focus & exposure reticles; manual ISO, shutter speed, WB (including grey-card calibration).
  - Capture formats: Bayer RAW (DNG), Apple ProRAW, TIFF, JPEG, HEIF; 48MP capture on compatible Pro sensors.
  - Exposure tools: EDR & ISO-HDR, exposure bracketing, histogram, zebra stripes, focus peaking, clipping warnings.
  - Extras: Portrait depth preview, focus/exposure presets, intervalometer, burst, selfie display flash, EXIF metadata viewer, high-bitrate video & external storage.
- **Public API Feasibility:** All core features via `AVFoundation` + `ImageIO` (`CGImageDestination` for TIFF/HEIF/JPEG) + `Photos`. Self-display flash via `flashMode` / max screen brightness Retina-style fallback.
- **AG Adoption:** Complete **dual independent AF/AE reticle system**, **TIFF/HEIF/JPEG/Bayer RAW/ProRAW** export matrix, **focus/exposure/WB presets**, **intervalometer**, **burst**, **high-res 48MP mode**, and rich **EXIF inspector**.

### 4. Reeflex Pro Camera (`id1550960155` — `https://reeflexstore.com/`)
- **Current Verified Features:**
  - **Zero Shutter Lag (ZSL)** optimized capture pipeline.
  - **Slow Shutter / Long Exposure:** Motion Blur (water/clouds) and Light Trails (traffic/stars), Live Exposure Building preview, advertised up to 2h / Bulb mode via multi-frame accumulation.
  - **Bracketing:** Exposure bracketing and Focus bracketing (plus focus stacking support).
  - Full manual ISO/SS/MF/WB, zebra, focus peaking, loupe, histogram, independent AF/AE reticles, RAW/ProRAW/TIFF/HEIF/JPEG.
- **Limitations:** iOS `AVCaptureDevice` caps *single physical sensor shutter duration* (`activeFormat.maxExposureDuration`, typically ~1 second). Multi-hour "bulb" exposures on iOS are *computational multi-frame stacking*, NOT a continuously open mechanical shutter—and AG must state this honestly.
- **AG Adoption:** **AG Zero-Lag Capture** configuration (`photoQualityPrioritization = .speed` when requested + warm pipeline), **exposure & focus bracketing**, **sharpness-map focus stacking**, and **computational long exposure with live frame-accumulation preview** (honestly labeled as stacked duration).

### 5. Photon Camera (`id1439310090` — `https://photon.cam/`)
- **Current Verified Features:**
  - **Process Control (0%–100%):** Signature continuous slider controlling processing intensity—from 0% (pure natural grain/detail, minimal cleanup) to 100% (maximum noise reduction & enhancement).
  - Full manual controls (Focus, ISO, SS, WB, Shutter Priority), live histogram, focus peaking, loupe, exposure clipping indicators, virtual horizon level.
  - True RAW, 16-bit Apple ProRAW, HEIF, JPEG, RAW + processed dual capture.
- **AG Adoption:** Continuous **Processing Intensity slider (0%–100%)** with crisp preset stops (`0%`, `10%`, `25%`, `50%`, `75%`, `100%`) transparently controlling sharpening, noise reduction, local contrast, and tone-curve blending in AG's own image pipeline (explicitly documented as AG pipeline strength, not a claim of toggling Apple's hidden ISP switches).

### 6. Obscura V (`id1579306989` — `https://benricemccarthy.com/`)
- **Current Verified Features:**
  - Industry-benchmark **one-handed ergonomics**, tactile haptic dials, gesture-driven adjustments, clutter-free viewfinder.
  - Live filters + custom filter builder.
  - RAW, ProRAW, HEIC, JPEG, Live Photos, Portrait, Video, multiple aspect ratios (`4:3`, `16:9`, `1:1`, `3:2`, `5:4`).
  - Integrated library syncing with Photos, star ratings, flagging, EXIF metadata.
- **AG Adoption:** **Clean, dark, thumb-reachable viewfinder chrome**, `UIImpactFeedbackGenerator` / `UISelectionFeedbackGenerator` tactile detents on dials & zoom steps, **multiple aspect ratios**, **gesture-based EV/focus control**, **star ratings/favourites**, and **one-handed quick drawers**.

### 7. Leica LUX (`id6477182657` — `https://www.leica-camera.com/`)
- **Current Verified Features:**
  - Signature colour science inspired by classic Leica bodies (*Classic*, *Contemporary*, *Vivid*, *Eternal*, monochrome variants), natural contrast, flattering skin tones.
  - Computational lens-character simulations recreating aperture bokeh falloff and vintage optical character.
  - Film grain, RAW/ProRAW, manual exposure/WB/focus, **post-capture swapping** of Looks, lens simulation, aperture, and focus point.
- **IP / Trademark Guardrail:** Zero Leica names, red-dot marks, lens names, or licensed colour profiles are copied.
- **AG Adoption:** Original **20 AG Colour Science Profiles** engineered with smooth highlight roll-off, calibrated skin-tone hue stability, micro-contrast curves, and non-destructive post-capture look swapping.

### 8. B612 (`id904209370`)
- **Current Verified Features:**
  - Real-time facial detection & dynamic tracking for live preview.
  - **Smart Beauty** face-aware adjustments, live skin smoothing, skin tone tuning, glow, blemish softening, custom filter creator, live video/photo filters, HSL/curves/split-tone editor.
- **AG Adoption:** **Restrained, photography-grade Live Beauty** powered 100% on-device by `Vision` (`VNDetectFaceLandmarksRequest`, `VNGeneratePersonSegmentationRequest`) + Metal bilateral/guided frequency-separation smoothing—preserving natural pores and avoiding cartoonish face-warping or identity distortion. Zero cloud uploads.

### 9. Facetune (`id1149994032` — `https://www.facetuneapp.com/`)
- **Current Verified Features:**
  - Skin smoothing, blotchiness/redness evening, spot blemish softening/healing, **detail preservation** (retaining natural texture while cleaning uneven tone), selective masking so eyes/eyebrows/lips/hair remain razor sharp.
  - Works in both photo and video pipelines.
- **AG Adoption:** **Frequency-separation skin engine** separating low-frequency blotchiness/redness from high-frequency pore detail, with landmark-derived **exclusion masks** protecting eyes, eyebrows, eyelashes, lips, nostrils, hair, and facial hair—usable both live in preview and non-destructively in the editor.

### 10. Focos (`id1274938524` — `https://focos.me/`)
- **Current Verified Features:**
  - Depth estimation & portrait segmentation, depth-map visualization.
  - **Post-capture tap-to-refocus**, computational bokeh simulating wide apertures (`f/1.4`–`f/16`), optical bokeh shapes (circular/creamy/swirly/polygonal), **3D virtual studio lighting** with movable light source & colour.
- **Honesty Guardrail:** Explicitly labeled **Computational Aperture Simulation** (never misrepresented as moving physical lens blades on iPhone 17 Pro Max).
- **AG Adoption:** **AGPortraitEngine** using `AVCaptureDepthDataOutput` / `AVPortraitEffectsMatte` / `VNGeneratePersonSegmentationRequest` + Metal variable-radius disc/cat-eye/swirl bokeh shader, depth-map overlay toggle, tap-to-refocus, and virtual portrait light sculpting.

### 11. VSCO (`id588013838` — `https://vsco.co/`)
- **Current Verified Features:**
  - Iconic film emulation aesthetic, RAW editing, **Grain**, **Fade** (lifted black point / matte curve), HSL, split toning, colour grading, borders, reusable **Recipes**.
- **IP Guardrail:** No VSCO preset matrices/data copied.
- **AG Adoption:** **AG Film Studio** with original parametric film looks, **Fine/Medium/Coarse luminance & chroma grain**, **Film Fade**, **Halation glow**, full **RGB Curves + 8-band HSL + 3-way Colour Wheels + Split Toning**, and savable **AG Recipes**.

### 12. Spectre Camera (`id1450074595` — `https://spectre.cam/`)
- **Current Verified Features:**
  - Computational handheld long exposure capturing bursts of frames over 1–9s with **computer-vision frame alignment & stabilization**.
  - **Crowd removal** (median/trimmed-mean stacking removes transient moving subjects).
  - **Light trails** (maximum-luminance / additive highlight stacking).
  - **Silky water / clouds** (temporal mean blending with motion masking).
  - Live exposure building preview and Live Photo motion replay.
- **Public API Feasibility:** 100% feasible via `AVCaptureVideoDataOutput` + `Vision` (`VNTranslationalImageRegistrationRequest` / `VNHomographicImageRegistrationRequest`) + Metal accumulator kernels (`mean`, `trimmedMedian`, `maxLighten`).
- **AG Adoption:** **AGLongExposureEngine** implementing real homographic/translational alignment + 6 dedicated computational modes (*Water Smoothing*, *Cloud Motion*, *Light Trails*, *Moving Object Blur*, *Crowd Removal*, *Night Traffic Trails*) with live building preview.

### 13. Camera+ (`id1313580627`)
- **Current Verified Features:**
  - Unified pro capture + full photo editor in one app, RAW, Macro, Slow Shutter, Clarity/micro-contrast enhancement, exposure/white-balance controls, presets.
- **AG Adoption:** Seamless capture-to-**AG Photo Editor** workflow inside one app with **non-destructive edit recipes**, original preservation, clarity/texture tuning, perspective/crop, and multi-format high-quality export.

---

## Feature Feasibility & Architecture Decision Summary

### Natively Achievable on iPhone 17 Pro Max (Public APIs)
- Bayer RAW (`DNG`) + Apple ProRAW (`12MP`/`48MP` runtime-detected) + `HEIF` + `JPEG` + `TIFF` + `Live Photos`
- All 3 rear physical cameras (`13mm`, `24mm`, `100mm` + `2x`/`8x` sensor-crop optical-quality steps) + `18mm`/`f/1.9` Center Stage front camera
- Manual ISO, shutter speed, EV bias, white balance (temperature/tint + grey card), manual lens position, lens lock, dual AF/AE reticles
- Live RGB & luminance histogram, zebra stripes, highlight/shadow clipping, focus peaking (Sobel edge Metal shader), focus loupe, grids (thirds/golden/crosshair), CoreMotion gyroscope horizon level & tiltmeter
- Multi-frame exposure bracketing + alignment + motion/ghost-aware Mertens/radiance HDR fusion & filmic tone mapping
- Focus bracketing + Laplacian sharpness-map focus stacking
- Real-time `Vision` face/landmark/person segmentation + Metal frequency-separation **Soft Skin**, **Glow**, **Film Grain**, **Halation**, and **Live Beauty** (all processed 100% locally on-device)
- `.cube` 3D LUT parsing, library management, preview-only vs baked-in, LUT stacking
- Computational long exposure (`Water`, `Clouds`, `Trails`, `Crowd Removal`) via `Vision` registration + Metal accumulation
- Computational panorama stitching via `Vision` registration + feather blending
- Depth-based computational bokeh, depth visualization, post-capture refocus, virtual portrait lighting
- 1080p / 4K video up to device-reported max frame rate, H.264 / HEVC / ProRes / Apple Log / Apple Log 2 (runtime-gated), external storage URL routing, manual video controls, live monitoring overlays

### Explicitly Honest Limitations (Public API / Physics)
- **No physical variable aperture** (`ƒ/1.48–ƒ/4.0` is exclusive to iPhone 18 Pro Max main lens hardware).
- **No direct third-party API to toggle Apple's proprietary Photographic Styles 3 ISP engine** (AG builds an original, superiorly tunable equivalent via Metal/Core Image/Vision).
- **No public switch to disable 100% of Apple's internal sensor ISP** (Bayer RAW DNG is the closest genuine low-processing path; ProRAW is demosaiced & partially processed).
- **No true multi-minute single physical sensor exposure** (long exposures > `maxExposureDuration` are computational multi-frame stacks).
- **No fake optical zoom claims** (always reports active physical lens & sensor-crop status).
- **No fabricated image quality claims or unmeasured FPS guarantees** (all validation benchmarks live in `Documentation/TESTING/IMAGE_QUALITY_REPORT.md` pending physical iPhone 17 Pro Max testing).
