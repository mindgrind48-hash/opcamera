import SwiftUI
import AVFoundation

/// Zero-GPU-overhead native hardware viewfinder backed by `AVCaptureVideoPreviewLayer`.
/// Used automatically whenever no live filter/beauty/overlay shader is active so the phone
/// stays ice-cold at 60 fps just like Apple's stock Camera app.
public struct IGHardwarePreviewView: UIViewRepresentable {
    public let camera: AGCameraEngine
    public let fitMode: IGPreviewFitMode

    public init(camera: AGCameraEngine, fitMode: IGPreviewFitMode = .fit) {
        self.camera = camera
        self.fitMode = fitMode
    }

    public func makeUIView(context: Context) -> PreviewContainerView {
        let view = PreviewContainerView()
        view.backgroundColor = .black
        view.previewLayer.session = camera.session
        view.previewLayer.videoGravity = (fitMode == .fit) ? .resizeAspect : .resizeAspectFill
        camera.attachedPreviewLayer = view.previewLayer
        return view
    }

    public func updateUIView(_ uiView: PreviewContainerView, context: Context) {
        uiView.previewLayer.videoGravity = (fitMode == .fit) ? .resizeAspect : .resizeAspectFill
        if camera.attachedPreviewLayer !== uiView.previewLayer {
            camera.attachedPreviewLayer = uiView.previewLayer
        }
    }

    public static func dismantleUIView(_ uiView: PreviewContainerView, coordinator: ()) {
        // Keep session intact; preview simply detaches cleanly.
    }

    public final class PreviewContainerView: UIView {
        public override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        public var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}
