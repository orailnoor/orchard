import AVFoundation
import SwiftUI
import Vision

/// Live camera preview that reports QR codes (built-in, external or
/// Continuity Camera).
struct QRScannerView: NSViewRepresentable {
    var onCode: (String) -> Void

    func makeNSView(context: Context) -> ScannerNSView {
        let v = ScannerNSView()
        v.onCode = onCode
        v.start()
        return v
    }

    func updateNSView(_ v: ScannerNSView, context: Context) { v.onCode = onCode }

    static func dismantleNSView(_ v: ScannerNSView, coordinator: ()) { v.stop() }
}

final class ScannerNSView: NSView, AVCaptureVideoDataOutputSampleBufferDelegate {
    var onCode: ((String) -> Void)?
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "orchard.scanner")
    private let preview = AVCaptureVideoPreviewLayer()
    private let message = NSTextField(labelWithString: "")
    private var lastCode: String?
    private var lastTime = Date.distantPast
    private var frameCount = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        preview.session = session
        preview.videoGravity = .resizeAspectFill
        layer?.addSublayer(preview)
        message.textColor = .white
        message.alignment = .center
        message.font = .systemFont(ofSize: 13, weight: .medium)
        addSubview(message)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        preview.frame = bounds
        // Mirror like a selfie camera so moving the phone feels natural.
        if let c = preview.connection, c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = true
        }
        message.frame = NSRect(x: 20, y: bounds.midY - 10, width: bounds.width - 40, height: 20)
    }

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: configure()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async { ok ? self.configure() : self.show("Camera access is off. Turn it on in System Settings › Privacy & Security › Camera.") }
            }
        default:
            show("Camera access is off. Turn it on in System Settings › Privacy & Security › Camera.")
        }
    }

    func stop() {
        queue.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    private func show(_ text: String) {
        message.stringValue = text
        message.isHidden = false
    }

    private func configure() {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video, position: .unspecified)
        guard let device = discovery.devices.first(where: { $0.deviceType == .builtInWideAngleCamera }) ?? discovery.devices.first,
              let input = try? AVCaptureDeviceInput(device: device) else {
            show("No camera found. Use Nearby or Address instead.")
            return
        }
        message.isHidden = true
        session.beginConfiguration()
        session.sessionPreset = .high
        if session.canAddInput(input) { session.addInput(input) }
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
        queue.async { self.session.startRunning() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        frameCount += 1
        guard frameCount % 4 == 0, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try? VNImageRequestHandler(cvPixelBuffer: pixels, options: [:]).perform([request])
        guard let code = request.results?.first?.payloadStringValue else { return }
        DispatchQueue.main.async {
            // The same code stays in view for a while: report it once.
            if code == self.lastCode, Date().timeIntervalSince(self.lastTime) < 4 { return }
            self.lastCode = code
            self.lastTime = Date()
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            self.onCode?(code)
        }
    }
}
