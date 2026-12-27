import SwiftUI
import MetalKit
import CoreImage

/// High-frequency live Metal viewfinder wrapping `MTKView` and rendering `CIImage` via `AGMetalRenderer`.
/// Implements Focus Peaking, Zebra Stripes, and Highlight/Shadow Clipping overlays using our Metal
/// `agFocusPeakingAndZebra` compute kernel encoded into a single non-blocking `MTLCommandBuffer`.
public struct AGMetalView: UIViewRepresentable {
    public let image: CIImage?
    public let renderer: AGMetalRenderer
    public let aspectRatio: AGAspectRatio?
    public let fitMode: IGPreviewFitMode
    public let showZebra: Bool
    public let zebraThreshold: Double
    public let showClipping: Bool
    public let showPeaking: Bool

    public init(
        image: CIImage?,
        renderer: AGMetalRenderer,
        aspectRatio: AGAspectRatio? = nil,
        fitMode: IGPreviewFitMode = .fit,
        showZebra: Bool = false,
        zebraThreshold: Double = 0.92,
        showClipping: Bool = false,
        showPeaking: Bool = false
    ) {
        self.image = image
        self.renderer = renderer
        self.aspectRatio = aspectRatio
        self.fitMode = fitMode
        self.showZebra = showZebra
        self.zebraThreshold = zebraThreshold
        self.showClipping = showClipping
        self.showPeaking = showPeaking
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(renderer: renderer)
    }

    public func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.device = renderer.device
        view.framebufferOnly = false
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0.035, green: 0.035, blue: 0.043, alpha: 1.0)
        view.enableSetNeedsDisplay = true
        view.isPaused = true
        view.delegate = context.coordinator
        view.contentMode = .scaleAspectFill
        return view
    }

    public func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.currentImage = image
        context.coordinator.aspectRatio = aspectRatio
        context.coordinator.fitMode = fitMode
        context.coordinator.showZebra = showZebra
        context.coordinator.zebraThreshold = zebraThreshold
        context.coordinator.showClipping = showClipping
        context.coordinator.showPeaking = showPeaking
        uiView.setNeedsDisplay()
    }

    public final class Coordinator: NSObject, MTKViewDelegate {
        let renderer: AGMetalRenderer
        var currentImage: CIImage?
        var aspectRatio: AGAspectRatio?
        var fitMode: IGPreviewFitMode = .fit
        var showZebra = false
        var zebraThreshold: Double = 0.92
        var showClipping = false
        var showPeaking = false
        private var overlayOutTex: MTLTexture?
        private var overlayPhase: Float = 0

        init(renderer: AGMetalRenderer) {
            self.renderer = renderer
        }

        public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        public func draw(in view: MTKView) {
            guard var image = currentImage,
                  let drawable = view.currentDrawable,
                  let queue = renderer.commandQueue,
                  let commandBuffer = queue.makeCommandBuffer() else {
                return
            }

            let drawableSize = view.drawableSize
            var imgExtent = image.extent
            guard imgExtent.width > 0, imgExtent.height > 0 else { return }

            // Crop preview to selected aspect ratio so viewfinder matches final saved photo
            if let aspectRatio {
                let crop = AGMath.aspectCropRect(for: imgExtent.size, aspectRatio: aspectRatio.ratio)
                    .offsetBy(dx: imgExtent.origin.x, dy: imgExtent.origin.y)
                image = image.cropped(to: crop)
                imgExtent = image.extent
            }

            let scaleX = drawableSize.width / imgExtent.width
            let scaleY = drawableSize.height / imgExtent.height
            let scale = (fitMode == .fit) ? min(scaleX, scaleY) : max(scaleX, scaleY)
            let scaled = image.transformed(by: CGAffineTransform(translationX: -imgExtent.origin.x, y: -imgExtent.origin.y)
                .concatenating(CGAffineTransform(scaleX: scale, y: scale)))
            let ox = (scaled.extent.width - drawableSize.width) * 0.5
            let oy = (scaled.extent.height - drawableSize.height) * 0.5
            let targetRect = CGRect(x: ox, y: oy, width: drawableSize.width, height: drawableSize.height)

            let background = CIImage(color: CIColor(red: 0.035, green: 0.035, blue: 0.043, alpha: 1.0))
                .cropped(to: targetRect)
            let composited = scaled.composited(over: background)

            let needsOverlayKernel = (showPeaking || showZebra || showClipping)
            renderer.ciContext.render(
                composited,
                to: drawable.texture,
                commandBuffer: commandBuffer,
                bounds: targetRect,
                colorSpace: renderer.colourSpace
            )

            // Round-3 Bug #5 fix: encode render + blit + Metal overlay kernel + present into ONE
            // non-blocking MTLCommandBuffer — zero synchronous `waitUntilCompleted()` preview stalls!
            if needsOverlayKernel, let dev = renderer.device {
                let w = drawable.texture.width
                let h = drawable.texture.height
                if overlayOutTex == nil || overlayOutTex?.width != w || overlayOutTex?.height != h {
                    let desc = MTLTextureDescriptor.texture2DDescriptor(
                        pixelFormat: drawable.texture.pixelFormat,
                        width: w,
                        height: h,
                        mipmapped: false
                    )
                    desc.usage = [.shaderRead, .shaderWrite, .renderTarget]
                    overlayOutTex = dev.makeTexture(descriptor: desc)
                }
                if let tempTex = overlayOutTex,
                   let blit = commandBuffer.makeBlitCommandEncoder() {
                    blit.copy(from: drawable.texture, to: tempTex)
                    blit.endEncoding()

                    var ov = AGOverlaySettings()
                    ov.showFocusPeaking = showPeaking
                    ov.showZebra = showZebra
                    ov.zebraThreshold = zebraThreshold
                    ov.showClippingWarnings = showClipping
                    overlayPhase += 0.25
                    _ = renderer.encodeOverlayKernels(
                        into: commandBuffer,
                        input: tempTex,
                        output: drawable.texture,
                        settings: ov,
                        phase: overlayPhase
                    )
                }
            }

            commandBuffer.present(drawable)
            commandBuffer.commit()
        }
    }
}
