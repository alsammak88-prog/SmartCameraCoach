import AVFoundation
import Combine
import CoreGraphics
import ImageIO
import Photos
import UIKit

/// One choice in the Format control (HEIF 12/24/48, RAW 12/48).
struct PhotoFormat: Identifiable, Equatable {
    let id: String          // "heif-24", "raw-48"
    let isRaw: Bool
    let megapixels: Int
    var label: String { (isRaw ? "RAW " : "HEIF ") + "\(megapixels)" }
}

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

    /// The live camera state, for the engine and the controls.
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
        /// Field of view in degrees across the sensor's long side, at the current zoom.
        var fieldOfView: Double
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
    @Published private(set) var live: DeviceState?
    @Published private(set) var formatOptions: [PhotoFormat] = []
    @Published private(set) var lastPhoto: UIImage?
    /// A larger copy of the last photo, for the critic and before/after.
    @Published private(set) var lastCapture: UIImage?
    /// 0 means automatic white balance, otherwise the locked temperature in kelvin.
    @Published private(set) var whiteBalance = 0
    /// nil means autofocus, otherwise the locked lens position (0 near, 1 far).
    @Published private(set) var focusPosition: Float?
    /// Focus and exposure held in place by a long press (AE/AF LOCK).
    @Published private(set) var aeafLocked = false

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
        let formatID = UserDefaults.standard.string(forKey: "format") ?? "heif-12"
        let isRaw = formatID.hasPrefix("raw")
        let megapixels = Int(formatID.split(separator: "-").last ?? "12") ?? 12
        let flash = UserDefaults.standard.string(forKey: "flash") ?? "off"

        sessionQueue.async { [weak self] in
            guard let self, self.isConfigured, self.session.isRunning else { return }
            var note: String?
            let failure = ExceptionCatcher.catchException {
                // The app is portrait-only, so photos are always rotated to portrait.
                if let connection = self.photoOutput.connection(with: .video),
                   connection.isVideoRotationAngleSupported(90) {
                    connection.videoRotationAngle = 90
                }

                let rawTypes = self.photoOutput.availableRawPhotoPixelFormatTypes
                let rawFormat = rawTypes.first(where: { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) })
                    ?? rawTypes.first(where: { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) })

                let settings: AVCapturePhotoSettings
                if isRaw, let rawFormat {
                    settings = AVCapturePhotoSettings(rawPixelFormatType: rawFormat)
                } else {
                    if isRaw { note = tr("RAW is not available on this lens, saved as HEIF.",
                                         "RAW غير متوفر في هذي العدسة، انحفظت HEIF.") }
                    if self.photoOutput.availablePhotoCodecTypes.contains(.hevc) {
                        settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
                    } else {
                        settings = AVCapturePhotoSettings()
                    }
                    // Quality processing can override a manual exposure, so use speed then.
                    // Full quality lets the iPhone merge frames (Smart HDR, Deep Fusion, low-light fusion).
                    // Quality processing can override a manual exposure, so use speed then.
                    settings.photoQualityPrioritization = self.device?.exposureMode == .custom ? .speed : .quality
                }
                settings.maxPhotoDimensions = self.dimensions(forMegapixels: megapixels)

                let mode: AVCaptureDevice.FlashMode = flash == "on" ? .on : (flash == "auto" ? .auto : .off)
                if self.photoOutput.supportedFlashModes.contains(mode) {
                    settings.flashMode = mode
                }
                self.photoOutput.capturePhoto(with: settings, delegate: self)
            }
            if let failure {
                self.showToast(tr("Could not take the photo: ", "ما قدر يصور: ") + failure, seconds: 5)
            } else if let note {
                self.showToast(note, seconds: 3)
            }
        }
    }

    /// The largest photo size this lens offers at or under the chosen megapixels.
    private func dimensions(forMegapixels megapixels: Int) -> CMVideoDimensions {
        let limit = photoOutput.maxPhotoDimensions
        guard let device else { return limit }
        let options = device.activeFormat.supportedMaxPhotoDimensions
            .filter { $0.width <= limit.width && $0.height <= limit.height }
        func area(_ d: CMVideoDimensions) -> Double { Double(d.width) * Double(d.height) }
        let target = Double(megapixels) * 1_000_000 * 1.12
        let fitting = options.filter { area($0) <= target }
        return fitting.max(by: { area($0) < area($1) })
            ?? options.min(by: { area($0) < area($1) })
            ?? limit
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        if let error {
            showToast(tr("Could not take the photo: ", "ما قدر يصور: ") + error.localizedDescription, seconds: 5)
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
        guard let entry, let any = entry.processed ?? entry.raw else { return }
        let thumbnail = Self.thumbnail(from: any)
        let large = Self.thumbnail(from: any, maxPixel: 1024)
        DispatchQueue.main.async {
            if let thumbnail { self.lastPhoto = thumbnail }
            if let large { self.lastCapture = large }
        }
        save(processed: entry.processed, raw: entry.raw)
    }

    /// Cuts the photo to the chosen shape (4:5, 16:9 or 1:1). Returns the original data
    /// when the shape is 4:3 or anything goes wrong, so a photo is never lost.
    private static func cropped(_ data: Data, aspect: String) -> Data {
        guard aspect != "4:3", let source = CGImageSourceCreateWithData(data as CFData, nil),
              var properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return data }
        // Upright pixels, so the crop is taken from the portrait picture.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
        ]
        guard let full = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return data }
        let w = CGFloat(full.width), h = CGFloat(full.height)
        let r = PhotoAspect.ratio(aspect)
        let cropWidth = r >= w / h ? w : (h * r).rounded()
        let cropHeight = r >= w / h ? (w / r).rounded() : h
        let rect = CGRect(x: ((w - cropWidth) / 2).rounded(), y: ((h - cropHeight) / 2).rounded(),
                          width: cropWidth, height: cropHeight)
        guard let piece = full.cropping(to: rect) else { return data }
        properties[kCGImagePropertyOrientation] = 1
        if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            properties[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = nil
            exif[kCGImagePropertyExifPixelYDimension] = nil
            properties[kCGImagePropertyExifDictionary] = exif
        }
        properties[kCGImagePropertyPixelWidth] = nil
        properties[kCGImagePropertyPixelHeight] = nil
        properties[kCGImageDestinationLossyCompressionQuality] = 0.92
        let output = NSMutableData()
        for type in ["public.heic", "public.jpeg"] {
            guard let destination = CGImageDestinationCreateWithData(output, type as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(destination, piece, properties as CFDictionary)
            if CGImageDestinationFinalize(destination) { return output as Data }
            output.length = 0
        }
        return data
    }

    private func save(processed original: Data?, raw: Data?) {
        let aspect = UserDefaults.standard.string(forKey: "aspect") ?? "4:3"
        let processed = original.map { Self.cropped($0, aspect: aspect) }
        // RAW goes to Photos as a .dng file (adding it as raw bytes fails with error 3300).
        var rawURL: URL?
        if let raw {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension("dng")
            do {
                try raw.write(to: url)
                rawURL = url
            } catch {
                showToast(tr("Could not save RAW: ", "ما انحفظ RAW: ") + error.localizedDescription, seconds: 5)
                if processed == nil { return }
            }
        }

        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
            guard let self else { return }
            guard status == .authorized || status == .limited else {
                self.showToast(tr("Allow Photos access in Settings to save pictures.",
                                  "اسمح بالوصول للصور من الإعدادات لحفظ الصور."), seconds: 4)
                if let rawURL { try? FileManager.default.removeItem(at: rawURL) }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                let rawOptions = PHAssetResourceCreationOptions()
                rawOptions.shouldMoveFile = true
                if let processed {
                    request.addResource(with: .photo, data: processed, options: nil)
                    if let rawURL { request.addResource(with: .alternatePhoto, fileURL: rawURL, options: rawOptions) }
                } else if let rawURL {
                    request.addResource(with: .photo, fileURL: rawURL, options: rawOptions)
                }
            }, completionHandler: { success, error in
                if let rawURL { try? FileManager.default.removeItem(at: rawURL) }
                if success {
                    self.showToast(tr("Saved to Photos", "انحفظت في الصور"))
                } else {
                    self.showToast(tr("Could not save: ", "ما انحفظت: ")
                                   + (error?.localizedDescription ?? "unknown error"), seconds: 5)
                }
            })
        }
    }

    private static func thumbnail(from data: Data, maxPixel: Int = 240) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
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
            // A new camera starts in auto: carry the user's choices over.
            if let custom = lastCustom { applyCustom(custom) } else { applyBias(lastBias) }
            applyWhiteBalance(whiteBalanceSnapshot())
            DispatchQueue.main.async { self.focusPosition = nil }
            updatePhotoOutputLimits()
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

    /// Biggest photo size for this lens, and ProRAW on where the lens supports it.
    private func updatePhotoOutputLimits() {
        guard let device else { return }
        func area(_ d: CMVideoDimensions) -> Double { Double(d.width) * Double(d.height) }
        let largest = device.activeFormat.supportedMaxPhotoDimensions.max(by: { area($0) < area($1) })
        _ = ExceptionCatcher.catchException {
            if let largest { self.photoOutput.maxPhotoDimensions = largest }
            if self.photoOutput.isAppleProRAWSupported && !self.photoOutput.isAppleProRAWEnabled {
                self.photoOutput.isAppleProRAWEnabled = true
            }
        }
    }

    // MARK: - Focus and white balance

    /// Tap to focus (and meter, unless exposure is manual) at a device point (0 to 1).
    func focus(at point: CGPoint) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.device else { return }
            do { try device.lockForConfiguration() } catch { return }
            _ = ExceptionCatcher.catchException {
                if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = point }
                if device.isFocusModeSupported(.autoFocus) { device.focusMode = .autoFocus }
                if device.exposureMode != .custom, device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = point
                    device.exposureMode = .continuousAutoExposure
                }
            }
            device.unlockForConfiguration()
            DispatchQueue.main.async {
                self.focusPosition = nil
                self.aeafLocked = false
            }
        }
    }

    /// Long press: focus and meter at a point, then hold both until the next tap.
    func lockFocusExposure(at point: CGPoint) {
        focus(at: point)
        sessionQueue.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            guard let self, let device = self.device else { return }
            do { try device.lockForConfiguration() } catch { return }
            _ = ExceptionCatcher.catchException {
                if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
                if device.exposureMode != .custom, device.isExposureModeSupported(.locked) {
                    device.exposureMode = .locked
                }
            }
            device.unlockForConfiguration()
            DispatchQueue.main.async { self.aeafLocked = true }
        }
    }

    /// nil: continuous autofocus. Otherwise lock the lens at a position (0 near, 1 far).
    func setFocus(_ position: Float?) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.device else { return }
            do { try device.lockForConfiguration() } catch { return }
            let failure = ExceptionCatcher.catchException {
                if let position, device.isLockingFocusWithCustomLensPositionSupported {
                    device.setFocusModeLocked(lensPosition: min(max(position, 0), 1), completionHandler: nil)
                } else {
                    if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5) }
                    if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
                }
            }
            device.unlockForConfiguration()
            if let failure {
                self.showToast(tr("Could not change focus: ", "ما قدر يغير التركيز: ") + failure, seconds: 4)
                return
            }
            let manual = position != nil && device.isLockingFocusWithCustomLensPositionSupported
            DispatchQueue.main.async { self.focusPosition = manual ? position : nil }
        }
    }

    /// 0: automatic. Otherwise a colour temperature in kelvin.
    func setWhiteBalance(_ kelvin: Int) {
        DispatchQueue.main.async { self.whiteBalance = kelvin }
        sessionQueue.async { [weak self] in self?.applyWhiteBalance(kelvin) }
    }

    private var storedWhiteBalance = 0
    private func whiteBalanceSnapshot() -> Int { storedWhiteBalance }

    /// Runs on `sessionQueue`.
    private func applyWhiteBalance(_ kelvin: Int) {
        storedWhiteBalance = kelvin
        guard let device else { return }
        do { try device.lockForConfiguration() } catch { return }
        let failure = ExceptionCatcher.catchException {
            if kelvin > 0, device.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
                let values = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: Float(kelvin), tint: 0)
                var gains = device.deviceWhiteBalanceGains(for: values)
                let top = device.maxWhiteBalanceGain
                gains.redGain = min(max(gains.redGain, 1), top)
                gains.greenGain = min(max(gains.greenGain, 1), top)
                gains.blueGain = min(max(gains.blueGain, 1), top)
                device.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
            } else if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
        }
        device.unlockForConfiguration()
        if let failure { showToast(tr("Could not change white balance: ", "ما قدر يغير توازن الأبيض: ") + failure, seconds: 4) }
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

        let baseFOV = Double(format.videoFieldOfView) * .pi / 180
        let zoom = max(Double(device.videoZoomFactor), 1)
        let fov = 2 * atan(tan(baseFOV / 2) / zoom) * 180 / .pi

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
            isCustom: device.exposureMode == .custom,
            fieldOfView: fov > 0 ? fov : 70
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
            // A locked exposure stays locked; the bias still brightens or darkens it.
            if device.exposureMode != .locked, device.isExposureModeSupported(.continuousAutoExposure) {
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

        session.sessionPreset = .photo

        guard let primary = Self.bestBackCamera() else {
            session.commitConfiguration()
            throw CameraError.noCamera
        }
        lenses = Self.physicalLenses(of: primary)
        guard let start = lens(forDisplay: 1),
              let input = try? AVCaptureDeviceInput(device: start.device),
              session.canAddInput(input) else {
            session.commitConfiguration()
            throw CameraError.cannotAddInput
        }
        session.addInput(input)
        currentInput = input
        activeLock.withLock { activeLens = start }

        guard session.canAddOutput(photoOutput) else {
            session.commitConfiguration()
            throw CameraError.cannotAddOutput
        }
        session.addOutput(photoOutput)
        photoOutput.maxPhotoQualityPrioritization = .quality

        // Frames for the scene analyzer and the framing guide.
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(analyzer, queue: analyzer.queue)
        if session.canAddOutput(videoOutput) {
            session.addOutput(videoOutput)
        }
        session.commitConfiguration()

        updatePhotoOutputLimits()

        let device = start.device
        let factor = min(max(1 / start.base, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
        try device.lockForConfiguration()
        _ = ExceptionCatcher.catchException { device.videoZoomFactor = factor }
        device.unlockForConfiguration()

        let lowest = lenses.first?.base ?? 1
        let highest = lenses.last.map { $0.base * $0.device.maxAvailableVideoZoomFactor } ?? 1
        let stops = Self.displayZoomStops.filter { $0 >= lowest - 0.01 && $0 <= highest + 0.01 }
        let shown = factor * start.base
        let formats = makeFormatOptions(for: device)

        DispatchQueue.main.async {
            self.availableZoomStops = stops
            self.displayZoom = shown
            self.formatOptions = formats
            let saved = UserDefaults.standard.string(forKey: "format")
            if saved == nil || !formats.contains(where: { $0.id == saved }) {
                UserDefaults.standard.set(formats.first(where: { !$0.isRaw && $0.megapixels == 24 })?.id
                                          ?? formats.first?.id ?? "heif-12", forKey: "format")
            }
        }
    }

    /// HEIF at each size the main camera offers, and RAW 12/48 when RAW is available.
    private func makeFormatOptions(for device: AVCaptureDevice) -> [PhotoFormat] {
        let standard = [12, 24, 48]
        let sizes = device.activeFormat.supportedMaxPhotoDimensions.map { d -> Int in
            let mp = Double(d.width) * Double(d.height) / 1_000_000
            return standard.min(by: { abs(Double($0) - mp) < abs(Double($1) - mp) }) ?? 12
        }
        let unique = Array(Set(sizes)).sorted()
        var result = unique.map { PhotoFormat(id: "heif-\($0)", isRaw: false, megapixels: $0) }
        if !photoOutput.availableRawPhotoPixelFormatTypes.isEmpty {
            for mp in [12, 48] where unique.contains(mp) {
                result.append(PhotoFormat(id: "raw-\(mp)", isRaw: true, megapixels: mp))
            }
        }
        if result.isEmpty { result = [PhotoFormat(id: "heif-12", isRaw: false, megapixels: 12)] }
        return result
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
