import AVFoundation
import Combine
import CoreGraphics
import Photos
import UIKit

/// Owns the capture session. All session work happens on `sessionQueue`;
/// published state is updated on the main queue.
///
/// The session uses one physical camera at a time (ultra wide, main or
/// telephoto) and swaps it when the lens changes, because manual exposure and
/// the variable aperture are only reliable on a physical camera.
final class CameraManager: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {

    enum Status: Equatable {
        case idle
        case unauthorized
        case failed(String)
        case running
    }

    /// The live camera state, for the engine and the "Now" line.
    struct DeviceState {
        var exposureDuration: Double
        var iso: Float
        var lensAperture: Float
        var apertureStops: [Float]
        var isoRange: ClosedRange<Float>
        var shutterRange: ClosedRange<Double>
        var displayZoom: Double
        var bias: Float
        var biasRange: ClosedRange<Float>
        var isCustom: Bool
    }

    private struct Lens {
        let device: AVCaptureDevice
        /// The zoom number the user sees when this camera is at zoom factor 1.
        let base: CGFloat
    }

    private struct Custom {
        var aperture: Float?
        var duration: Double
        var iso: Float
    }

    /// Zoom stops shown on the iPhone 18 Pro lens selector (spec section 2).
    static let displayZoomStops: [CGFloat] = [0.5, 1, 2, 4, 8]

    @Published private(set) var status: Status = .idle
    @Published private(set) var displayZoom: CGFloat = 1
    @Published private(set) var availableZoomStops: [CGFloat] = []
    @Published private(set) var captureCount = 0
    @Published private(set) var toast: String?
    @Published private(set) var isCustomExposure = false
    @Published private(set) var rawSupported = false
    @Published private(set) var live: DeviceState?

    let session = AVCaptureSession()
    let analyzer = SceneAnalyzer()

    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let sessionQueue = DispatchQueue(label: "SmartCameraCoach.session")

    // The active camera is read from the main queue too, so it sits behind a lock.
    private let activeLock = NSLock()
    private var activeLens: Lens?
    private var device: AVCaptureDevice? { activeLock.withLock { activeLens?.device } }
    private var activeBase: CGFloat { activeLock.withLock { activeLens?.base ?? 1 } }

    private var lenses: [Lens] = []
    private var currentInput: AVCaptureDeviceInput?
    private var isConfigured = false
    private var lastCustom: Custom?
    private var lastBias: Float = 0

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

