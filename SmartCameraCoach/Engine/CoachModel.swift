import Combine
import Foundation

/// Glue between the camera, the analyzer, the motion sensor and the engine.
/// Everything here runs on the main queue.
final class CoachModel: ObservableObject {

    @Published private(set) var suggestion: Suggestion?

    let motion = MotionSensor()
    private weak var camera: CameraManager?
    private let provider: SuggestionProvider = RuleBasedProvider()

    private var smoothedEV: Double?
    private var lastAccepted = Date.distantPast
    private var lastAcceptedSnapshot: SceneSnapshot?
    private var requestToken = 0

    func attach(_ camera: CameraManager) {
        self.camera = camera
        camera.analyzer.onStats = { [weak self] stats in
            DispatchQueue.main.async { self?.ingest(stats) }
        }
        motion.start()
    }

    func stop() {
        motion.stop()
    }

    func resume() {
        motion.start()
    }

    // MARK: - Actions

    /// Applies the current suggestion once (Apply button).
    func applyNow() {
        guard let suggestion, let camera else { return }
        camera.apply(suggestion, includeLens: true)
    }

    /// Called when Auto is switched on: apply right away, exposure only.
    func applyExposureNow() {
        guard let suggestion, let camera else { return }
        camera.apply(suggestion, includeLens: false)
    }

    func resetToAuto() {
        camera?.resetToAutoExposure()
    }

    // MARK: - Pipeline

    private func ingest(_ stats: FrameStats) {
        guard let camera, let state = camera.deviceState() else { return }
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

        let m = motion.sample()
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

        if UserDefaults.standard.bool(forKey: "autoApply"),
           previous == nil || !new.sameExposure(as: previous!) {
            camera?.apply(new, includeLens: false)
        }
    }
}
