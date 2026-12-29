import AVFoundation
import SwiftUI
import UIKit

struct QRScannerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onCodeScanned: (URL) -> Void
    @State private var errorMessage: String?
    @State private var invalidHint: String?
    @State private var lastInvalidHintAt: Date = .distantPast
    @State private var torchOn: Bool = false

    var body: some View {
        NavigationStack {
            ZStack {
                if let errorMessage = errorMessage {
                    VStack(spacing: 16) {
                        Image(systemName: "camera.metering.unknown")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text(errorMessage)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal)
                    }
                } else {
                    QRCameraPreview(
                        torchOn: torchOn,
                        onDetect: { code in
                            if let url = URL(string: code), url.scheme?.lowercased() == "colabdeck" {
                                let generator = UINotificationFeedbackGenerator()
                                generator.notificationOccurred(.success)
                                onCodeScanned(url)
                                dismiss()
                                return true
                            }
                            let now = Date()
                            if now.timeIntervalSince(lastInvalidHintAt) >= 1.0 {
                                lastInvalidHintAt = now
                                invalidHint = "هذا الرمز ليس رمز ربط ColabDeck — استمر بالمسح."
                            }
                            return false
                        },
                        onError: { err in
                            errorMessage = err
                        }
                    )
                    .ignoresSafeArea()

                    VStack {
                        Spacer()
                        RoundedRectangle(cornerRadius: 20)
                            .stroke(Color.cyan, lineWidth: 3)
                            .frame(width: 240, height: 240)
                        Text(invalidHint ?? "وجّه الكاميرا نحو رمز QR الظاهر في النوتبوك")
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(.top, 18)

                        if AVCaptureDevice.default(for: .video)?.hasTorch == true {
                            Button {
                                torchOn.toggle()
                            } label: {
                                Label(torchOn ? "إطفاء الفلاش" : "تشغيل الفلاش", systemImage: torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 8)
                                    .background(.ultraThinMaterial, in: Capsule())
                            }
                            .padding(.top, 14)
                        }

                        Spacer()
                    }
                }
            }
            .navigationTitle("مسح رمز الربط")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إلغاء") { dismiss() }
                }
            }
        }
    }
}

private struct QRCameraPreview: UIViewControllerRepresentable {
    let torchOn: Bool
    let onDetect: (String) -> Bool
    let onError: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerViewController {
        let vc = ScannerViewController()
        vc.onDetect = onDetect
        vc.onError = onError
        return vc
    }

    func updateUIViewController(_ uiViewController: ScannerViewController, context: Context) {
        uiViewController.setTorch(enabled: torchOn)
    }
}

private final class ScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onDetect: ((String) -> Bool)?
    var onError: ((String) -> Void)?

    private let captureSession = AVCaptureSession()
    private var captureDevice: AVCaptureDevice?
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var didFinish = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        checkPermissionAndSetup()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
        updatePreviewRotation()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        setTorch(enabled: false)
        if captureSession.isRunning {
            DispatchQueue.global(qos: .userInitiated).async {
                self.captureSession.stopRunning()
            }
        }
    }

    func setTorch(enabled: Bool) {
        guard let device = captureDevice, device.hasTorch else { return }
        do {
            try device.lockForConfiguration()
            device.torchMode = enabled ? .on : .off
            device.unlockForConfiguration()
        } catch {
            // Ignore torch errors on unsupported hardware states.
        }
    }

    private func updatePreviewRotation() {
        guard let connection = previewLayer?.connection else { return }
        let orientation = view.window?.windowScene?.interfaceOrientation ?? .portrait
        let angle: CGFloat
        switch orientation {
        case .landscapeLeft: angle = 180
        case .landscapeRight: angle = 0
        case .portraitUpsideDown: angle = 270
        default: angle = 90
        }
        if connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
    }

    private func checkPermissionAndSetup() {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            setupCamera()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    if granted {
                        self.setupCamera()
                    } else {
                        self.onError?("تم رفض إذن الكاميرا. يمكنك إدخال الرابط والرمز يدوياً.")
                    }
                }
            }
        default:
            onError?("تم رفض إذن الكاميرا. فعّل الكاميرا من إعدادات الآيفون أو الصق الرابط يدوياً.")
        }
    }

    private func setupCamera() {
        guard let device = AVCaptureDevice.default(for: .video) else {
            onError?("الكاميرا غير متوفرة على هذا الجهاز. يمكنك استخدام الإدخال اليدوي للرابط والرمز.")
            return
        }
        captureDevice = device
        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard captureSession.canAddInput(input) else {
                onError?("تعذر تشغيل مدخل الكاميرا.")
                return
            }
            captureSession.addInput(input)

            let output = AVCaptureMetadataOutput()
            guard captureSession.canAddOutput(output) else {
                onError?("تعذر قراءة رموز QR.")
                return
            }
            captureSession.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
            output.metadataObjectTypes = [.qr]

            let layer = AVCaptureVideoPreviewLayer(session: captureSession)
            layer.videoGravity = .resizeAspectFill
            layer.frame = view.bounds
            view.layer.addSublayer(layer)
            previewLayer = layer
            updatePreviewRotation()

            DispatchQueue.global(qos: .userInitiated).async {
                self.captureSession.startRunning()
            }
        } catch {
            onError?("تعذر تهيئة الكاميرا: \(error.localizedDescription)")
        }
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard !didFinish,
              let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = obj.stringValue else {
            return
        }
        if onDetect?(value) == true {
            didFinish = true
            DispatchQueue.global(qos: .userInitiated).async {
                self.captureSession.stopRunning()
            }
        }
    }
}
