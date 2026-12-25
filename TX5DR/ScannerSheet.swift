import AVFoundation
import SwiftUI

/// Scans the QR code of a station's share link.
struct ScannerSheet: View {
    let onScan: (String) -> Void

    private enum Access { case pending, ready, denied, unavailable }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var access = Access.pending
    @State private var isInterrupted = false

    var body: some View {
        NavigationStack {
            Group {
                switch access {
                case .pending: ProgressView()
                case .ready:
                    CameraView(onScan: onScan, isInterrupted: $isInterrupted)
                        .ignoresSafeArea(edges: .bottom)
                        .overlay {
                            if isInterrupted {
                                ContentUnavailableView("The camera is paused", systemImage: "camera.fill",
                                                       description: Text("Make TX-5DR fill the screen to scan, or enter the address by hand."))
                                    .background(.background)
                            }
                        }
                case .denied:
                    ContentUnavailableView {
                        Label("Camera access is off", systemImage: "camera.fill")
                    } description: {
                        Text("Allow TX-5DR to use the camera in Settings, or enter the address by hand.")
                    } actions: {
                        Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
                    }
                case .unavailable:
                    ContentUnavailableView("No camera available", systemImage: "camera.fill",
                                           description: Text("Enter the address or paste the share link instead."))
                }
            }
            .navigationTitle("Scan QR code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .task {
            guard AVCaptureDevice.default(for: .video) != nil else { access = .unavailable; return }
            access = await AVCaptureDevice.requestAccess(for: .video) ? .ready : .denied
        }
    }
}

private struct CameraView: UIViewControllerRepresentable {
    let onScan: (String) -> Void
    @Binding var isInterrupted: Bool
    func makeUIViewController(context: Context) -> CameraController {
        CameraController(onScan: onScan) { isInterrupted = !$0 }
    }
    func updateUIViewController(_ controller: CameraController, context: Context) {}
}

private final class CameraController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    private let onScan: (String) -> Void
    private let onAvailabilityChange: (Bool) -> Void
    private var availabilityObservers: [NSObjectProtocol] = []
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "tx5dr.camera")
    private lazy var preview = AVCaptureVideoPreviewLayer(session: session)
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    private var finished = false

    init(onScan: @escaping (String) -> Void, onAvailabilityChange: @escaping (Bool) -> Void) {
        self.onScan = onScan
        self.onAvailabilityChange = onAvailabilityChange
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        preview.videoGravity = .resizeAspectFill
        view.layer.addSublayer(preview)
        let output = AVCaptureMetadataOutput()
        guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera),
              session.canAddInput(input), session.canAddOutput(output) else { return }
        session.beginConfiguration()
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        followRotation(of: camera)
        // iPadOS takes the camera away while other apps are visible next to this one.
        availabilityObservers = [(AVCaptureSession.wasInterruptedNotification, false), (AVCaptureSession.interruptionEndedNotification, true)].map { name, isAvailable in
            NotificationCenter.default.addObserver(forName: name, object: session, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onAvailabilityChange(isAvailable) }
            }
        }
    }

    deinit { availabilityObservers.forEach(NotificationCenter.default.removeObserver) }

    /// Keeps the picture upright however the device is held. The camera itself always delivers the same orientation.
    private func followRotation(of camera: AVCaptureDevice) {
        let coordinator = AVCaptureDevice.RotationCoordinator(device: camera, previewLayer: preview)
        rotation = coordinator
        // Delivered on the main queue.
        rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.applyRotation() }
        }
    }

    private func applyRotation() {
        guard let angle = rotation?.videoRotationAngleForHorizonLevelPreview, let connection = preview.connection,
              connection.isVideoRotationAngleSupported(angle) else { return }
        connection.videoRotationAngle = angle
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview.frame = view.bounds
        // The angle is only known once the preview is on screen.
        applyRotation()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        applyRotation()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        queue.async { [session] in session.startRunning() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        queue.async { [session] in session.stopRunning() }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !finished, let text = objects.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first else { return }
        finished = true
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        onScan(text)
    }
}
