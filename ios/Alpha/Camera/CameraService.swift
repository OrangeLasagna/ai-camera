import AVFoundation
import UIKit

/// Owns the capture session: live frames for preview/vision, full-quality photos, zoom and Camera Control.
final class CameraService: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCapturePhotoCaptureDelegate, AVCaptureSessionControlsDelegate {
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "alpha.session")
    private let videoQueue = DispatchQueue(label: "alpha.video", qos: .userInitiated)
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private var input: AVCaptureDeviceInput?
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private let lock = NSLock()
    private var handlers: [Int64: (Result<Shot, Error>) -> Void] = [:]

    private(set) var device: AVCaptureDevice?
    private(set) var position: AVCaptureDevice.Position = .back
    /// videoZoomFactor that the UI calls "1×" (2 on virtual devices that start at the ultra-wide).
    private(set) var zoomBase: CGFloat = 1
    private(set) var photoDimensions: [CMVideoDimensions] = []

    /// Called on the video queue for every frame (portrait, mirrored for the front camera).
    var onFrame: ((CVPixelBuffer) -> Void)?
    /// Called on the main queue when the Camera Control zoom slider moves (display zoom).
    var onSystemZoom: ((CGFloat) -> Void)?
    /// Called on the main queue the moment the shutter fires.
    var onShutter: (() -> Void)?
    /// Called on the main queue when "auto flash would fire" changes.
    var onFlashScene: ((Bool) -> Void)?
    private var flashObservation: NSKeyValueObservation?

    struct Shot { var data: Data; var flashFired: Bool }

    enum CameraError: Error { case noData }

    // MARK: lifecycle

    func start(position: AVCaptureDevice.Position, completion: @escaping (Bool) -> Void) {
        sessionQueue.async {
            let ok = self.configure(position: position)
            if ok && !self.session.isRunning { self.session.startRunning() }
            DispatchQueue.main.async { completion(ok) }
        }
    }

    func stop() {
        sessionQueue.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    func resume() {
        sessionQueue.async { if !self.session.isRunning && self.device != nil { self.session.startRunning() } }
    }

    private func pickDevice(_ pos: AVCaptureDevice.Position) -> AVCaptureDevice? {
        let types: [AVCaptureDevice.DeviceType] = pos == .back
            ? [.builtInTripleCamera, .builtInDualWideCamera, .builtInWideAngleCamera]
            : [.builtInTrueDepthCamera, .builtInWideAngleCamera]
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: pos).devices
        for t in types { if let d = found.first(where: { $0.deviceType == t }) { return d } }
        return found.first
    }

    private func configure(position: AVCaptureDevice.Position) -> Bool {
        guard let dev = pickDevice(position), let newInput = try? AVCaptureDeviceInput(device: dev) else { return false }
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        for c in session.controls { session.removeControl(c) }
        if let old = input { session.removeInput(old) }
        if session.canSetSessionPreset(.photo) { session.sessionPreset = .photo }
        guard session.canAddInput(newInput) else { return false }
        session.addInput(newInput)
        input = newInput
        device = dev
        self.position = position

        if !session.outputs.contains(photoOutput), session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
        if !session.outputs.contains(videoOutput), session.canAddOutput(videoOutput) {
            videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
            session.addOutput(videoOutput)
        }

        chooseFormat(dev)

        if dev.isVirtualDevice,
           dev.constituentDevices.contains(where: { $0.deviceType == .builtInUltraWideCamera }),
           let first = dev.virtualDeviceSwitchOverVideoZoomFactors.first {
            zoomBase = CGFloat(truncating: first)
        } else {
            zoomBase = 1
        }

        if (try? dev.lockForConfiguration()) != nil {
            dev.videoZoomFactor = max(dev.minAvailableVideoZoomFactor, min(zoomBase, dev.maxAvailableVideoZoomFactor))
            if dev.isFocusModeSupported(.continuousAutoFocus) { dev.focusMode = .continuousAutoFocus }
            if dev.isExposureModeSupported(.continuousAutoExposure) { dev.exposureMode = .continuousAutoExposure }
            if dev.isSmoothAutoFocusSupported { dev.isSmoothAutoFocusEnabled = true }
            if dev.isLowLightBoostSupported { dev.automaticallyEnablesLowLightBoostWhenAvailable = true }
            dev.unlockForConfiguration()
        }

        photoOutput.maxPhotoQualityPrioritization = .quality
        applyPhotoSize()
        let monitor = AVCapturePhotoSettings()
        if photoOutput.supportedFlashModes.contains(.auto) { monitor.flashMode = .auto }
        photoOutput.photoSettingsForSceneMonitoring = monitor
        if flashObservation == nil {
            flashObservation = photoOutput.observe(\.isFlashScene, options: [.initial, .new]) { [weak self] out, _ in
                let v = out.isFlashScene
                DispatchQueue.main.async { self?.onFlashScene?(v) }
            }
        }

        if let c = videoOutput.connection(with: .video) {
            if c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
            if c.isVideoMirroringSupported {
                c.automaticallyAdjustsVideoMirroring = false
                c.isVideoMirrored = position == .front
            }
        }
        rotationCoordinator = AVCaptureDevice.RotationCoordinator(device: dev, previewLayer: nil)

        if session.supportsControls {
            session.setControlsDelegate(self, queue: sessionQueue)
            let base = zoomBase
            let zoom = AVCaptureSystemZoomSlider(device: dev) { [weak self] factor in
                self?.onSystemZoom?(factor / base)
            }
            if session.canAddControl(zoom) { session.addControl(zoom) }
            let ev = AVCaptureSystemExposureBiasSlider(device: dev)
            if session.canAddControl(ev) { session.addControl(ev) }
        }
        return true
    }

    /// 4:3 format around 1920×1440 for smooth video, with the biggest photo size the sensor offers.
    private func chooseFormat(_ dev: AVCaptureDevice) {
        var best: AVCaptureDevice.Format?
        var bestScore = -1.0
        for f in dev.formats {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            guard d.width * 3 == d.height * 4, d.width >= 1280, d.width <= 2016 else { continue }
            let maxPhoto = f.supportedMaxPhotoDimensions.map { Double($0.width) * Double($0.height) }.max() ?? 0
            var score = maxPhoto
            if CMFormatDescriptionGetMediaSubType(f.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange { score += 2 }
            if d.width == 1920 { score += 1 }
            if score > bestScore { best = f; bestScore = score }
        }
        if let f = best, (try? dev.lockForConfiguration()) != nil {
            dev.activeFormat = f
            dev.unlockForConfiguration()
        }
        photoDimensions = dev.activeFormat.supportedMaxPhotoDimensions
    }

    /// Picks the largest supported photo size at or below the chosen megapixels.
    func applyPhotoSize() {
        let target = Double(AppSettings.photoMP) * 1_050_000
        let dims = photoDimensions.sorted { Double($0.width) * Double($0.height) < Double($1.width) * Double($1.height) }
        guard let smallest = dims.first else { return }
        let pick = dims.last(where: { Double($0.width) * Double($0.height) <= target }) ?? smallest
        photoOutput.maxPhotoDimensions = pick
    }

    func setPhotoSize() { sessionQueue.async { self.applyPhotoSize() } }

    var photoSizeLabel: String {
        let d = photoOutput.maxPhotoDimensions
        return d.width > 0 ? "\(d.width) × \(d.height)" : "—"
    }

    // MARK: zoom

    var displayZoom: CGFloat { (device?.videoZoomFactor ?? zoomBase) / zoomBase }
    var minDisplayZoom: CGFloat { (device?.minAvailableVideoZoomFactor ?? zoomBase) / zoomBase }
    var maxDisplayZoom: CGFloat { min((device?.maxAvailableVideoZoomFactor ?? zoomBase) / zoomBase, 15) }

    /// Long-side field of view (degrees) at the current zoom.
    var longSideFOV: Double {
        guard let d = device else { return 70 }
        let fov0 = Double(d.activeFormat.videoFieldOfView) * .pi / 180
        return 2 * atan(tan(fov0 / 2) / Double(d.videoZoomFactor)) * 180 / .pi
    }

    func setZoom(_ display: CGFloat, ramp: Bool, rate: Float = 8) {
        sessionQueue.async {
            guard let d = self.device, (try? d.lockForConfiguration()) != nil else { return }
            let f = max(d.minAvailableVideoZoomFactor, min(display * self.zoomBase, min(d.maxAvailableVideoZoomFactor, self.zoomBase * 15)))
            if ramp { d.ramp(toVideoZoomFactor: f, withRate: rate) } else { d.cancelVideoZoomRamp(); d.videoZoomFactor = f }
            d.unlockForConfiguration()
        }
    }

    /// Creative exposure on top of auto-exposure (EV), as Alpha's plan decides. 0 resets.
    func setExposureBias(_ ev: Float) {
        sessionQueue.async {
            guard let d = self.device, (try? d.lockForConfiguration()) != nil else { return }
            let v = max(d.minExposureTargetBias, min(d.maxExposureTargetBias, ev))
            d.setExposureTargetBias(v, completionHandler: nil)
            d.unlockForConfiguration()
        }
    }

    /// Focus and expose for a point in the portrait preview (0...1, origin top-left), like tapping
    /// on the subject. nil returns to the centre.
    func setPointOfInterest(_ p: CGPoint?, mirrored: Bool) {
        sessionQueue.async {
            guard let d = self.device, (try? d.lockForConfiguration()) != nil else { return }
            let q = p ?? CGPoint(x: 0.5, y: 0.5)
            // Sensor coordinates are landscape: x runs down the portrait screen, y runs right-to-left.
            let dp = CGPoint(x: min(1, max(0, q.y)), y: min(1, max(0, mirrored ? q.x : 1 - q.x)))
            if d.isFocusPointOfInterestSupported && d.isFocusModeSupported(.continuousAutoFocus) {
                d.focusPointOfInterest = dp
                d.focusMode = .continuousAutoFocus
            }
            if d.isExposurePointOfInterestSupported && d.isExposureModeSupported(.continuousAutoExposure) {
                d.exposurePointOfInterest = dp
                d.exposureMode = .continuousAutoExposure
            }
            d.unlockForConfiguration()
        }
    }

    /// Current exposure, used to tell how dark the scene is.
    var exposure: (iso: Double, maxISO: Double, seconds: Double) {
        guard let d = device else { return (0, 1, 0) }
        return (Double(d.iso), Double(d.activeFormat.maxISO), CMTimeGetSeconds(d.exposureDuration))
    }

    var hasFlash: Bool { !photoOutput.supportedFlashModes.isEmpty && photoOutput.supportedFlashModes != [.off] }

    // MARK: photo

    func capture(flash: AVCaptureDevice.FlashMode, completion: @escaping (Result<Shot, Error>) -> Void) {
        sessionQueue.async {
            let settings: AVCapturePhotoSettings
            if self.photoOutput.availablePhotoCodecTypes.contains(.hevc) {
                settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
            } else {
                settings = AVCapturePhotoSettings()
            }
            settings.maxPhotoDimensions = self.photoOutput.maxPhotoDimensions
            settings.photoQualityPrioritization = .quality
            settings.flashMode = self.photoOutput.supportedFlashModes.contains(flash) ? flash : .off
            if let c = self.photoOutput.connection(with: .video) {
                let angle = self.rotationCoordinator?.videoRotationAngleForHorizonLevelCapture ?? 90
                if c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
                if c.isVideoMirroringSupported {
                    c.automaticallyAdjustsVideoMirroring = false
                    c.isVideoMirrored = false
                }
            }
            self.lock.lock()
            self.handlers[settings.uniqueID] = completion
            self.lock.unlock()
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, willCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
        DispatchQueue.main.async { self.onShutter?() }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        lock.lock()
        let handler = handlers.removeValue(forKey: photo.resolvedSettings.uniqueID)
        lock.unlock()
        let result: Result<Shot, Error>
        if let e = error { result = .failure(e) }
        else if let d = photo.fileDataRepresentation() { result = .success(Shot(data: d, flashFired: photo.resolvedSettings.isFlashEnabled)) }
        else { result = .failure(CameraError.noData) }
        DispatchQueue.main.async { handler?(result) }
    }

    // MARK: frames

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        onFrame?(pb)
    }

    // MARK: Camera Control delegate

    func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {}
    func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {}
    func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {}
    func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {}
}
