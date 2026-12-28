import Foundation
import Metal
import CoreImage
import CoreVideo

public final class AGMetalRenderer: @unchecked Sendable {
    public let device: MTLDevice?
    public let commandQueue: MTLCommandQueue?
    public let ciContext: CIContext
    public let colourSpace: CGColorSpace
    public let workingColourSpace: CGColorSpace
    public let hasMetal: Bool

    private var textureCache: CVMetalTextureCache?
    private var overlayPipeline: MTLComputePipelineState?
    private var tonePipeline: MTLComputePipelineState?
    private var grainPipeline: MTLComputePipelineState?
    private var skinPipeline: MTLComputePipelineState?
    private var stackPipeline: MTLComputePipelineState?
    private var dualExposurePipeline: MTLComputePipelineState?
    private var hdrMergePipeline: MTLComputePipelineState?
    private var hdrNormalizePipeline: MTLComputePipelineState?
    private var chromaDenoisePipeline: MTLComputePipelineState?
    private var actionPanPipeline: MTLComputePipelineState?
    private var nightSightPipeline: MTLComputePipelineState?
    private var portraitBokehPipeline: MTLComputePipelineState?

    public init() {
        let mtl = MTLCreateSystemDefaultDevice()
        self.device = mtl
        self.commandQueue = mtl?.makeCommandQueue()
        self.hasMetal = (mtl != nil)

        let displayP3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let extendedLinear = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) ?? displayP3
        self.colourSpace = displayP3
        self.workingColourSpace = extendedLinear

        let options: [CIContextOption: Any] = [
            .workingColorSpace: extendedLinear,
            .outputColorSpace: displayP3,
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false,
            .highQualityDownsample: true
        ]

