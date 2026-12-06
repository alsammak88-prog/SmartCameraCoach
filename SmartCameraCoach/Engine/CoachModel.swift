import Combine
import CoreGraphics
import Foundation
import UIKit

/// Glue between the camera, the analyzer, the motion sensor and the engine.
/// Everything here runs on the main queue.
final class CoachModel: ObservableObject {

    @Published private(set) var suggestion: Suggestion?
    /// Where the picture's centre should go (normalised image point), nil when there is no subject.
    @Published private(set) var aim: CGPoint?
    @Published private(set) var aimAligned = false
    /// Current elevation minus the target elevation, in degrees (positive: tilt down).
    @Published private(set) var tiltDelta: Double?
    @Published private(set) var allAligned = false

    let motion = MotionSensor()
    private weak var camera: CameraManager?
    private let provider: SuggestionProvider = RuleBasedProvider()

    private var smoothedEV: Double?
    private var lastAccepted = Date.distantPast
    private var lastAcceptedSnapshot: SceneSnapshot?
    private var requestToken = 0
    private var previousDesired: CGPoint?
    private var aimMisses = 0

    func attach(_ camera: CameraManager) {
        self.camera = camera
        camera.analyzer.onStats = { [weak self] stats in
            DispatchQueue.main.async { self?.ingest(stats) }
        }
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

    // Manual changes from the chips. They switch Auto off so it does not undo them.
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

    // MARK: - Pipeline

    private func ingest(_ stats: FrameStats) {
        guard let camera, let state = camera.deviceState() else { return }
        camera.refreshLive(state)

        let m = motion.sample()
        updateAim(stats, elevation: m.elevationDegrees)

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
            advanced: UserDefaults.standard.string(forKey: "tipDetail") == "advanced"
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

    private func updateAim(_ stats: FrameStats, elevation: Double) {
        guard let result = Composer.compose(stats, previousDesired: previousDesired) else {
            aimMisses += 1
            if aimMisses >= Tuning.aimMissesToHide && aim != nil {
                aim = nil
                tiltDelta = nil
                aimAligned = false
                allAligned = false
                previousDesired = nil
            }
            return
        }
        aimMisses = 0
        previousDesired = result.desired

        let raw = result.aim
        let k = Tuning.aimSmoothing
        let point = aim.map { CGPoint(x: $0.x + (raw.x - $0.x) * k, y: $0.y + (raw.y - $0.y) * k) } ?? raw
        aim = point

        let distance = hypot(point.x - 0.5, point.y - 0.5)
        let positionOK = distance < (aimAligned ? Tuning.aimRelease : Tuning.aimTolerance)
        if positionOK != aimAligned { aimAligned = positionOK }

        var delta: Double?
        if let target = result.tilt,
           !(target == Tuning.objectTilt && elevation < Tuning.flatLayElevation) {
            delta = elevation - target
        }
        tiltDelta = delta
        let tiltOK = delta.map { abs($0) <= Tuning.tiltTolerance } ?? true

        let all = positionOK && tiltOK
        if all && !allAligned {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        if all != allAligned { allAligned = all }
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
