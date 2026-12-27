# AG iPhone Camera v1.0.0 — Release Notes

- **Target Device:** iPhone 17 Pro Max (deployment target: iOS 26.0+, runtime guards for iOS 27.x)
- **Bundle Identifier:** `com.mindgrind.agiphonecamera`
- **Signing Status:** **UNSIGNED** — Must be signed prior to installation using AltStore, SideStore, Sideloadly, Feather, or an Apple Developer signing profile.
- **Direct IPA Download:** `AGiPhoneCamera.ipa` attached to this GitHub Release alongside `AGiPhoneCamera.ipa.sha256` and `BUILD_INFO.txt`.

## Highlights
- 18 modular Swift/SwiftUI/Metal/CoreImage/Vision/AVFoundation engines.
- **AG Pure / Process Zero**, **AG Natural** (default), and **AG Smart HDR Fusion** (multi-frame bracket alignment + ghost-weighted exposure fusion).
- **Dynamic Range Enhancer** (`Off / Light / Medium / Strong`) + continuous **0–100% Processing Intensity** control.
- **AG Photographic Styles Engine** (Photographic Styles 3-inspired equivalent): *Standard*, *Soft Skin*, *Glow*, *Film*, *Fine Detail*, *Natural Texture*, independent grain/halation/fade, colour/tone controls.
- **On-device Live Beauty Engine**: Vision face/landmark exclusion masks (protecting eyes, eyebrows, eyelashes, lips, hair) + bilateral frequency separation preserving natural skin pores.
- **20 Original AG Colour Profiles**, full **`.cube` 3D LUT Studio** (preview-only vs baked, stacking), RGB Curves, 8-band HSL, 3-way Colour Wheels, Split Toning.
- **Full Pro Camera**: Manual ISO/SS/EV/WB/MF, S/ISO Priority, dual AF/AE reticles, live RGB/luma histogram, zebra stripes, focus peaking, loupe, CoreMotion horizon level, lens locking (13mm/24mm/100mm + 2x/8x crop + 18MP front).
- **Computational Studio**: Long Exposure (Water/Clouds/Light Trails/Motion/Crowd Removal/Traffic), Portrait Depth & Computational Bokeh (clearly labeled computational), Panorama Stitching, Focus Stacking.
- **Pro Video**: 1080p/4K/maxFPS, H.264/HEVC/ProRes/Apple Log/Apple Log 2 (runtime-gated), external storage, manual video controls.
- **Integrated Library & Non-Destructive Editor** preserving untouched originals.

## Installation (Unsigned IPA)
1. Download `AGiPhoneCamera.ipa` from this release.
2. Verify integrity using `shasum -a 256 AGiPhoneCamera.ipa` against `AGiPhoneCamera.ipa.sha256`.
3. Sideload and sign onto your iPhone 17 Pro Max using **SideStore**, **AltStore**, **Sideloadly**, or **Feather**.
4. Trust the signing certificate in *Settings > General > VPN & Device Management* and enable **Developer Mode** if prompted.
5. Grant Camera, Microphone, Photos, and Motion permissions on first launch.

## Known Limitations
- Physical variable aperture (`ƒ/1.48–ƒ/4.0`) requires iPhone 18 Pro Max hardware.
- Apple's proprietary Photographic Styles 3 ISP API is not publicly exposed to third-party apps on iOS 26/27.
- Physical iPhone 17 Pro Max field image-quality and FPS benchmarks remain pending real-device testing.
