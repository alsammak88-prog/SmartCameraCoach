import AVFoundation
import Combine
import CoreGraphics

/// Owns the capture session. All session work happens on `sessionQueue`;
/// published state is updated on the main queue.
///
/// Scope for the first build: permission, back camera, live session, lens zoom.
/// Custom exposure, aperture and photo capture come next (spec sections 5 and 7).
final class CameraManager: NSObject, ObservableObject {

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

    let session = AVCaptureSession()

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

    var errorDescription: String? {
        switch self {
        case .noCamera: return "No back camera was found."
        case .cannotAddInput: return "The camera could not be added to the capture session."
        }
    }
}
