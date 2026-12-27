# AG iPhone Camera — Image Quality Validation Plan & Report

> **Status:** Automated synthetic/unit-test verification executes in CI on macOS; **physical iPhone 17 Pro Max field photography results are PENDING** until tested on an actual device running iOS 27.3.  
> **Policy:** Zero fabricated metrics. Unmeasured device scenes remain explicitly marked `PENDING DEVICE CAPTURE`.

## 12-Scene Validation Matrix (iPhone 17 Pro Max)

For each scene, capture and compare:
1. **AG Pure / Process Zero** (Bayer RAW DNG + minimal development)
2. **AG Natural** (Balanced natural curve, DRE Off vs Light)
3. **AG Smart HDR** (3-frame exposure bracket fusion)
4. **RAW Developed by AG** (`CIRAWFilter` tuned baseline)
5. **Apple Stock Camera Reference** (HEIF / ProRAW side-by-side)

| # | Scene | Primary Metrics | AG Pure | AG Natural | AG Smart HDR | AG RAW Dev | Stock Ref |
|---|---|---|---|---|---|---|---|
| 1 | Outdoor sunlight | Highlight clipping, sky roll-off, colour neutrality | PENDING | PENDING | PENDING | PENDING | PENDING |
| 2 | Backlit portrait | Skin exposure, rim-light halation, shadow hair detail | PENDING | PENDING | PENDING | PENDING | PENDING |
| 3 | Indoor warm lighting (2700–3200K) | WB accuracy, skin warmth, chroma noise | PENDING | PENDING | PENDING | PENDING | PENDING |
| 4 | Indoor cool lighting (5000–6500K) | Tint accuracy, fluorescent green cast, shadow cleanliness | PENDING | PENDING | PENDING | PENDING | PENDING |
| 5 | Night street | Highlight bloom, noise grain quality, dynamic range | PENDING | PENDING | PENDING | PENDING | PENDING |
| 6 | High-contrast landscape | Shadow retention, cloud detail, halo absence | PENDING | PENDING | PENDING | PENDING | PENDING |
| 7 | Dark clothing vs bright sky | Black point integrity, edge halos, clipping % | PENDING | PENDING | PENDING | PENDING | PENDING |
| 8 | Skin under mixed lighting | Soft Skin pore retention, eye/brow sharpness, hue consistency | PENDING | PENDING | PENDING | PENDING | PENDING |
| 9 | Detailed foliage | Oversharpening halos, micro-contrast naturalness | PENDING | PENDING | PENDING | PENDING | PENDING |
| 10 | Moving subject | Ghosting rejection, shutter lag, sharpness | PENDING | PENDING | PENDING | PENDING | PENDING |
| 11 | Bright sky + deep shadows | DRE Off/L/M/S comparison, local contrast naturalness | PENDING | PENDING | PENDING | PENDING | PENDING |
| 12 | Macro detail (13mm UW) | Minimum focus sharpness, chromatic aberration, fine texture | PENDING | PENDING | PENDING | PENDING | PENDING |

## Performance Measurements (Pending Physical iPhone 17 Pro Max)

| Metric | Target | Measured (iPhone 17 Pro Max) |
|---|---|---|
| Live Preview FPS (Natural, Rear 24mm) | 60 fps | PENDING |
| Live Preview FPS (Soft Skin + Vision) | ≥ 30 fps | PENDING |
| Capture-to-Save Latency (HEIF / Natural) | < 450 ms | PENDING |
| Capture-to-Save Latency (Bayer RAW DNG) | < 600 ms | PENDING |
| HDR 3-Frame Fusion Latency | < 2.5 s | PENDING |
| Thermal Degradation Trigger | Graceful downgrade at `.serious` / `.critical` | Implemented in `AGMetalRenderer` / `AGCameraEngine` (Device test PENDING) |
| Peak Memory Usage (12MP / 48MP ProRAW) | No jetsam | PENDING |

## iPhone 18 Pro Max Comparison
Reference photographs captured directly on an iPhone 18 Pro Max are required before making any comparative quality claim against Apple's A20 Pro / Photographic Styles 3 pipeline or variable-aperture optics.