    func refreshLive(_ state: DeviceState) {
        live = state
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
            let failure = ExceptionCatcher.catchException {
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
            if let failure {
                self.showToast(tr("Could not take the photo: ", "ما قدر يصور: ") + failure, seconds: 4)
            }
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        if let error {
            showToast(tr("Could not take the photo: ", "ما قدر يصور: ") + error.localizedDescription, seconds: 4)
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
                                  "اسمح بالوصول للصور من الإعدادات لحفظ الصور."), seconds: 4)
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                let rawOptions = PHAssetResourceCreationOptions()
                rawOptions.uniformTypeIdentifier = "com.adobe.raw-image"
                if let processed {
                    request.addResource(with: .photo, data: processed, options: nil)
                    if let raw { request.addResource(with: .alternatePhoto, data: raw, options: rawOptions) }
                } else if let raw {
                    request.addResource(with: .photo, data: raw, options: rawOptions)
                }
            }, completionHandler: { success, error in
                if success {
                    self.showToast(tr("Saved to Photos", "انحفظت في الصور"))
                } else {
                    self.showToast(tr("Could not save: ", "ما انحفظت: ")
                                   + (error?.localizedDescription ?? "unknown error"), seconds: 4)
                }
            })
        }
    }

    private func showToast(_ message: String, seconds: Double = 2) {
        DispatchQueue.main.async {
            self.toast = message
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                if self.toast == message { self.toast = nil }
            }
        }
    }

    // MARK: - Lens / zoom

    /// Sets zoom using the numbers the user sees (0.5x, 1x, 2x, ...).
    func setDisplayZoom(_ display: CGFloat) {
        sessionQueue.async { [weak self] in
            self?.setDisplayZoomOnQueue(display)
        }
    }

    private func setDisplayZoomOnQueue(_ display: CGFloat) {
        guard isConfigured, let lens = lens(forDisplay: display) else { return }
        var switched = false
        if lens.device.uniqueID != device?.uniqueID {
            guard switchInput(to: lens) else { return }
            switched = true
        }
        guard let device else { return }
        let factor = min(max(display / lens.base, device.minAvailableVideoZoomFactor),
                         device.maxAvailableVideoZoomFactor)
        do {
            try device.lockForConfiguration()
        } catch {
            showToast(tr("Could not change lens.", "ما قدر يغير العدسة."))
            return
        }
        let failure = ExceptionCatcher.catchException { device.videoZoomFactor = factor }
        device.unlockForConfiguration()
        if let failure { showToast(tr("Could not change lens: ", "ما قدر يغير العدسة: ") + failure, seconds: 4) }

        let shown = factor * lens.base
        DispatchQueue.main.async { self.displayZoom = shown }

        if switched {
            // A new camera starts in auto: carry the user's exposure choice over.
            if let custom = lastCustom { applyCustom(custom) } else { applyBias(lastBias) }
            let raw = photoOutput.availableRawPhotoPixelFormatTypes
                .contains(where: { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) })
            DispatchQueue.main.async { self.rawSupported = raw }
        }
    }

    private func lens(forDisplay display: CGFloat) -> Lens? {
        lenses.last(where: { $0.base <= display + 0.01 }) ?? lenses.first
    }

    private func switchInput(to lens: Lens) -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        let old = currentInput
        if let old { session.removeInput(old) }
        if let input = try? AVCaptureDeviceInput(device: lens.device), session.canAddInput(input) {
            session.addInput(input)
            currentInput = input
            activeLock.withLock { activeLens = lens }
            return true
        }
        if let old, session.canAddInput(old) { session.addInput(old) }
        showToast(tr("Could not switch to that lens.", "ما قدر يحول لهذي العدسة."), seconds: 4)
        return false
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
            displayZoom: Double(device.videoZoomFactor * activeBase),
            bias: device.exposureTargetBias,
            biasRange: device.minExposureTargetBias...max(device.minExposureTargetBias, device.maxExposureTargetBias),
            isCustom: device.exposureMode == .custom
        )
    }

    /// Applies a suggestion. With `includeLens` it also switches the lens.
    func apply(_ suggestion: Suggestion, includeLens: Bool) {
        if includeLens { setDisplayZoom(CGFloat(suggestion.lens)) }
        sessionQueue.async { [weak self] in
            self?.applyCustom(Custom(aperture: suggestion.aperture, duration: suggestion.shutter, iso: suggestion.iso))
        }
    }

    /// Manual change of one value. Changing the aperture or the shutter moves ISO
    /// with it, so the picture keeps the same brightness.
    func setManual(aperture: Float? = nil, shutter: Double? = nil, iso: Float? = nil) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.device else { return }
            let now = Custom(aperture: nil, duration: CMTimeGetSeconds(device.exposureDuration), iso: device.iso)
            var c = (device.exposureMode == .custom ? self.lastCustom : nil) ?? now
            if let aperture {
                let from = c.aperture ?? device.lensAperture
                if from > 0 { c.iso *= (aperture / from) * (aperture / from) }
                c.aperture = aperture
            }
            if let shutter {
                if shutter > 0 && c.duration > 0 { c.iso *= Float(c.duration / shutter) }
                c.duration = shutter
            }
            if let iso { c.iso = iso }
            self.applyCustom(c)
        }
    }

    /// Exposure compensation: back to auto exposure, brighter or darker by `ev`.
    func setEV(_ ev: Float) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.lastCustom = nil
            self.lastBias = ev
            self.applyBias(ev)
        }
    }

    func resetToAutoExposure() {
        setEV(0)
    }

    /// Runs on `sessionQueue`.
    private func applyCustom(_ c: Custom) {
        guard let device else { return }
        guard device.isExposureModeSupported(.custom) else {
            showToast(tr("This lens does not allow manual exposure.", "هذي العدسة ما تسمح بالتعريض اليدوي."), seconds: 4)
            return
        }
        let format = device.activeFormat
        let seconds = min(max(c.duration, CMTimeGetSeconds(format.minExposureDuration)),
                          CMTimeGetSeconds(format.maxExposureDuration))
        let duration = CMTime(seconds: seconds, preferredTimescale: 1_000_000_000)
        let iso = min(max(c.iso, format.minISO), format.maxISO)
        let low = Float(format.minLensAperture)
        let high = Float(format.maxLensAperture)
        var aperture: Float?
        if let wanted = c.aperture, low < high { aperture = min(max(wanted, low), high) }

        do {
            try device.lockForConfiguration()
        } catch {
            showToast(tr("Camera is busy, try again.", "الكاميرا مشغولة، جرب مرة ثانية."))
            return
        }
        let failure = ExceptionCatcher.catchException {
            if let aperture,
               format.supportsExposureModeCustom(lensAperture: aperture, duration: duration, iso: iso) {
                device.setExposureModeCustom(lensAperture: aperture, duration: duration, iso: iso,
                                             completionHandler: nil)
            } else {
                device.setExposureModeCustom(duration: duration, iso: iso, completionHandler: nil)
            }
        }
        device.unlockForConfiguration()

        if let failure {
            showToast(tr("Could not apply: ", "ما قدر يطبق: ") + failure, seconds: 5)
            return
        }
        // Keep the requested aperture so going back to the main lens restores it.
        lastCustom = Custom(aperture: c.aperture, duration: seconds, iso: iso)
        DispatchQueue.main.async { self.isCustomExposure = true }
    }

    /// Runs on `sessionQueue`.
    private func applyBias(_ ev: Float) {
        guard let device else { return }
        do {
            try device.lockForConfiguration()
        } catch {
            return
        }
        let bias = min(max(ev, device.minExposureTargetBias), device.maxExposureTargetBias)
        let failure = ExceptionCatcher.catchException {
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            device.setExposureTargetBias(bias, completionHandler: nil)
        }
        device.unlockForConfiguration()
        if let failure { showToast(tr("Could not change EV: ", "ما قدر يغير EV: ") + failure, seconds: 4) }
        DispatchQueue.main.async { self.isCustomExposure = false }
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

        guard let primary = Self.bestBackCamera() else { throw CameraError.noCamera }
        lenses = Self.physicalLenses(of: primary)
        guard let start = lens(forDisplay: 1) else { throw CameraError.noCamera }

        let input = try AVCaptureDeviceInput(device: start.device)
        guard session.canAddInput(input) else { throw CameraError.cannotAddInput }
        session.addInput(input)
        currentInput = input
        activeLock.withLock { activeLens = start }

        guard session.canAddOutput(photoOutput) else { throw CameraError.cannotAddOutput }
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

        let device = start.device
        let factor = min(max(1 / start.base, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
        try device.lockForConfiguration()
        _ = ExceptionCatcher.catchException { device.videoZoomFactor = factor }
        device.unlockForConfiguration()

        let lowest = lenses.first?.base ?? 1
        let highest = lenses.last.map { $0.base * $0.device.maxAvailableVideoZoomFactor } ?? 1
        let stops = Self.displayZoomStops.filter { $0 >= lowest - 0.01 && $0 <= highest + 0.01 }
        let shown = factor * start.base
        let raw = photoOutput.availableRawPhotoPixelFormatTypes
            .contains(where: { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) })

        DispatchQueue.main.async {
            self.availableZoomStops = stops
            self.displayZoom = shown
            self.rawSupported = raw
        }
    }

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

    /// Splits the virtual camera into its physical cameras, each with the zoom
    /// number it starts at (0.5x ultra wide, 1x main, 4x telephoto on a Pro).
    private static func physicalLenses(of primary: AVCaptureDevice) -> [Lens] {
        guard primary.isVirtualDevice, !primary.constituentDevices.isEmpty else {
            return [Lens(device: primary, base: 1)]
        }
        let order: [AVCaptureDevice.DeviceType: Int] = [
            .builtInUltraWideCamera: 0, .builtInWideAngleCamera: 1, .builtInTelephotoCamera: 2,
        ]
        let parts = primary.constituentDevices.sorted { (order[$0.deviceType] ?? 9) < (order[$1.deviceType] ?? 9) }
        let switches = primary.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
        let multiplier = primary.displayVideoZoomFactorMultiplier
        var result = [Lens(device: parts[0], base: multiplier)]
        for (index, part) in parts.dropFirst().enumerated() where index < switches.count {
            result.append(Lens(device: part, base: switches[index] * multiplier))
        }
        return result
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
