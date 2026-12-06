import Combine
import CoreGraphics
import Foundation
import UIKit

/// Glue between the camera, the analyzer, the framing guide, the motion sensor
/// and the settings engine. Everything here runs on the main queue.
final class CoachModel: ObservableObject {

    @Published private(set) var suggestion: Suggestion?
    /// The suggested framing in current view coordinates (normalised, top-left origin).
    @Published private(set) var frameBox: CGRect?
    @Published private(set) var frameAligned = false
    /// A lens stop that would make the target frame fill the view.
    @Published private(set) var zoomHint: Double?
    @Published private(set) var stepCloser = false
    /// Current elevation minus the target elevation, in degrees (positive: tilt down).
    @Published private(set) var tiltDelta: Double?
    /// The tilt being aimed for, in degrees (0 level, negative looking down).
    @Published private(set) var tiltTarget: Double?
    /// The background behind the subject is busy: suggest a lower angle or a step back with 2x.
    @Published private(set) var busyBackground = false
    @Published private(set) var allAligned = false
    @Published private(set) var histogram: [Double] = []

    let motion = MotionSensor()
    let framer = Framer()
    private weak var camera: CameraManager?
    private let provider: SuggestionProvider = RuleBasedProvider()

    private struct Anchor {
        var crop: CGRect
        var rotationX: Double
        var rotationY: Double
        var zoom: Double
        var horizontalFOV: Double   // radians across the portrait width
        var verticalFOV: Double     // radians across the portrait height
    }
    private var anchor: Anchor?
    private var framingMisses = 0
    private var subject: Framer.Subject?
    private var lastAutoFocus = Date.distantPast
    private var lastFocusPoint: CGPoint?
    private var lastUserTap = Date.distantPast

    private var smoothedEV: Double?
    private var lastAccepted = Date.distantPast
    private var lastAcceptedSnapshot: SceneSnapshot?
    private var requestToken = 0

    func attach(_ camera: CameraManager) {
        self.camera = camera
        camera.analyzer.onStats = { [weak self] stats in
            DispatchQueue.main.async { self?.ingest(stats) }
        }
        let framer = self.framer
        camera.analyzer.onFrame = { buffer in framer.submit(buffer) }
        framer.motionSample = { [weak motion] in motion?.sample() ?? MotionSensor.Sample() }
        framer.onResult = { [weak self] result in self?.handleFraming(result) }
        motion.start()
    }

    func stop() { motion.stop() }
    func resume() { motion.start() }

    // MARK: - Actions

    /// Apply button: the whole suggestion, lens included.
    func applyNow() {
        guard let suggestion, let camera else { return }
        camera.apply(suggestion, includeLens: true)
    }

    /// Auto switched on: apply the exposure right away.
    func applyExposureNow() {
        guard let suggestion, let camera else { return }
        camera.apply(suggestion, includeLens: false)
    }

    func resetToAuto() {
        turnAutoOff()
        camera?.resetToAutoExposure()
    }

    // Manual changes from the controls. They switch Auto off so it does not undo them.
    func setLens(_ zoom: Double) { camera?.setDisplayZoom(CGFloat(zoom)) }
    func setAperture(_ value: Float) { turnAutoOff(); camera?.setManual(aperture: value) }
    func setShutter(_ value: Double) { turnAutoOff(); camera?.setManual(shutter: value) }
    func setISO(_ value: Float) { turnAutoOff(); camera?.setManual(iso: value) }
    func setEV(_ value: Float) { turnAutoOff(); camera?.setEV(value) }

    private func turnAutoOff() {
        if UserDefaults.standard.bool(forKey: "autoApply") {
            UserDefaults.standard.set(false, forKey: "autoApply")
        }
    }

    // MARK: - Framing guide

