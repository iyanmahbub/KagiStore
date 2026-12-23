//
//  QRScannerView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import AVFoundation

/// Live camera view that reports the first QR code it sees.
///
/// Used by the source list to scan feed links without typing.
struct QRScannerView: UIViewRepresentable {
    var onScanned: (String) -> Void
    var onDenied: () -> Void

    func makeUIView(context: Context) -> ScannerUIView {
        let view = ScannerUIView()
        view.onScanned = onScanned
        view.onDenied = onDenied
        return view
    }

    func updateUIView(_ uiView: ScannerUIView, context: Context) {
        uiView.onScanned = onScanned
        uiView.onDenied = onDenied
    }
}

/// Camera preview plus a QR metadata delegate.
final class ScannerUIView: UIView, AVCaptureMetadataOutputObjectsDelegate {
    var onScanned: ((String) -> Void)?
    var onDenied: (() -> Void)?

    private let session = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var configured = false
    private var didReport = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            session.stopRunning()
        } else {
            begin()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        previewLayer?.frame = bounds
    }

    private func begin() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndRun()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    if granted {
                        self.configureAndRun()
                    } else {
                        self.onDenied?()
                    }
                }
            }
        case .denied, .restricted:
            onDenied?()
        @unknown default:
            onDenied?()
        }
    }

    private func configureAndRun() {
        guard window != nil else { return }
        if configured {
            if !session.isRunning { session.startRunning() }
            return
        }
        guard let device = AVCaptureDevice.default(for: .video),
            let input = try? AVCaptureDeviceInput(device: device),
            session.canAddInput(input)
        else {
            onDenied?()
            return
        }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        if session.canAddOutput(output) {
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
        }
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = bounds
        self.layer.insertSublayer(layer, at: 0)
        previewLayer = layer
        configured = true
        session.startRunning()
    }

    nonisolated func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard
            let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
            let value = object.stringValue
        else { return }
        Task { @MainActor [weak self] in
            guard let self, !self.didReport else { return }
            self.didReport = true
            self.session.stopRunning()
            self.onScanned?(value)
        }
    }
}
