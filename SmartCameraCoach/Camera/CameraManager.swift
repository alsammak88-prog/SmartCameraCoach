import AVFoundation
import Combine
import CoreGraphics
import Photos
import UIKit

/// Owns the capture session. All session work happens on `sessionQueue`;
/// published state is updated on the main queue.
///
/// Scope so far: permission, back camera, live session, lens zoom, photo capture.
/// Custom exposure and aperture come next (spec section 7).
final class CameraManager: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {

    enum Status: Equatable {
        case idle
        case unauthorized
        case failed(String)
        case running
    }

    /// Zoom stops shown on the iPhone 18 Pro lens selector (spec section 2).
    static let displayZoomStops: [CGFloat] = [0.5, 1, 2, 4, 8]

    @Published private(set) var status: Status = .idle
    @Published private(set) var displayZoom: CGFloat = 1
    /// Zoom stops this device can reach; filled in after configuration.
    @Published private(set) var availableZoomStops: [CGFloat] = []

    /// Bumped on every shutter press so the UI can flash the screen.
    @Published private(set) var captureCount = 0
    /// Short result message ("Saved to Photos"), cleared automatically.
    @Published private(set) var toast: String?

    let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()

    private let sessionQueue = DispatchQueue(label: "SmartCameraCoach.session")
    private var device: AVCaptureDevice?
    private var isConfigured = false

    // MARK: - Lifecycle

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndRun()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self else { return }
                if granted {
                    self.configureAndRun()
                } else {
                    self.publish(status: .unauthorized)
                }
            }
        default:
            publish(status: .unauthorized)
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
            self.publish(status: .idle)
        }
    }

    // MARK: - Photo capture

    func capturePhoto() {
        DispatchQueue.main.async {
            self.captureCount += 1
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
        sessionQueue.async { [weak self] in
            guard let self, self.isConfigured, self.session.isRunning else { return }
            // The app is portrait-only, so photos are always rotated to portrait.
            if let connection = self.photoOutput.connection(with: .video),
               connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
            let settings = AVCapturePhotoSettings()
            settings.photoQualityPrioritization = .balanced
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        if let error {
            showToast("Could not take the photo: \(error.localizedDescription)")
            return
        }
        guard let data = photo.fileDataRepresentation() else {
            showToast("Could not take the photo.")
            return
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
            guard let self else { return }
            guard status == .authorized || status == .limited else {
                self.showToast("Allow Photos access in Settings to save pictures.")
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: data, options: nil)
            }, completionHandler: { success, error in
                if success {
                    self.showToast("Saved to Photos")
                } else {
                    self.showToast("Could not save: \(error?.localizedDescription ?? "unknown error")")
                }
            })
        }
    }

    private func showToast(_ message: String) {
        DispatchQueue.main.async {
            self.toast = message
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if self.toast == message { self.toast = nil }
            }
        }
    }

    // MARK: - Lens / zoom

    /// Sets zoom using the numbers the user sees (0.5x, 1x, 2x, ...).
    func setDisplayZoom(_ display: CGFloat) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.device else { return }
            let factor = Self.deviceZoomFactor(forDisplay: display, on: device)
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = factor
                device.unlockForConfiguration()
                let shown = factor * device.displayVideoZoomFactorMultiplier
                DispatchQueue.main.async { self.displayZoom = shown }
            } catch {
                self.publish(status: .failed("Could not change lens: \(error.localizedDescription)"))
            }
        }
    }

    // MARK: - Configuration

    private func configureAndRun() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.isConfigured {
                do {
                    try self.configureSession()
                    self.isConfigured = true
                } catch {
                    self.publish(status: .failed(error.localizedDescription))
                    return
                }
            }
            if !self.session.isRunning {
                self.session.startRunning()
            }
            self.publish(status: self.session.isRunning ? .running : .failed("The camera did not start."))
        }
    }

    private func configureSession() throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        session.sessionPreset = .photo

        guard let device = Self.bestBackCamera() else {
            throw CameraError.noCamera
        }
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else {
            throw CameraError.cannotAddInput
        }
        session.addInput(input)
        self.device = device

        guard session.canAddOutput(photoOutput) else {
            throw CameraError.cannotAddOutput
        }
        session.addOutput(photoOutput)
        photoOutput.maxPhotoQualityPrioritization = .quality

        // Start at 1x (the main camera), not the virtual device's widest lens.
        let oneX = Self.deviceZoomFactor(forDisplay: 1, on: device)
        try device.lockForConfiguration()
        device.videoZoomFactor = oneX
        device.unlockForConfiguration()

        let multiplier = device.displayVideoZoomFactorMultiplier
        let minDisplay = device.minAvailableVideoZoomFactor * multiplier
        let maxDisplay = device.maxAvailableVideoZoomFactor * multiplier
        let stops = Self.displayZoomStops.filter { $0 >= minDisplay - 0.01 && $0 <= maxDisplay + 0.01 }
        let shown = oneX * multiplier

        DispatchQueue.main.async {
            self.availableZoomStops = stops
            self.displayZoom = shown
        }
    }

    /// The virtual triple camera switches between ultra wide, main and telephoto
    /// automatically as zoom changes. Fall back to simpler devices if absent.
    private static func bestBackCamera() -> AVCaptureDevice? {
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera,
            .builtInDualWideCamera,
            .builtInWideAngleCamera,
        ]
        for type in types {
            if let device = AVCaptureDevice.default(type, for: .video, position: .back) {
                return device
            }
        }
        return nil
    }

    /// On a virtual device, zoom factor 1.0 is the ultra wide lens, which the
    /// Camera app shows as 0.5x. `displayVideoZoomFactorMultiplier` converts.
    private static func deviceZoomFactor(forDisplay display: CGFloat, on device: AVCaptureDevice) -> CGFloat {
        let multiplier = device.displayVideoZoomFactorMultiplier
        let raw = multiplier > 0 ? display / multiplier : display
        return min(max(raw, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
    }

    private func publish(status: Status) {
        DispatchQueue.main.async { self.status = status }
    }
}

enum CameraError: LocalizedError {
    case noCamera
    case cannotAddInput
    case cannotAddOutput

    var errorDescription: String? {
        switch self {
        case .noCamera: return "No back camera was found."
        case .cannotAddInput: return "The camera could not be added to the capture session."
        case .cannotAddOutput: return "The photo output could not be added to the capture session."
        }
    }
}
