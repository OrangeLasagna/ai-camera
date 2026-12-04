import SwiftUI
import AVFoundation
import MetalKit
import CoreImage

/// Native, zero-lag camera preview.
final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

    func fixRotation(mirrored: Bool) {
        guard let c = previewLayer.connection else { return }
        if c.isVideoRotationAngleSupported(90), c.videoRotationAngle != 90 { c.videoRotationAngle = 90 }
        if c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = mirrored
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        fixRotation(mirrored: previewLayer.connection?.isVideoMirrored ?? false)
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let token: Int
    let mirrored: Bool

    func makeUIView(context: Context) -> PreviewUIView {
        let v = PreviewUIView()
        v.backgroundColor = .black
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspectFill
        return v
    }

    func updateUIView(_ v: PreviewUIView, context: Context) {
        _ = token
        v.fixRotation(mirrored: mirrored)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { v.fixRotation(mirrored: mirrored) }
    }
}

/// Draws filtered camera frames with Core Image on the GPU.
final class FilterMTKView: MTKView {
    private let queue: MTLCommandQueue?
    private let lock = NSLock()
    private var pending: CIImage?
    private var scheduled = false

    init() {
        let dev = FilterRenderer.shared.device ?? MTLCreateSystemDefaultDevice()
        queue = dev?.makeCommandQueue()
        super.init(frame: .zero, device: dev)
        framebufferOnly = false
        isPaused = true
        enableSetNeedsDisplay = false
        colorPixelFormat = .bgra8Unorm
        backgroundColor = .clear
        isOpaque = false
        autoResizeDrawable = true
    }

    required init(coder: NSCoder) { fatalError("not used") }

    /// Thread-safe: called from the video queue.
    func enqueue(_ image: CIImage) {
        lock.lock()
        pending = image
        let needs = !scheduled
        scheduled = true
        lock.unlock()
        if needs { DispatchQueue.main.async { self.draw() } }
    }

    override func draw(_ rect: CGRect) {
        lock.lock()
        let img = pending
        scheduled = false
        lock.unlock()
        guard let image = img, let drawable = currentDrawable, let cb = queue?.makeCommandBuffer() else { return }
        let size = drawableSize
        let ext = image.extent
        guard ext.width > 0, size.width > 0 else { return }
        let s = max(size.width / ext.width, size.height / ext.height)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: s, y: s))
        let dx = (size.width - scaled.extent.width) / 2 - scaled.extent.minX
        let dy = (size.height - scaled.extent.height) / 2 - scaled.extent.minY
        let placed = scaled.transformed(by: CGAffineTransform(translationX: dx, y: dy))
        let bounds = CGRect(origin: .zero, size: size)
        FilterRenderer.shared.context.render(placed, to: drawable.texture, commandBuffer: cb, bounds: bounds,
                                             colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
        cb.present(drawable)
        cb.commit()
    }
}

struct FilterPreview: UIViewRepresentable {
    let model: AppModel

    func makeUIView(context: Context) -> FilterMTKView {
        let v = FilterMTKView()
        model.filterView = v
        return v
    }

    func updateUIView(_ v: FilterMTKView, context: Context) {
        if model.filterView !== v { model.filterView = v }
    }

    static func dismantleUIView(_ v: FilterMTKView, coordinator: ()) {}
}
