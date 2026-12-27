# Photon HDR adaptation notes

## Licensing and source handling

The upstream [PhotonCamera](https://github.com/eszdman/PhotonCamera) repository is licensed under GPL-3.0. OPcamera's application source is currently MIT-licensed. This change therefore does **not** copy, translate, vendor, or link PhotonCamera source files, binaries, model weights, or shaders. It is an independent iOS implementation informed by public descriptions of computational-photography techniques.

## Current OPcamera implementation

The optional **Photon HDR (RAW)** strategy uses:

1. AVFoundation three-frame bracket capture requesting Bayer RAW, capped to 12MP to bound peak memory on iPhone.
2. Core Image CIRAWFilter development with conservative sharpening and denoising.
3. Per-frame exposure normalization using actual EXIF shutter-time × ISO where available, with recorded exposure-target-bias as a fallback.
4. Reference-frame selection based on the capture nearest 0 EV, moved into the centre slot expected by the reference-based fusion engine.
5. OPcamera's existing Vision translational registration and 16-bit half-float Metal exposure/ghost fusion.
6. Existing natural tone mapping and HEIF output. The centre DNG is retained as the original RAW resource.

If Bayer RAW is unavailable on the active camera path, OPcamera falls back to its processed-frame fusion and labels the saved result accordingly. If a RAW frame cannot be developed, the centre bracket exposure is retained and the capture is not falsely labelled as a successful RAW fusion.

## Scope and limitations

This is **not** a full port of PhotonCamera's Android RAW-CFA merge, Halide alignment, Vulkan compute graph, or learned denoising models. The initial iOS implementation demosaics each RAW frame through Apple's RAW decoder before alignment and fusion. It does not claim to beat Apple's built-in processing; that requires controlled comparisons on the physical device using matched scenes, exposure conditions, and output sizes.

The first implementation intentionally limits the burst to three 12MP Bayer RAW frames. Higher resolutions, more frames, and denser motion alignment should only be added after profiling peak memory and thermal behaviour on the target iPhone.
