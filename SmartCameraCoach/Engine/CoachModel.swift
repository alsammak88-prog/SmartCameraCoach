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
    /// What still keeps the shot from being good, even when the frame is lined up.
    @Published private(set) var problems: [ShotProblem] = []
    /// Rough 0 to 100 rating of the current view.
    @Published private(set) var shotScore: Int?
    /// Scene found automatically ("coffee", "portrait") when the scene picker is on Auto.
    @Published private(set) var detectedScene: String?

    /// Scan flow: idle (no frame), searching ("Finding your shot"), locked (frame fixed on the scene).
    enum ScanState { case idle, searching, coaching, locked }
    @Published private(set) var scanState: ScanState = .idle
    /// What the scan found, e.g. "coffee", "person". Nil when nothing useful was named.
    @Published private(set) var subjectLabel: String?
    @Published private(set) var scanFailed = false
    private var scanToken = 0
    private var autoZoomed = false

    /// The on-device photographer's plan, and the step being worked on.
    @Published private(set) var plan: ShotPlan?
    @Published private(set) var stepIndex = 0
    /// True while the current step can't be measured, so the user taps "Done".
    @Published private(set) var stepNeedsConfirm = false
    private var awaitingPlan = false
    private var planTilt: Double?
    private var stepGoodSince: Date?
    private var lastFill: Double = 0

    enum ShotProblem: String {
        case busyBackground, tooManyThings, subjectSmall, weakShot
    }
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

    // MARK: - Scan

    /// The ✨ button: look at the scene once and lock a target frame on it.
    func startScan() {
        clearFraming()
        subjectLabel = nil
        scanFailed = false
        autoZoomed = false
        plan = nil
        planTilt = nil
        stepIndex = 0
        stepNeedsConfirm = false
        scanState = .searching
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        scanToken += 1
        let token = scanToken
        awaitingPlan = Photographer.isAvailable
        if awaitingPlan { askPhotographer(token: token) }
        let timeout = awaitingPlan ? Tuning.photographerTimeout : Tuning.scanTimeout
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, token == self.scanToken, self.scanState == .searching else { return }
            if self.awaitingPlan {
                // The model is slow or failed: carry on with the rules.
                self.awaitingPlan = false
                return
            }
            self.scanState = .idle
            self.scanFailed = true
        }
    }

    /// Sends one camera frame to the on-device photographer.
    private func askPhotographer(token: Int) {
        framer.snapshot { [weak self] image in
            guard let self, token == self.scanToken else { return }
            guard let image else { self.awaitingPlan = false; return }
            let m = self.motion.sample()
            let zoom = Double(self.camera?.displayZoom ?? 1)
            let arabic = UserDefaults.standard.string(forKey: "language") == "ar"
            Task {
                let result = await Photographer.plan(for: image, elevation: m.elevationDegrees, zoom: zoom, arabic: arabic)
                await MainActor.run {
                    guard token == self.scanToken, self.scanState == .searching else { return }
                    self.awaitingPlan = false
                    if let result { self.begin(result) }
                }
            }
        }
    }

    private func begin(_ plan: ShotPlan) {
        self.plan = plan
        subjectLabel = plan.subject
        planTilt = Self.tilt(for: plan.height)
        switch plan.kind {
        case .person, .group: detectedScene = "portrait"
        case .child: detectedScene = "kids"
        case .foodOrDrink: detectedScene = "coffee"
        default: break
        }
        // The lens is the photographer's first move, and the app can do it alone.
        if let stop = lensStop(for: plan.lens) {
            autoZoomed = true
            setLens(stop)
        }
        stepIndex = 0
        stepGoodSince = nil
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if plan.steps.isEmpty {
            scanState = .searching      // straight to locking the frame
        } else {
            scanState = .coaching
            stepNeedsConfirm = !Self.measurable(plan.steps[0].action)
        }
    }

    /// "Done" on a step the app can't check by itself.
    func confirmStep() {
        advanceStep()
    }

    private func advanceStep() {
        guard let plan, scanState == .coaching else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        stepIndex += 1
        stepGoodSince = nil
        if stepIndex >= plan.steps.count {
            scanState = .searching      // all steps done: lock the frame on the new view
        } else {
            stepNeedsConfirm = !Self.measurable(plan.steps[stepIndex].action)
        }
    }

    /// Checks the current step with the sensors, about 8 times a second.
    private func checkStep() {
        guard scanState == .coaching, let plan, stepIndex < plan.steps.count else { return }
        let action = plan.steps[stepIndex].action
        let m = motion.sample()
        let good: Bool
        switch action {
        case .lowerPhone, .raisePhone, .tiltUp, .tiltDown:
            let target = planTilt ?? 0
            good = abs(m.elevationDegrees - target) <= Tuning.tiltTolerance
        case .stepCloser:
            good = lastFill >= Tuning.closeEnoughFill
        case .stepBack:
            good = lastFill <= Tuning.farEnoughFill
        case .holdSteady:
            good = m.stillSeconds >= 1
        default:
            return              // the user taps Done
        }
        if good {
            if stepGoodSince == nil { stepGoodSince = Date() }
            if let since = stepGoodSince, Date().timeIntervalSince(since) >= Tuning.stepHold { advanceStep() }
        } else {
            stepGoodSince = nil
        }
    }

    private static func measurable(_ action: ShotAction) -> Bool {
        switch action {
        case .lowerPhone, .raisePhone, .tiltUp, .tiltDown, .stepCloser, .stepBack, .holdSteady: return true
        default: return false
        }
    }

    private static func tilt(for height: ShotHeight) -> Double {
        switch height {
        case .eyeLevel: return 0
        case .chestLevel: return -8
        case .tableLevel: return -10
        case .fromAbove: return -45
        case .straightDown: return -85
        }
    }

    private func lensStop(for lens: ShotLens) -> Double? {
        let wanted: Double
        switch lens {
        case .ultraWide: wanted = 0.5
        case .main: wanted = 1
        case .twoX: wanted = 2
        case .fourX: wanted = 4
        }
        let stops = (camera?.availableZoomStops ?? []).map { Double($0) }
        guard let stop = stops.min(by: { abs(log2($0 / wanted)) < abs(log2($1 / wanted)) }) else { return nil }
        let current = Double(camera?.displayZoom ?? 1)
        return abs(stop - current) < 0.05 ? nil : stop
    }

    /// ✕, or after a photo: drop the frame and wait for the next scan.
    func endScan() {
        scanToken += 1
        scanState = .idle
        subjectLabel = nil
        scanFailed = false
        awaitingPlan = false
        plan = nil
        planTilt = nil
        stepIndex = 0
        stepNeedsConfirm = false
        clearFraming()
    }

    private static let genericLabels: Set<String> = [
        "structure", "wall", "indoor", "outdoor", "interior_room", "room", "material", "textile",
        "wood_processed", "architecture", "floor", "ceiling", "housewares", "machine", "consumer_electronics",
        "adult", "clothing", "screenshot", "document", "paper",
    ]

    private static func label(for subject: Framer.Subject?, labels: [String]) -> String? {
        if subject?.isFace == true { return "person" }
        return labels.first(where: { !genericLabels.contains($0) })?.replacingOccurrences(of: "_", with: " ")
    }

    // MARK: - Framing guide

    private func handleFraming(_ result: Framer.Result) {
        // Problems and focus follow the live view in every state.
        if result.crop != nil {
            judge(result.view, subject: result.subject)
            focusOnSubject(result.subject)
        }
        switch scanState {
        case .idle, .locked, .coaching:
            return          // the frame only changes when a scan asks for it
        case .searching:
            if awaitingPlan { return }      // wait for the photographer first
        }
        guard let crop = result.crop, let state = camera?.live else { return }
        framingMisses = 0
        subject = result.subject
        busyBackground = result.backgroundClutter > 0.45
        if plan == nil {
            subjectLabel = Self.label(for: result.subject, labels: result.view.labels)
        }
        scanState = .locked
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()

        // Field of view at the zoom the frame was taken with.
        let longSide = state.fieldOfView * .pi / 180 * (state.displayZoom / max(result.zoom, 0.1))
        let longClamped = min(max(longSide, 0.05), 2.6)
        let shortSide = 2 * atan(0.75 * tan(longClamped / 2))
        anchor = Anchor(crop: crop, rotationX: result.rotationX, rotationY: result.rotationY,
                        zoom: result.zoom, horizontalFOV: shortSide, verticalFOV: longClamped)
        updateFrameBox()
    }

    /// Rates the whole view with Apple's on-device models and lists what to fix.
    private func judge(_ view: Framer.ViewQuality, subject: Framer.Subject?) {
        lastFill = view.subjectFill
        var found: [ShotProblem] = []
        if view.clutter > Tuning.perfectMaxClutter { found.append(.busyBackground) }
        if view.objects > Tuning.perfectMaxObjects { found.append(.tooManyThings) }
        if let subject, !subject.isFace, view.subjectFill < Tuning.perfectMinFill { found.append(.subjectSmall) }
        if let a = view.aesthetics, a < Tuning.perfectMinAesthetics, found.isEmpty { found.append(.weakShot) }
        if found != problems { problems = found }

        var score = 0.5 + 0.5 * (view.aesthetics ?? 0)
        score -= 0.25 * view.clutter
        score -= 0.05 * Double(max(0, view.objects - Tuning.perfectMaxObjects))
        let rounded = Int((min(1, max(0, score)) * 100).rounded())
        if rounded != shotScore { shotScore = rounded }

        var scene: String?
        if subject?.isFace == true {
            scene = "portrait"
        } else if view.labels.contains(where: { label in Tuning.coffeeLabels.contains(where: { label.contains($0) }) }) {
            scene = "coffee"
        }
        if scene != detectedScene { detectedScene = scene }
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
        problems = []
        shotScore = nil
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

        // When the target is smaller than the view, switch to the lens that fills
        // it once (like the Camera app's lens jump); otherwise ask to step closer.
        zoomHint = nil
        stepCloser = false
        if !filled && distance < 0.12 {
            let wanted = state.displayZoom / Double(max(box.width, 0.05))
            let stops = (camera?.availableZoomStops ?? []).map { Double($0) }
            if let stop = stops.filter({ $0 > state.displayZoom * 1.15 })
                .min(by: { abs(log2($0 / wanted)) < abs(log2($1 / wanted)) }),
               abs(log2(stop / wanted)) < 0.45 {
                if !autoZoomed {
                    autoZoomed = true
                    setLens(stop)
                } else {
                    zoomHint = stop
                }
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
        if let planTilt { target = planTilt }
        tiltTarget = target
        let delta = target.map { m.elevationDegrees - $0 }
        tiltDelta = delta
        let tiltOK = delta.map { abs($0) <= Tuning.tiltTolerance } ?? true

        let all = frameAligned && tiltOK && problems.isEmpty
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
        checkStep()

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

        let picked = UserDefaults.standard.string(forKey: "scene") ?? "auto"
        let sceneForEngine = picked == "auto" ? (detectedScene ?? "auto") : picked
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
            scene: sceneForEngine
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