    private func handleFraming(_ result: Framer.Result) {
        guard let crop = result.crop, let state = camera?.live else {
            framingMisses += 1
            if framingMisses >= Tuning.framingMissesToHide { clearFraming() }
            return
        }
        framingMisses = 0
        subject = result.subject
        busyBackground = result.backgroundClutter > 0.45
        focusOnSubject(result.subject)

        // Field of view at the zoom the frame was taken with.
        let longSide = state.fieldOfView * .pi / 180 * (state.displayZoom / max(result.zoom, 0.1))
        let longClamped = min(max(longSide, 0.05), 2.6)
        let shortSide = 2 * atan(0.75 * tan(longClamped / 2))
        anchor = Anchor(crop: crop, rotationX: result.rotationX, rotationY: result.rotationY,
                        zoom: result.zoom, horizontalFOV: shortSide, verticalFOV: longClamped)
        updateFrameBox()
    }

    /// The user tapped to focus: leave focus alone for a while.
    func userTappedFocus() {
        lastUserTap = Date()
    }

    /// Keeps focus and metering on the subject, like tapping on it, unless the
    /// user tapped or set focus by hand.
    private func focusOnSubject(_ subject: Framer.Subject?) {
        guard let subject, let camera, camera.focusPosition == nil,
              Date().timeIntervalSince(lastUserTap) > Tuning.tapFocusHold else { return }
        let center = CGPoint(x: subject.rect.midX, y: subject.rect.midY)
        let moved = lastFocusPoint.map { hypot($0.x - center.x, $0.y - center.y) > 0.08 } ?? true
        guard moved || Date().timeIntervalSince(lastAutoFocus) > Tuning.autoFocusEvery * 3 else { return }
        guard Date().timeIntervalSince(lastAutoFocus) > Tuning.autoFocusEvery || lastFocusPoint == nil else { return }
        lastAutoFocus = Date()
        lastFocusPoint = center
        // Upright portrait image point to camera (landscape sensor) point.
        camera.focus(at: CGPoint(x: center.y, y: 1 - center.x))
    }

    private func clearFraming() {
        subject = nil
        busyBackground = false
        tiltTarget = nil
        anchor = nil
        if frameBox != nil { frameBox = nil }
        frameAligned = false
        zoomHint = nil
        stepCloser = false
        allAligned = false
    }

