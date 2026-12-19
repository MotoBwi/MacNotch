@preconcurrency import AVFoundation
import AppKit
import SwiftUI

/// Manages the on-demand webcam mirror preview inside the notch.
@MainActor
final class CameraMirrorManager: ObservableObject {
    @Published var isActive = false
    @Published private(set) var permissionDenied = false
    @Published private(set) var isUnavailable = false

    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "macnotch.camera")
    private var isConfigured = false

    func toggle() {
        if isActive {
            stop()
        } else {
            start()
        }
    }

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            permissionDenied = false
            beginSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if granted {
                        self.permissionDenied = false
                        self.beginSession()
                    } else {
                        self.permissionDenied = true
                    }
                }
            }
        case .denied, .restricted:
            permissionDenied = true
        @unknown default:
            permissionDenied = true
        }
    }

    func stop() {
        isActive = false
        let session = self.session
        sessionQueue.async {
            if session.isRunning {
                session.stopRunning()
            }
        }
    }

    func openCameraSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
            NSWorkspace.shared.open(url)
        }
    }

    private func beginSession() {
        isActive = true
        let session = self.session
        let alreadyConfigured = self.isConfigured
        sessionQueue.async { [weak self] in
            if !alreadyConfigured {
                session.beginConfiguration()
                session.sessionPreset = .medium
                guard let device = AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: device),
                      session.canAddInput(input)
                else {
                    session.commitConfiguration()
                    DispatchQueue.main.async {
                        self?.isUnavailable = true
                        self?.isActive = false
                    }
                    return
                }
                session.addInput(input)
                session.commitConfiguration()
                DispatchQueue.main.async { self?.isConfigured = true }
            }
            if !session.isRunning {
                session.startRunning()
            }
        }
    }
}

/// Hosts an AVCaptureVideoPreviewLayer with horizontal mirroring (like a real mirror).
struct CameraPreviewView: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> PreviewNSView {
        let view = PreviewNSView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateNSView(_ nsView: PreviewNSView, context: Context) {
        if let conn = nsView.previewLayer.connection, conn.isVideoMirroringSupported {
            conn.automaticallyAdjustsVideoMirroring = false
            conn.isVideoMirrored = true
        }
    }

    final class PreviewNSView: NSView {
        let previewLayer = AVCaptureVideoPreviewLayer()

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer = previewLayer
        }

        required init?(coder: NSCoder) { nil }
    }
}
