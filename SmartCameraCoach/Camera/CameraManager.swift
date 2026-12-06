import AVFoundation
import Combine
import CoreGraphics
import Photos
import UIKit

/// Owns the capture session. All session work happens on `sessionQueue`;
/// published state is updated on the main queue.
///
/// Scope: permission, back camera, live session, lens zoom, photo capture
/// (HEIF or RAW), frame analysis feed, manual exposure and aperture.
final class CameraManager: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {

    enum Status: Equatable {
        case idle
        case unauthorized
        case failed(String)
        case running
    }

    /// What the engine needs to know about the camera right now.
    struct DeviceState {
        var exposureDuration: Double
        var iso: Float
        var lensAperture: Float
        var apertureStops: [Float]
        var isoRange: ClosedRange<Float>
        var shutterRange: ClosedRange<Double>
        var displayZoom: Double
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
    /// True while exposure is set manually (after Apply or in Auto mode).
    @Published private(set) var isCustomExposure = false
    @Published private(set) var rawSupported = false

    let session = AVCaptureSession()
    let analyzer = SceneAnalyzer()

    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let sessionQueue = DispatchQueue(label: "SmartCameraCoach.session")
    private var device: AVCaptureDevice?
    private var isConfigured = false

    private let pendingLock = NSLock()
    private var pending: [Int64: (processed: Data?, raw: Data?)] = [:]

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
        let wantsRaw = UserDefaults.standard.bool(forKey: "rawOn")
        sessionQueue.async { [weak self] in
            guard let self, self.isConfigured, self.session.isRunning else { return }
            // The app is portrait-only, so photos are always rotated to portrait.
            if let connection = self.photoOutput.connection(with: .video),
               connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }

            let settings: AVCapturePhotoSettings
            if wantsRaw,
               let rawFormat = self.photoOutput.availableRawPhotoPixelFormatTypes
                .first(where: { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }) {
                settings = AVCapturePhotoSettings(rawPixelFormatType: rawFormat,
                                                  processedFormat: [AVVideoCodecKey: AVVideoCodecType.hevc])
                settings.photoQualityPrioritization = .speed
            } else {
                settings = AVCapturePhotoSettings()
                // Quality processing can override a manual exposure, so use speed then.
                settings.photoQualityPrioritization = self.device?.exposureMode == .custom ? .speed : .balanced
            }
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        if let error {
            showToast(tr("Could not take the photo: ", "ما قدر يصور: ") + error.localizedDescription)
            return
        }
        guard let data = photo.fileDataRepresentation() else {
            showToast(tr("Could not take the photo.", "ما قدر يصور."))
            return
        }
        let id = photo.resolvedSettings.uniqueID
        pendingLock.lock()
        var entry = pending[id] ?? (processed: nil, raw: nil)
        if photo.isRawPhoto { entry.raw = data } else { entry.processed = data }
        pending[id] = entry
        pendingLock.unlock()
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        pendingLock.lock()
        let entry = pending.removeValue(forKey: resolvedSettings.uniqueID)
        pendingLock.unlock()
        guard let entry, entry.processed != nil || entry.raw != nil else { return }
        save(processed: entry.processed, raw: entry.raw)
    }