    /// Moves the target frame with the phone: the gyroscope says how far the
    /// view turned since the frame was scored, so the target stays on the scene.
    private func updateFrameBox() {
        guard let anchor, let state = camera?.live else { return }
        let m = motion.sample()
        let dx = (m.rotationY - anchor.rotationY) / anchor.horizontalFOV
        let dy = (m.rotationX - anchor.rotationX) / anchor.verticalFOV
        var box = anchor.crop.offsetBy(dx: CGFloat(dx), dy: CGFloat(dy))

        let ratio = CGFloat(state.displayZoom / max(anchor.zoom, 0.1))
        if abs(ratio - 1) > 0.02 {
            box = CGRect(x: 0.5 + (box.minX - 0.5) * ratio, y: 0.5 + (box.minY - 0.5) * ratio,
                         width: box.width * ratio, height: box.height * ratio)
        }
        frameBox = box
        framer.update(box: box, zoom: state.displayZoom,
                      maxZoom: Double(camera?.availableZoomStops.last ?? 8))

        let distance = hypot(box.midX - 0.5, box.midY - 0.5)
        let centred = distance < (frameAligned ? Tuning.alignRelease : Tuning.alignCenter)
        let filled = box.width >= Tuning.alignSize
        frameAligned = centred && filled

        // When the target is smaller than the view, say which lens fills it.
        zoomHint = nil
        stepCloser = false
        if !filled && distance < 0.12 {
            let wanted = state.displayZoom / Double(max(box.width, 0.05))
            let stops = (camera?.availableZoomStops ?? []).map { Double($0) }
            if let stop = stops.filter({ $0 > state.displayZoom * 1.15 })
                .min(by: { abs(log2($0 / wanted)) < abs(log2($1 / wanted)) }),
               abs(log2(stop / wanted)) < 0.45 {
                zoomHint = stop
            } else {
                stepCloser = true
            }
        }

        // Tilt by subject: people at eye level; tall things almost level so the
        // wall, not the table, is behind them; ordinary objects from about 30
        // degrees; flat things from well above (a straight-down flat lay is fine).
        var target: Double?
        if let subject {
            if subject.isFace {
                target = Tuning.peopleTilt
            } else if subject.aspect > 1.3 {
                target = Tuning.tallObjectTilt
            } else if subject.aspect > 0.75 {
                target = Tuning.objectTilt
            } else if m.elevationDegrees > Tuning.flatLayElevation {
                target = Tuning.flatObjectTilt
            }
        }
        tiltTarget = target
        let delta = target.map { m.elevationDegrees - $0 }
        tiltDelta = delta
        let tiltOK = delta.map { abs($0) <= Tuning.tiltTolerance } ?? true

        let all = frameAligned && tiltOK
        if all && !allAligned {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        if all != allAligned { allAligned = all }
    }

    // MARK: - Settings pipeline

    private func ingest(_ stats: FrameStats) {
        guard let camera, let state = camera.deviceState() else { return }
        camera.refreshLive(state)
        if UserDefaults.standard.bool(forKey: "showHistogram") { histogram = stats.histogram }
        updateFrameBox()

        let m = motion.sample()
        let aperture = Double(state.lensAperture)
        guard aperture > 0, state.exposureDuration > 0, state.iso > 0 else { return }

        // Scene light from the exposure the camera is using now, corrected by how
        // far the picture is from the brightness auto exposure aims for.
        let fromSettings = log2(aperture * aperture / state.exposureDuration) - log2(Double(state.iso) / 100)
        let ratio = max(stats.meanLuma, 0.02) / Tuning.targetLuma
        let correction = min(4, max(-4, Tuning.lumaGamma * log2(ratio)))
        let measured = fromSettings + correction
        let smoothed = smoothedEV.map { $0 * (1 - Tuning.evSmoothing) + measured * Tuning.evSmoothing } ?? measured
        smoothedEV = smoothed

        let shake = min(1, max(0, (m.rotationRate - Tuning.shakeStartRate)
                               / (Tuning.shakeFullRate - Tuning.shakeStartRate)))

        let snapshot = SceneSnapshot(
            sceneEV: smoothed,
            frame: stats,
            rollDegrees: m.rollDegrees,
            elevationDegrees: m.elevationDegrees,
            shake: shake,
            stillSeconds: m.stillSeconds,
            currentZoom: state.displayZoom,
            availableLenses: camera.availableZoomStops.map { Double($0) },
            currentAperture: state.lensAperture,
            apertureStops: state.apertureStops,
            isoRange: state.isoRange,
            shutterRange: state.shutterRange,
            advanced: UserDefaults.standard.string(forKey: "tipDetail") == "advanced",
            scene: UserDefaults.standard.string(forKey: "scene") ?? "auto"
        )

        requestToken += 1
        let token = requestToken
        Task {
            let result = await provider.suggest(for: snapshot)
            await MainActor.run {
                if token == self.requestToken { self.consider(result, from: snapshot) }
            }
        }
    }

    /// Smooths the output: a suggestion is held for at least a second unless the scene changes a lot.
    private func consider(_ new: Suggestion, from snapshot: SceneSnapshot) {
        let now = Date()
        let changedALot: Bool
        if let last = lastAcceptedSnapshot {
            changedALot = abs(snapshot.sceneEV - last.sceneEV) > Tuning.sceneChangeEV
                || snapshot.frame.faces.count != last.frame.faces.count
                || abs(snapshot.frame.motion - last.frame.motion) > Tuning.sceneChangeMotion
        } else {
            changedALot = true
        }
        guard suggestion == nil || changedALot || now.timeIntervalSince(lastAccepted) >= Tuning.holdSeconds else { return }
        guard new != suggestion else { return }

        let previous = suggestion
        suggestion = new
        lastAccepted = now
        lastAcceptedSnapshot = snapshot

        if UserDefaults.standard.bool(forKey: "autoApply") {
            if let previous, new.sameExposure(as: previous) { return }
            camera?.apply(new, includeLens: false)
        }
    }
}
