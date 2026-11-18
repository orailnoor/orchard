import AVFoundation
import SwiftUI

/// Full-screen camera that reads the QR code on the Mac.
struct PairScannerSheet: View {
    @EnvironmentObject var worker: WorkerModel
    @Environment(\.dismiss) private var dismiss
    @State private var state: Phase = .scanning

    enum Phase: Equatable { case scanning, pairing(String), done(String), failed(String) }

    var body: some View {
        NavigationStack {
            ZStack {
                QRCameraView { text in
                    guard state == .scanning || isFailed else { return }
                    guard let code = PairCode(string: text) else {
                        state = .failed("That isn't an Orchard code. On your Mac, open Orchard › Add Device.")
                        return
                    }
                    state = .pairing(code.macName)
                    Task {
                        if let err = await worker.pair(with: code) {
                            state = .failed(err)
                        } else {
                            state = .done(code.macName)
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                            try? await Task.sleep(for: .seconds(1.4))
                            dismiss()
                        }
                    }
                }
                .ignoresSafeArea()

                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(.white.opacity(0.95), lineWidth: 4)
                    .frame(width: 250, height: 250)
                    .shadow(color: .black.opacity(0.4), radius: 10)

                VStack {
                    Spacer()
                    status
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .padding(24)
                }
            }
            .navigationTitle("Scan Mac's Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private var isFailed: Bool { if case .failed = state { return true }; return false }

    @ViewBuilder private var status: some View {
        switch state {
        case .scanning:
            Label("On your Mac: Orchard › Add Device", systemImage: "laptopcomputer")
        case .pairing(let mac):
            HStack(spacing: 10) { ProgressView(); Text("Connecting to \(mac)…") }
        case .done(let mac):
            Label("Connected to \(mac)", systemImage: "checkmark.circle.fill").foregroundStyle(Color.orchard)
        case .failed(let e):
            Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }
}

struct QRCameraView: UIViewControllerRepresentable {
    var onCode: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerController {
        let c = ScannerController()
        c.onCode = onCode
        return c
    }

    func updateUIViewController(_ c: ScannerController, context: Context) { c.onCode = onCode }
}

final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    private let session = AVCaptureSession()
    private var preview: AVCaptureVideoPreviewLayer?
    private var last: (String, Date)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        AVCaptureDevice.requestAccess(for: .video) { ok in
            DispatchQueue.main.async { ok ? self.configure() : self.showDenied() }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        DispatchQueue.global(qos: .userInitiated).async { self.session.stopRunning() }
    }

    private func configure() {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        preview = layer
        DispatchQueue.global(qos: .userInitiated).async { self.session.startRunning() }
    }

    private func showDenied() {
        let label = UILabel()
        label.text = "Camera access is off. Turn it on in Settings › Orchard."
        label.textColor = .white
        label.numberOfLines = 0
        label.textAlignment = .center
        label.frame = view.bounds.insetBy(dx: 30, dy: 0)
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(label)
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard let text = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
        if let last, last.0 == text, Date().timeIntervalSince(last.1) < 3 { return }
        last = (text, Date())
        onCode?(text)
    }
}