    private func save(processed: Data?, raw: Data?) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
            guard let self else { return }
            guard status == .authorized || status == .limited else {
                self.showToast(tr("Allow Photos access in Settings to save pictures.",
                                  "اسمح بالوصول للصور من الإعدادات لحفظ الصور."))
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                if let processed {
                    request.addResource(with: .photo, data: processed, options: nil)
                    if let raw {
                        let options = PHAssetResourceCreationOptions()
                        options.uniformTypeIdentifier = "com.adobe.raw-image"
                        request.addResource(with: .alternatePhoto, data: raw, options: options)
                    }
                } else if let raw {
                    let options = PHAssetResourceCreationOptions()
                    options.uniformTypeIdentifier = "com.adobe.raw-image"
                    request.addResource(with: .photo, data: raw, options: options)
                }
            }, completionHandler: { success, error in
                if success {
                    self.showToast(tr("Saved to Photos", "انحفظت في الصور"))
                } else {
                    self.showToast(tr("Could not save: ", "ما انحفظت: ")
                                   + (error?.localizedDescription ?? "unknown error"))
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

    // MARK: - Exposure

    /// Reads the live camera state for the suggestion engine.
    func deviceState() -> DeviceState? {
        guard let device else { return nil }
        let format = device.activeFormat

        var stops: [Float] = []
        let low = Float(format.minLensAperture)
        let high = Float(format.maxLensAperture)
        if low < high {
            stops = Self.floatValues(format.recommendedLensApertureStops)
            if stops.isEmpty { stops = [low, high] }
        }

        let minDuration = CMTimeGetSeconds(format.minExposureDuration)
        let maxDuration = CMTimeGetSeconds(format.maxExposureDuration)
        guard minDuration > 0, maxDuration >= minDuration else { return nil }

        return DeviceState(
            exposureDuration: CMTimeGetSeconds(device.exposureDuration),
            iso: device.iso,
            lensAperture: device.lensAperture,
            apertureStops: stops,
            isoRange: format.minISO...max(format.minISO, format.maxISO),
            shutterRange: minDuration...maxDuration,
            displayZoom: Double(device.videoZoomFactor * device.displayVideoZoomFactorMultiplier)
        )
    }

    /// Applies a suggestion. With `includeLens` it also switches the lens.
    func apply(_ suggestion: Suggestion, includeLens: Bool) {
        if includeLens { setDisplayZoom(CGFloat(suggestion.lens)) }
        sessionQueue.async { [weak self] in
            guard let self, let device = self.device else { return }
            let format = device.activeFormat
            let seconds = min(max(suggestion.shutter, CMTimeGetSeconds(format.minExposureDuration)),
                              CMTimeGetSeconds(format.maxExposureDuration))
            let duration = CMTime(seconds: seconds, preferredTimescale: 1_000_000)
            let iso = min(max(suggestion.iso, format.minISO), format.maxISO)
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                if let aperture = suggestion.aperture,
                   format.supportsExposureModeCustom(lensAperture: aperture, duration: duration, iso: iso) {
                    device.setExposureModeCustom(lensAperture: aperture, duration: duration, iso: iso,
                                                 completionHandler: nil)
                } else {
                    device.setExposureModeCustom(duration: duration, iso: iso, completionHandler: nil)
                }
                DispatchQueue.main.async { self.isCustomExposure = true }
            } catch {
                self.publish(status: .failed("Could not apply settings: \(error.localizedDescription)"))
            }
        }
    }

    /// Goes back to normal automatic exposure.
    func resetToAutoExposure() {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.device else { return }
            do {
                try device.lockForConfiguration()
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
                device.setExposureTargetBias(0, completionHandler: nil)
                device.unlockForConfiguration()
                DispatchQueue.main.async { self.isCustomExposure = false }
            } catch {
                self.publish(status: .failed("Could not reset exposure: \(error.localizedDescription)"))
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

        // Frames for the scene analyzer (luma plane only is read).
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(analyzer, queue: analyzer.queue)
        if session.canAddOutput(videoOutput) {
            session.addOutput(videoOutput)
        }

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
        let raw = photoOutput.availableRawPhotoPixelFormatTypes
            .contains(where: { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) })

        DispatchQueue.main.async {
            self.availableZoomStops = stops
            self.displayZoom = shown
            self.rawSupported = raw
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

    /// The aperture API may hand back numbers or NSNumbers; accept either.
    private static func floatValues<S: Sequence>(_ items: S) -> [Float] {
        items.compactMap { item -> Float? in
            let value = item as Any
            if let number = value as? NSNumber { return number.floatValue }
            if let float = value as? Float { return float }
            if let double = value as? Double { return Float(double) }
            return nil
        }
        .sorted()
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
