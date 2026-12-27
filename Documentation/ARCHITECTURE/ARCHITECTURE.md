# AG iPhone Camera — System Architecture

## Design Goals
1. **Image Quality First:** Extended linear working space (`RGBAh` / `RGBAf`), RAW-first development (`CIRAWFilter` on genuine Bayer RAW DNG), smooth filmic highlight roll-off, zero aggressive default sharpening or plastic skin smoothing.
2. **Preview–Capture Parity:** One unified `AGImagePipeline` consumes `AGRenderConfiguration` for both the live `MTKView` viewfinder and final full-resolution saved images.
3. **100% On-Device & Private:** Vision face landmarks, person segmentation, skin frequency separation, LUTs, HDR fusion, long exposure, and panorama run strictly on the device GPU/CPU/Neural Engine with zero network calls.
4. **Honest Hardware Representation:** `AGCapabilityManager` probes real `AVCaptureDevice` capabilities at runtime. Computational bokeh, multi-frame bulb stacking, and processing intensity are labeled accurately.
5. **TN3121 Low-Overhead Capture:** Native bi-planar YUV (`420f` / `x420` for 10-bit HDR/Log), `alwaysDiscardsLateVideoFrames = true`, dedicated serial `sessionQueue` and `videoDataQueue`, and thermal-state graceful degradation.

## The 18 Independent Engines

| # | Engine | Module Path | Responsibility |
|---|---|---|---|
| 1 | `AGCameraEngine` | `Camera/AGCameraEngine.swift` | Serialized `AVCaptureSession`, lens discovery & locking, zoom, manual ISO/SS/WB/MF, dual AF/AE, Camera Control (`AVCaptureControl`), thermal monitoring |
| 2 | `AGCaptureEngine` | `Capture/AGCaptureEngine.swift` | HEIF/JPEG/TIFF/Bayer RAW/ProRAW/RAW+HEIF/Live Photo capture, burst, timer, intervalometer, exposure & focus bracketing |
| 3 | `AGRAWEngine` | `RAW/AGRAWEngine.swift` | `CIRAWFilter` Bayer RAW & ProRAW DNG development, manual WB Kelvin/tint, lens correction, controlled sharpening/NR, metadata retention |
| 4 | `AGNaturalProcessingEngine` | `Processing/AGNaturalProcessingEngine.swift` | AG Pure (Process Zero), AG Natural, Dynamic Range Enhancer (`Off/Light/Medium/Strong`), Processing Intensity (0–100%), Tone Fusion, filmic tone mapping |
| 5 | `AGHDRFusionEngine` | `HDR/AGHDRFusionEngine.swift` | Multi-frame exposure bracketing, `Vision` alignment, motion/ghost weighting, Mertens exposure fusion, natural tone mapping |
| 6 | `AGPhotographicStylesEngine` | `Filters/AGPhotographicStylesEngine.swift` | Photographic Styles 3-inspired unified orchestrator (texture + tone + colour + warmth/tint + grain + intensity) |
| 7 | `AGSkinSegmentationEngine` | `Vision/AGSkinSegmentationEngine.swift` | On-device `Vision` face landmarks (excluding eyes/brows/lashes/lips/hair), `VNGeneratePersonSegmentationRequest`, semantic matte fusion, YCbCr skin-tone probability |
| 8 | `AGBeautyEngine` | `Beauty/AGBeautyEngine.swift` | Frequency-separated skin smoothing, pore/texture preservation, blemish softening, redness correction, skin tone/brightness/warmth/glow, before/after comparison |
| 9 | `AGTextureEngine` | `Texture/AGTextureEngine.swift` | 6 texture presets (`Standard`, `Soft Skin`, `Glow`, `Film`, `Fine Detail`, `Natural Texture`), highlight bloom glow, grain & halation |
| 10 | `AGColourScienceEngine` | `ColourScience/AGColourScienceEngine.swift` | 20 original AG photographic looks + RGB curves, 8-band HSL, 3-way colour wheels, split toning, vignette, vibrance/saturation |
| 11 | `AGFilmEngine` | `ColourScience/AGFilmEngine.swift` | AG Film Studio: Fine/Medium/Coarse luminance & chroma grain, film fade, halation, savable custom Recipes |
| 12 | `AGMetalRenderer` | `Metal/AGMetalRenderer.swift` + `AGShaders.metal` | `CVMetalTextureCache`, `MTKView` live viewfinder, Metal compute/fragment shaders, CPU `CIContext` fallback for tests/simulators |
| 13 | `AGPortraitEngine` | `Portrait/AGPortraitEngine.swift` | Depth map visualization, subject separation, computational aperture bokeh (`f/1.4`–`f/16` labeled computational), tap-to-refocus, virtual 3D portrait lighting |
| 14 | `AGLongExposureEngine` | `LongExposure/AGLongExposureEngine.swift` | `Vision` registration + temporal stacking for Water Smoothing, Cloud Motion, Light Trails, Moving Object Blur, Crowd Removal, Night Traffic Trails |
| 15 | `AGPanoramaEngine` | `Panorama/AGPanoramaEngine.swift` | Motion overlap tracking, `Vision` alignment, exposure normalization, feathered panorama stitching, output resolution reporting |
| 16 | `AGPhotoLibraryEngine` | `Library/AGPhotoLibraryEngine.swift` | PhotoKit sync + local AG original vault with sidecar JSON recipes, EXIF inspector, RAW/Live/Burst/Bracket grouping, ratings, favourites, search |
| 17 | `AGPhotoEditorEngine` | `Editor/AGPhotoEditorEngine.swift` | Non-destructive editor over full AG pipeline + crop, perspective correction, portrait refocus, high-quality HEIF/JPEG/TIFF/PNG export |
| 18 | `AGCapabilityManager` | `Camera/AGCapabilityManager.swift` | Runtime hardware & OS capability audit (lenses, 48MP, Bayer RAW, ProRAW, Apple Log/Log 2, ProRes, depth, semantic mattes, thermal state) |

## Data Flow

```mermaid
flowchart LR
  Sensor["AVCaptureDevice (iPhone 17 Pro Max)"] --> Session["AGCameraEngine (sessionQueue)"]
  Session -->|"YUV 420f / x420"| VideoQ["videoDataQueue"]
  Session -->|"DNG / HEIF / Bracket / Depth"| Capture["AGCaptureEngine"]
  VideoQ --> Vision["AGSkinSegmentationEngine (Vision)"]
  VideoQ --> Hist["AGMonitoringAnalyzer (Accelerate)"]
  VideoQ --> Pipe["AGImagePipeline"]
  Vision --> Pipe
  Capture --> RAW["AGRAWEngine (CIRAWFilter)"]
  Capture --> HDR["AGHDRFusionEngine (Align + Mertens)"]
  RAW --> Pipe
  HDR --> Pipe
  Pipe --> Metal["AGMetalRenderer / AGShaders.metal"]
  Metal --> View["MTKView Live Viewfinder"]
  Metal --> Save["AGPhotoLibraryEngine (Original + Sidecar)"]
```