        if let mtl {
            self.ciContext = CIContext(mtlDevice: mtl, options: options)
            var cache: CVMetalTextureCache?
            CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, mtl, nil, &cache)
            self.textureCache = cache
            compileKernels(device: mtl)
        } else {
            self.ciContext = CIContext(options: options)
        }
    }

    private func compileKernels(device: MTLDevice) {
        guard let library = device.makeDefaultLibrary() else {
            AGLogger.metal.warning("Default Metal library unavailable; using Core Image fallback.")
            return
        }
        overlayPipeline = makePipeline(library: library, name: "agFocusPeakingAndZebra")
        tonePipeline = makePipeline(library: library, name: "agFilmicToneMap")
        grainPipeline = makePipeline(library: library, name: "agFilmGrainAndHalation")
        skinPipeline = makePipeline(library: library, name: "agBilateralSkinSmooth")
        stackPipeline = makePipeline(library: library, name: "agLongExposureAccumulate")
        dualExposurePipeline = makePipeline(library: library, name: "igGCamDualExposure")
        hdrMergePipeline = makePipeline(library: library, name: "igGCamHDRMerge")
        hdrNormalizePipeline = makePipeline(library: library, name: "igGCamHDRNormalize")
        chromaDenoisePipeline = makePipeline(library: library, name: "igChromaDenoise")
        actionPanPipeline = makePipeline(library: library, name: "igActionPanBlur")
        nightSightPipeline = makePipeline(library: library, name: "igNightSightEnhance")
        portraitBokehPipeline = makePipeline(library: library, name: "agPortraitPremultipliedBokeh")
    }

    private func makePipeline(library: MTLLibrary, name: String) -> MTLComputePipelineState? {
        guard let fn = library.makeFunction(name: name) else { return nil }
        do {
            return try library.device.makeComputePipelineState(function: fn)
        } catch {
            AGLogger.metal.error("Metal kernel \(name) failed: \(error.localizedDescription)")
            return nil
        }
    }

    public static func isWithinPixelBudget(width: Int, height: Int, maximumPixels: Int) -> Bool {
        guard width > 0, height > 0, maximumPixels > 0,
              width <= Int.max / height else {
            return false
        }
        return width * height <= maximumPixels
    }

    /// Thermal-aware preview downscale factor so viewfinder never stalls under heat load.
    public static func thermalPreviewScale(for state: ProcessInfo.ThermalState) -> CGFloat {
        switch state {
        case .nominal: return 1.0
        case .fair: return 0.9
        case .serious: return 0.65
        case .critical: return 0.45
        @unknown default: return 0.75
        }
    }

    /// Encodes GPU focus peaking, zebra stripes, and clipping overlays onto an existing command buffer
    /// with zero synchronous `waitUntilCompleted()` stall on the main rendering thread.
    @discardableResult
    public func encodeOverlayKernels(
        into commandBuffer: MTLCommandBuffer,
        input: MTLTexture,
        output: MTLTexture,
        settings: AGOverlaySettings,
        phase: Float
    ) -> Bool {
        guard let pipeline = overlayPipeline,
              let enc = commandBuffer.makeComputeCommandEncoder() else {
            return false
        }
        struct Params {
            var peakingEnabled: Float
            var peakingThreshold: Float
            var zebraEnabled: Float
            var zebraThreshold: Float
            var clippingEnabled: Float
            var phase: Float
        }
        var p = Params(
            peakingEnabled: settings.showFocusPeaking ? 1.0 : 0.0,
            peakingThreshold: Float(settings.focusPeakingThreshold),
            zebraEnabled: settings.showZebra ? 1.0 : 0.0,
            zebraThreshold: Float(settings.zebraThreshold),
            clippingEnabled: settings.showClippingWarnings ? 1.0 : 0.0,
            phase: phase
        )
        enc.setComputePipelineState(pipeline)
        enc.setTexture(input, index: 0)
        enc.setTexture(output, index: 1)
        enc.setBytes(&p, length: MemoryLayout<Params>.stride, index: 0)

        let tgW = min(pipeline.threadExecutionWidth, 16)
        let tgH = max(1, min(pipeline.maxTotalThreadsPerThreadgroup / tgW, 16))
        let threadsPerGroup = MTLSize(width: tgW, height: tgH, depth: 1)
        let grid = MTLSize(width: output.width, height: output.height, depth: 1)
        enc.dispatchThreads(grid, threadsPerThreadgroup: threadsPerGroup)
        enc.endEncoding()
        return true
    }

    /// Applies real GPU focus peaking, zebra stripes, and clipping overlays onto a Metal texture when available.
    public func applyOverlayKernels(
        input: MTLTexture,
        output: MTLTexture,
        settings: AGOverlaySettings,
        phase: Float
    ) {
        guard let queue = commandQueue,
              let cmd = queue.makeCommandBuffer(),
              encodeOverlayKernels(into: cmd, input: input, output: output, settings: settings, phase: phase) else {
            return
        }
        cmd.commit()
        cmd.waitUntilCompleted()
    }

    public func renderToCGImage(_ image: CIImage, extent: CGRect? = nil) -> CGImage? {
        let rect = extent ?? image.extent
        guard rect.width > 0, rect.height > 0, rect.width.isFinite, rect.height.isFinite else {
            return nil
        }
        return ciContext.createCGImage(image, from: rect, format: .RGBA8, colorSpace: colourSpace)
    }

    public func renderToRGBA8(_ image: CIImage, extent: CGRect? = nil) -> (bytes: [UInt8], width: Int, height: Int)? {
        let rect = (extent ?? image.extent).integral
        let w = Int(rect.width)
        let h = Int(rect.height)
        guard w > 0, h > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress else { return }
            ciContext.render(
                image,
                toBitmap: base,
                rowBytes: w * 4,
                bounds: rect,
                format: .RGBA8,
                colorSpace: colourSpace
            )
        }
        return (bytes, w, h)
    }

    public func makeCIImage(from pixelBuffer: CVPixelBuffer) -> CIImage {
        CIImage(cvPixelBuffer: pixelBuffer)
    }

    /// Creates a 16-bit half-float (`rgba16Float`) Metal texture from a `CIImage` for high-DR GPU fusion.
    public func makeRGBA16FloatTexture(from image: CIImage, extent: CGRect? = nil) -> MTLTexture? {
        guard let device, let queue = commandQueue else { return nil }
        let rect = (extent ?? image.extent).integral
        let w = Int(rect.width)
        let h = Int(rect.height)
        guard w > 0, h > 0 else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        desc.usage = [.shaderRead, .shaderWrite, .renderTarget]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc),
              let cmd = queue.makeCommandBuffer() else { return nil }
        let shifted = image.transformed(by: CGAffineTransform(translationX: -rect.origin.x, y: -rect.origin.y))
        ciContext.render(
            shifted,
            to: tex,
            commandBuffer: cmd,
            bounds: CGRect(x: 0, y: 0, width: w, height: h),
            colorSpace: workingColourSpace
        )
        cmd.commit()
        cmd.waitUntilCompleted()
        return tex
    }

    /// Applies the clean-room bilateral skin kernel on the shared Metal queue.
    /// The caller applies the feathered face/skin mask once at the final composite.
    public func applySkinSmoothingGPU(
        _ image: CIImage,
        skinMask: CIImage,
        smoothStrength: Float,
        textureRetention: Float
    ) -> CIImage? {
        guard smoothStrength > 0.005,
              let device,
              let queue = commandQueue,
              let pipeline = skinPipeline else {
            return nil
        }

        let bounds = image.extent.integral
        let width = Int(bounds.width)
        let height = Int(bounds.height)
        let maskBounds = skinMask.extent.integral
        guard bounds.width.isFinite, bounds.height.isFinite,
              maskBounds.width > 0, maskBounds.height > 0,
              Self.isWithinPixelBudget(
                width: width,
                height: height,
                maximumPixels: OPCameraTuningConfig.MetalProcessing.maximumSkinSmoothingPixels
              ) else {
            return nil
        }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        descriptor.storageMode = .shared

        guard let inputTexture = device.makeTexture(descriptor: descriptor),
              let maskTexture = device.makeTexture(descriptor: descriptor),
              let outputTexture = device.makeTexture(descriptor: descriptor),
              let commandBuffer = queue.makeCommandBuffer() else {
            return nil
        }

        let textureBounds = CGRect(x: 0, y: 0, width: width, height: height)
        let imageOffset = CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY)
        let shiftedImage = image.transformed(by: imageOffset)

        // Map the mask extent to the exact image rectangle before rendering it.
        let maskScaleX = bounds.width / maskBounds.width
        let maskScaleY = bounds.height / maskBounds.height
        let maskToImage = CGAffineTransform(
            a: maskScaleX,
            b: 0,
            c: 0,
            d: maskScaleY,
            tx: bounds.minX - maskBounds.minX * maskScaleX,
            ty: bounds.minY - maskBounds.minY * maskScaleY
        )
        let shiftedMask = skinMask
            .transformed(by: maskToImage)
            .transformed(by: imageOffset)
            .cropped(to: textureBounds)

        ciContext.render(
            shiftedImage,
            to: inputTexture,
            commandBuffer: commandBuffer,
            bounds: textureBounds,
            colorSpace: workingColourSpace
        )
        ciContext.render(
            shiftedMask,
            to: maskTexture,
            commandBuffer: commandBuffer,
            bounds: textureBounds,
            colorSpace: workingColourSpace
        )

        struct SkinParams {
            var smoothStrength: Float
            var textureRetention: Float
            var rednessCorrection: Float
            var warmth: Float
        }
        var params = SkinParams(
            smoothStrength: min(max(smoothStrength, 0.0), 1.0),
            textureRetention: min(max(textureRetention, 0.0), 1.0),
            rednessCorrection: 0.0,
            warmth: 0.0
        )

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return nil }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(inputTexture, index: 0)
        encoder.setTexture(maskTexture, index: 1)
        encoder.setTexture(outputTexture, index: 2)
        encoder.setBytes(&params, length: MemoryLayout<SkinParams>.stride, index: 0)
        dispatch(encoder: encoder, pipeline: pipeline, width: width, height: height)
        encoder.endEncoding()

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        guard commandBuffer.status == .completed,
              let result = CIImage(mtlTexture: outputTexture, options: [.colorSpace: workingColourSpace]) else {
            if let error = commandBuffer.error {
                AGLogger.metal.warning("GPU skin smoothing fell back to Core Image: \(error.localizedDescription)")
            }
            return nil
        }

        return result
            .transformed(by: CGAffineTransform(translationX: bounds.minX, y: bounds.minY))
            .cropped(to: bounds)
    }

    /// GPU Metal 16-bit half-float HDR+ multi-frame merge with ghost rejection.
    /// Returns `nil` when Metal compute pipelines are unavailable (e.g., headless fallback).
    public func fuseFramesGPU(
        frames: [CIImage],
        referenceIndex: Int,
        ghostThreshold: Float = 0.22,
        wellExposedSigma: Float = 0.22
    ) -> CIImage? {
        guard frames.count >= 2,
              let device,
              let queue = commandQueue,
              let mergePipe = hdrMergePipeline,
              let normPipe = hdrNormalizePipeline else {
            return nil
        }

        guard frames.indices.contains(referenceIndex) else { return nil }
        let bounds = frames[referenceIndex].extent.integral
        let w = Int(bounds.width)
        let h = Int(bounds.height)
        guard Self.isWithinPixelBudget(
                width: w,
                height: h,
                maximumPixels: OPCameraTuningConfig.MetalProcessing.maximumRGBHDRPixels
              ),
              let refTex = makeRGBA16FloatTexture(from: frames[referenceIndex], extent: bounds) else {
            return nil
        }

        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        desc.usage = [.shaderRead, .shaderWrite, .renderTarget]
        desc.storageMode = .shared
        guard let accColorA = device.makeTexture(descriptor: desc),
              let accColorB = device.makeTexture(descriptor: desc),
              let accWeightA = device.makeTexture(descriptor: desc),
              let accWeightB = device.makeTexture(descriptor: desc),
              let outTex = device.makeTexture(descriptor: desc) else {
            return nil
        }

        struct MergeParams {
            var weightSum: Float
            var ghostThreshold: Float
            var wellExposedSigma: Float
            var isFirstFrame: Float
        }

        var readColor = accColorA
        var writeColor = accColorB
        var readWeight = accWeightA
        var writeWeight = accWeightB
        var didAccumulateAny = false

        for frame in frames {
            guard let frameTex = makeRGBA16FloatTexture(from: frame, extent: bounds),
                  let cmd = queue.makeCommandBuffer(),
                  let enc = cmd.makeComputeCommandEncoder() else {
                continue
            }
            var params = MergeParams(
                weightSum: 0,
                ghostThreshold: ghostThreshold,
                wellExposedSigma: wellExposedSigma,
                isFirstFrame: didAccumulateAny ? 0.0 : 1.0
            )
            enc.setComputePipelineState(mergePipe)
            enc.setTexture(refTex, index: 0)
            enc.setTexture(frameTex, index: 1)
            enc.setTexture(readColor, index: 2)
            enc.setTexture(readWeight, index: 3)
            enc.setTexture(writeColor, index: 4)
            enc.setTexture(writeWeight, index: 5)
            enc.setBytes(&params, length: MemoryLayout<MergeParams>.stride, index: 0)
            dispatch(encoder: enc, pipeline: mergePipe, width: w, height: h)
            enc.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
            swap(&readColor, &writeColor)
            swap(&readWeight, &writeWeight)
            didAccumulateAny = true
        }
        guard didAccumulateAny else { return nil }

        guard let cmd = queue.makeCommandBuffer(),
              let enc = cmd.makeComputeCommandEncoder() else { return nil }
        enc.setComputePipelineState(normPipe)
        enc.setTexture(readColor, index: 0)
        enc.setTexture(readWeight, index: 1)
        enc.setTexture(outTex, index: 2)
        dispatch(encoder: enc, pipeline: normPipe, width: w, height: h)
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()

        return CIImage(mtlTexture: outTex, options: [.colorSpace: workingColourSpace])
    }

    /// Runs GPU chroma-first Night Sight denoising on `RGBA16Float` textures.
    public func applyChromaDenoiseGPU(_ image: CIImage, strength: Float) -> CIImage? {
        guard strength > 0.01,
              let device,
              let queue = commandQueue,
              let pipe = chromaDenoisePipeline,
              let inTex = makeRGBA16FloatTexture(from: image) else {
            return nil
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: inTex.width, height: inTex.height, mipmapped: false)
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .shared
        guard let outTex = device.makeTexture(descriptor: desc),
              let cmd = queue.makeCommandBuffer(),
              let enc = cmd.makeComputeCommandEncoder() else { return nil }
        var s = strength
        enc.setComputePipelineState(pipe)
        enc.setTexture(inTex, index: 0)
        enc.setTexture(outTex, index: 1)
        enc.setBytes(&s, length: MemoryLayout<Float>.stride, index: 0)
        dispatch(encoder: enc, pipeline: pipe, width: inTex.width, height: inTex.height)
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        return CIImage(mtlTexture: outTex, options: [.colorSpace: workingColourSpace])
    }

    /// Runs GCam-style Action Pan directional motion blur around a foreground person mask.
    public func applyActionPanGPU(_ image: CIImage, personMask: CIImage, strength: Float, angleRadians: Float = 0.0) -> CIImage? {
        guard strength > 0.01,
              let device,
              let queue = commandQueue,
              let pipe = actionPanPipeline,
              let inTex = makeRGBA16FloatTexture(from: image),
              let maskTex = makeRGBA16FloatTexture(from: personMask, extent: image.extent) else {
            return nil
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: inTex.width, height: inTex.height, mipmapped: false)
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .shared
        guard let outTex = device.makeTexture(descriptor: desc),
              let cmd = queue.makeCommandBuffer(),
              let enc = cmd.makeComputeCommandEncoder() else { return nil }
        struct ActionParams {
            var strength: Float
            var angleRad: Float
        }
        var params = ActionParams(strength: strength, angleRad: angleRadians)
        enc.setComputePipelineState(pipe)
        enc.setTexture(inTex, index: 0)
        enc.setTexture(maskTex, index: 1)
        enc.setTexture(outTex, index: 2)
        enc.setBytes(&params, length: MemoryLayout<ActionParams>.stride, index: 0)
        dispatch(encoder: enc, pipeline: pipe, width: inTex.width, height: inTex.height)
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        return CIImage(mtlTexture: outTex, options: [.colorSpace: workingColourSpace])
    }

    /// Measures fast downsampled mean display luminance (0...1) for adaptive Night Sight gain.
    public func measureMeanLuminance(_ image: CIImage) -> Float {
        let ext = image.extent
        let maxEdge = max(ext.width, ext.height)
        guard maxEdge > 0 else { return 0.25 }
        let scale = min(1.0, 128.0 / maxEdge)
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let buf = renderToRGBA8(small) else { return 0.25 }
        let count = buf.width * buf.height
        guard count > 0 else { return 0.25 }
        var sum = 0.0
        let step = max(1, count / 1024)
        var samples = 0
        var idx = 0
        while idx < count {
            let off = idx * 4
            let r = Double(buf.bytes[off]) / 255.0
            let g = Double(buf.bytes[off + 1]) / 255.0
            let b = Double(buf.bytes[off + 2]) / 255.0
            sum += 0.2126 * r + 0.7152 * g + 0.0722 * b
            samples += 1
            idx += step
        }
        return samples > 0 ? Float(sum / Double(samples)) : 0.25
    }

    /// Runs GCam-style adaptive Night Sight brightness boost, shadow lift, and highlight rolloff on GPU.
    public func applyNightSightEnhanceGPU(_ image: CIImage, boostStrength: Float = 1.0) -> CIImage? {
        guard let device,
              let queue = commandQueue,
              let pipe = nightSightPipeline,
              let inTex = makeRGBA16FloatTexture(from: image) else {
            return nil
        }
        let meanLuma = measureMeanLuminance(image)
        let adaptiveGain: Float
        let shadowLift: Float
        if meanLuma < 0.26 {
            let target = min(Float(0.33), max(meanLuma * 2.5, Float(0.15) + meanLuma * 1.1))
            adaptiveGain = min(max((target / max(meanLuma, 0.02)) * boostStrength, 1.25), 4.2)
            shadowLift = min(1.15, 0.55 + (0.26 - meanLuma) * 2.4)
        } else {
            adaptiveGain = 1.08
            shadowLift = 0.28
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: inTex.width, height: inTex.height, mipmapped: false)
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .shared
        guard let outTex = device.makeTexture(descriptor: desc),
              let cmd = queue.makeCommandBuffer(),
              let enc = cmd.makeComputeCommandEncoder() else { return nil }
        struct NightParams {
            var gain: Float
            var shadowLift: Float
            var highlightRoll: Float
            var contrast: Float
        }
        var params = NightParams(gain: adaptiveGain, shadowLift: shadowLift, highlightRoll: 0.82, contrast: 0.24)
        enc.setComputePipelineState(pipe)
        enc.setTexture(inTex, index: 0)
        enc.setTexture(outTex, index: 1)
        enc.setBytes(&params, length: MemoryLayout<NightParams>.stride, index: 0)
        dispatch(encoder: enc, pipeline: pipe, width: inTex.width, height: inTex.height)
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        guard cmd.status == .completed else { return nil }
        return CIImage(mtlTexture: outTex, options: [.colorSpace: workingColourSpace])?
            .transformed(by: CGAffineTransform(translationX: image.extent.minX, y: image.extent.minY))
            .cropped(to: image.extent)
    }

    /// Runs guided premultiplied Portrait Bokeh on GPU so foreground hair/shoulders never halo into background.
    public func applyPremultipliedBokehGPU(_ image: CIImage, personMask: CIImage, radius: Float) -> CIImage? {
        guard radius >= 0.5,
              let device,
              let queue = commandQueue,
              let pipe = portraitBokehPipeline else {
            return nil
        }
        let bounds = image.extent.integral
        let w = Int(bounds.width)
        let h = Int(bounds.height)
        let maskExt = personMask.extent.integral
        guard w > 0, h > 0, maskExt.width > 0, maskExt.height > 0,
              Self.isWithinPixelBudget(width: w, height: h, maximumPixels: OPCameraTuningConfig.MetalProcessing.maximumSkinSmoothingPixels),
              let inTex = makeRGBA16FloatTexture(from: image, extent: bounds) else {
            return nil
        }
        let sx = bounds.width / maskExt.width
        let sy = bounds.height / maskExt.height
        let alignedMask = personMask.transformed(
            by: CGAffineTransform(
                a: sx, b: 0, c: 0, d: sy,
                tx: bounds.minX - maskExt.minX * sx,
                ty: bounds.minY - maskExt.minY * sy
            )
        ).cropped(to: bounds)
        guard let maskTex = makeRGBA16FloatTexture(from: alignedMask, extent: bounds) else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .shared
        guard let outTex = device.makeTexture(descriptor: desc),
              let cmd = queue.makeCommandBuffer(),
              let enc = cmd.makeComputeCommandEncoder() else { return nil }
        struct BokehParams {
            var maxRadius: Float
            var edgeFeather: Float
            var refineStrength: Float
            var reserved: Float
        }
        var params = BokehParams(maxRadius: min(radius, 28.0), edgeFeather: 0.18, refineStrength: 0.78, reserved: 0.0)
        enc.setComputePipelineState(pipe)
        enc.setTexture(inTex, index: 0)
        enc.setTexture(maskTex, index: 1)
        enc.setTexture(outTex, index: 2)
        enc.setBytes(&params, length: MemoryLayout<BokehParams>.stride, index: 0)
        dispatch(encoder: enc, pipeline: pipe, width: w, height: h)
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        guard cmd.status == .completed else { return nil }
        return CIImage(mtlTexture: outTex, options: [.colorSpace: workingColourSpace])?
            .transformed(by: CGAffineTransform(translationX: bounds.minX, y: bounds.minY))
            .cropped(to: bounds)
    }

    private func dispatch(encoder: MTLComputeCommandEncoder, pipeline: MTLComputePipelineState, width: Int, height: Int) {
        let tgW = min(pipeline.threadExecutionWidth, 16)
        let tgH = max(1, min(pipeline.maxTotalThreadsPerThreadgroup / tgW, 16))
        encoder.dispatchThreads(
            MTLSize(width: width, height: height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: tgW, height: tgH, depth: 1)
        )
    }
}
