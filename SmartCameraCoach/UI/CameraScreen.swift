import PhotosUI
import SwiftUI
import UIKit

/// Camera screen, laid out like the iPhone Camera app: status row at the top,
/// coach card, live preview with the framing guide, lens row, then the last
/// photo, the shutter and the controls button. The controls open as a panel.
struct CameraScreen: View {
    @StateObject private var camera = CameraManager()
    @StateObject private var coach = CoachModel()
    @StateObject private var review = ShotReview()
    @StateObject private var voice = VoiceCoach()
    @StateObject private var style = StyleProfile()
    /// Measurements of the newest photo, saved with the user's 👍/👎.
    @State private var pendingSample: StyleProfile.Sample?
    @State private var rating: Bool?
    @AppStorage("voiceShutter") private var voiceShutter = false
    @State private var showReview = false
    @State private var referenceItem: PhotosPickerItem?
    @State private var referenceImage: UIImage?
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage("autoApply") private var autoApply = false
    @AppStorage("showGrid") private var showGrid = true
    @AppStorage("showGuide") private var showGuide = true
    @AppStorage("showHistogram") private var showHistogram = false
    @AppStorage("flash") private var flash = "off"
    @AppStorage("timer") private var timer = 0
    @AppStorage("format") private var format = "heif-12"
    @AppStorage("language") private var language = "en"
    @AppStorage("aspect") private var aspect = "4:3"
    @AppStorage("scene") private var scene = "auto"

    @State private var flashVisible = false
    @State private var showSettings = false
    @State private var panelOpen = false
    @State private var panelControl: ControlKind?
    @State private var focusPoint: CGPoint?
    @State private var focusToken = 0
    @State private var dragBias: Float?
    @State private var dragStartBias: Float = 0
    @State private var countdown: Int?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Like the Camera app: controls on black above and below a 4:3 picture,
            // so what you see is exactly the photo you get.
            VStack(spacing: 0) {
                VStack(spacing: 6) {
                    statusRow
                    CoachCard(coach: coach, camera: camera) { kind in openPanel(kind) }
                }
                .padding(.bottom, 8)
                .zIndex(1)

                viewfinder

                Spacer(minLength: 6)
                if showGuide && !panelOpen {
                    guideLine
                        .frame(height: 60)
                }
                Spacer(minLength: 6)
                if !panelOpen {
                    lensSelector
                        .padding(.bottom, 4)
                }
                bottomBar
                    .padding(.bottom, 8)
            }

            if panelOpen {
                VStack {
                    Spacer()
                    ControlPanel(camera: camera, coach: coach, selected: $panelControl,
                                 onClose: closePanel,
                                 onSettings: { showSettings = true })
                        .padding(.bottom, 110)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: panelOpen)
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
        .sheet(isPresented: $showReview) {
            ReviewSheet(review: review, style: style, rating: rating) { liked in
                guard var sample = pendingSample else { return }
                if rating == nil {
                    sample.liked = liked
                    style.add(sample)
                } else {
                    style.rateLast(liked: liked)
                }
                rating = liked
            }
        }
        .onChange(of: camera.lastCapture) { _, image in
            guard let image else { return }
            let facts = SceneFacts.describe(stats: coach.lastStats, view: coach.lastView,
                                            sceneEV: coach.currentSceneEV, taste: style.summary())
            review.review(image, facts: facts)
            rating = nil
            if let m = StyleProfile.measure(image) {
                pendingSample = StyleProfile.Sample(
                    liked: true, brightness: m.brightness, contrast: m.contrast,
                    warmth: m.warmth, saturation: m.saturation,
                    lens: Double(camera.displayZoom), tilt: 0,
                    fill: coach.lastView?.subjectFill ?? 0, clutter: coach.lastView?.clutter ?? 0)
            }
        }
        .onAppear { coach.tasteSummary = { [style] in style.summary() } }
        .onChange(of: referenceItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    referenceImage = image
                }
                referenceItem = nil
            }
        }
        .onAppear {
            coach.attach(camera)
            camera.start()
            voice.onShutter = {
                if camera.status == .running && countdown == nil { takePhoto() }
            }
            voice.startListening()
        }
        .onDisappear {
            camera.stop()
            coach.stop()
            voice.stopListening()
        }
        .onChange(of: voiceShutter) { _, isOn in
            if isOn { voice.startListening() } else { voice.stopListening() }
        }
        .onChange(of: coach.scanState) { _, state in
            if state == .locked, let plan = coach.plan {
                voice.say(plan.tip, english: true)
            }
        }
        .onChange(of: coach.allAligned) { _, aligned in
            if aligned { voice.say(tr("Lined up, take the photo", "مضبوطة، صوّر")) }
        }
        .onChange(of: coach.warnings) { _, warnings in
            if let first = warnings.first { voice.say(Self.warningText(first)) }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                camera.start()
                coach.resume()
                voice.startListening()
            case .background:
                camera.stop()
                coach.stop()
                voice.stopListening()
            default: break
            }
        }
        .onChange(of: camera.captureCount) { _, _ in
            if coach.scanState == .locked {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { coach.endScan() }
            }
            withAnimation(.easeIn(duration: 0.04)) { flashVisible = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                withAnimation(.easeOut(duration: 0.2)) { flashVisible = false }
            }
        }
        .onChange(of: autoApply) { _, isOn in
            if isOn { coach.applyExposureNow() }
        }
    }

    // MARK: - Guide

    /// The one line under the picture: what to do next.
    @ViewBuilder
    private var guideLine: some View {
        switch coach.scanState {
        case .idle:
            Text(coach.scanFailed
                 ? tr("Nothing clear found. Try again closer.", "ما لقيت شي واضح. جرّب مرة ثانية وقرّب.")
                 : tr("Tap ✨ to find your shot", "اضغط ✨ عشان يدوّر لك أحلى لقطة"))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white.opacity(0.65))
        case .searching:
            HStack(spacing: 8) {
                ProgressView().tint(.yellow)
                Text(tr("Finding your shot…", "يدوّر على أحلى لقطة…"))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.yellow)
            }
        case .coaching:
            // No step-by-step coaching any more: the yellow frame is the whole guide.
            EmptyView()
        case .locked:
            VStack(spacing: 4) {
                GuidePills(coach: coach)
                if let plan = coach.plan {
                    Text(Self.planLine(plan))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 16)
                }
            }
        }
    }

    /// Top-left of the picture while a frame is locked: what was found, and "Ready".
    @ViewBuilder
    private var subjectChip: some View {
        if coach.scanState == .locked || coach.scanState == .coaching {
            VStack {
                HStack(spacing: 6) {
                    Text(GuidePills.displayLabel(coach.subjectLabel))
                        .foregroundStyle(.white)
                    if coach.scanState == .locked && coach.allAligned {
                        Text(tr("Ready", "جاهز")).foregroundStyle(.yellow)
                    }
                    Spacer(minLength: 0)
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.black.opacity(0.5)))
                .fixedSize()
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer()
            }
            .padding(10)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    // MARK: - Viewfinder

    /// The live picture at the photo's own 3:4 shape, with the guides on top.
    private var viewfinder: some View {
        ZStack {
            CameraPreview(session: camera.session, onTap: { point, devicePoint in
                if panelOpen { closePanel(); return }
                camera.focus(at: devicePoint)
                coach.userTappedFocus()
                showFocusBox(at: point)
            }, onVerticalDrag: { phase, distance in
                exposureDrag(phase, distance)
            }, onLongPress: { point, devicePoint in
                if panelOpen { closePanel(); return }
                camera.lockFocusExposure(at: devicePoint)
                coach.userTappedFocus()
                showFocusBox(at: point)
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            })

            if let referenceImage {
                // The photo you want to copy, faint over the live view: line them up.
                Image(uiImage: referenceImage)
                    .resizable()
                    .scaledToFill()
                    .opacity(0.32)
                    .allowsHitTesting(false)
            }

            if aspect != "4:3" { AspectMask(aspect: aspect) }
            if showGrid { GridOverlay() }
            LevelIndicator(motion: coach.motion)
            if showGuide { AimGuide(coach: coach) }

            if let focusPoint {
                FocusExposureBox(point: focusPoint, bias: displayedBias)
                    .allowsHitTesting(false)
                    .transition(.scale(scale: 1.3).combined(with: .opacity))
            }

            if showGuide { subjectChip }

            VStack(spacing: 6) {
                if camera.aeafLocked {
                    Text(tr("AE/AF LOCK", "قفل التركيز والتعريض"))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.yellow))
                }
                Spacer()
                if let warning = coach.warnings.first {
                    Label(Self.warningText(warning), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.orange))
                        .padding(.bottom, 10)
                }
            }
            .padding(.top, 10)
            .allowsHitTesting(false)
            .animation(.easeOut(duration: 0.2), value: coach.warnings)
            .animation(.easeOut(duration: 0.2), value: camera.aeafLocked)

            if showHistogram && coach.scanState != .locked {
                VStack {
                    HStack {
                        HistogramView(bins: coach.histogram)
                        Spacer()
                    }
                    Spacer()
                }
                .padding(10)
                .allowsHitTesting(false)
            }

            statusMessage

            if let toast = camera.toast {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.subheadline.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.black.opacity(0.6), in: Capsule())
                        .padding(12)
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }

            Color.black
                .opacity(flashVisible ? 0.85 : 0)
                .allowsHitTesting(false)

            if let countdown {
                Text("\(countdown)")
                    .font(.system(size: 120, weight: .thin, design: .rounded))
                    .foregroundStyle(.white)
                    .shadow(radius: 8)
                    .allowsHitTesting(false)
            }
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipped()
        .animation(.easeInOut(duration: 0.2), value: camera.toast)
    }

    // MARK: - Focus square and exposure

    /// The square shows where the camera focuses and meters. The sun beside it
    /// follows a vertical drag on the picture: up is brighter, down is darker.
    private static let pointsPerEV: Float = 28

    /// What the sun shows: the value being dragged, otherwise the camera's own.
    private var displayedBias: Float {
        if let dragBias { return dragBias }
        guard let live = camera.live else { return 0 }
        return live.isCustom ? 0 : live.bias
    }

    private func showFocusBox(at point: CGPoint) {
        dragBias = nil
        withAnimation(.easeOut(duration: 0.15)) { focusPoint = point }
        keepFocusBox()
    }

    /// Keeps the square on screen for a few seconds after the last touch.
    private func keepFocusBox() {
        focusToken += 1
        let token = focusToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            guard token == focusToken, !camera.aeafLocked else { return }
            withAnimation(.easeOut(duration: 0.3)) { focusPoint = nil }
        }
    }

    private func exposureDrag(_ phase: CameraPreview.DragPhase, _ distance: CGFloat) {
        guard focusPoint != nil, !panelOpen, let live = camera.live else { return }
        switch phase {
        case .began:
            dragStartBias = displayedBias
            dragBias = dragStartBias
        case .changed:
            let low = max(live.biasRange.lowerBound, -FocusExposureBox.evLimit)
            let high = min(live.biasRange.upperBound, FocusExposureBox.evLimit)
            let raw = dragStartBias - Float(distance) / Self.pointsPerEV
            let value = (min(max(raw, low), high) * 10).rounded() / 10
            if value != dragBias {
                dragBias = value
                coach.setEV(value)
            }
        case .ended:
            break
        }
        keepFocusBox()
    }

    // MARK: - Panel

    private func openPanel(_ kind: ControlKind?) {
        panelControl = kind
        panelOpen = true
    }

    private func closePanel() {
        panelOpen = false
        panelControl = nil
    }

    // MARK: - Top

    /// Like the Camera app's top row: flash, timer, EV, format. Each opens its control.
    private var statusRow: some View {
        HStack(spacing: 20) {
            Button { openPanel(.flash) } label: {
                Image(systemName: flash == "on" ? "bolt.fill" : (flash == "auto" ? "bolt.badge.automatic.fill" : "bolt.slash.fill"))
                    .font(.system(size: 18))
                    .foregroundStyle(flash == "off" ? Color.white : Color.yellow)
            }
            if scene != "auto" {
                Button { openPanel(.scene) } label: {
                    Label(Self.sceneName(scene), systemImage: "sparkles")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.yellow)
                }
            } else if let detected = coach.detectedScene {
                Button { openPanel(.scene) } label: {
                    Label(Self.sceneName(detected), systemImage: "sparkles")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            if aspect != "4:3" {
                Button { openPanel(.aspect) } label: {
                    Text(aspect).font(.system(size: 14, weight: .semibold)).foregroundStyle(.yellow)
                }
            }
            if timer > 0 {
                Button { openPanel(.timer) } label: {
                    Label("\(timer)s", systemImage: "timer")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.yellow)
                }
            }
            if let live = camera.live, !live.isCustom, abs(live.bias) > 0.05 {
                Button { openPanel(.exposure) } label: {
                    VStack(spacing: 0) {
                        Text(String(format: "%+.1f", live.bias)).font(.system(size: 16, weight: .semibold, design: .rounded))
                        Text("EV").font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(.yellow)
                }
            }
            if referenceImage != nil {
                Button { referenceImage = nil } label: {
                    Image(systemName: "photo.badge.checkmark")
                        .font(.system(size: 18))
                        .foregroundStyle(.yellow)
                }
                .accessibilityLabel(tr("Remove reference photo", "شيل الصورة المرجعية"))
            } else {
                PhotosPicker(selection: $referenceItem, matching: .images) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.system(size: 17))
                        .foregroundStyle(.white)
                }
                .accessibilityLabel(tr("Copy a photo you like", "قلّد صورة تعجبك"))
            }
            Button { openPanel(.format) } label: {
                let label = camera.formatOptions.first(where: { $0.id == format })?.label ?? "HEIF 12"
                let parts = label.split(separator: " ")
                VStack(spacing: -1) {
                    Text(String(parts.first ?? "HEIF")).font(.system(size: 15, weight: .semibold))
                    Text(String(parts.last ?? "12")).font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(.white)
            }
            Button {
                if panelOpen { closePanel() } else { openPanel(nil) }
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(panelOpen ? Color.yellow : Color.white)
            }
            .accessibilityLabel(tr("Camera controls", "أدوات الكاميرا"))
        }
        .frame(height: 36)
        .shadow(color: .black.opacity(0.5), radius: 2)
    }

    @ViewBuilder
    private var statusMessage: some View {
        switch camera.status {
        case .unauthorized:
            VStack(spacing: 12) {
                Text(tr("Camera access is off.", "الوصول للكاميرا مقفل."))
                    .font(.headline)
                Text(tr("Turn it on in Settings to use Camera Coach.", "شغّله من الإعدادات عشان تستخدم البرنامج."))
                    .font(.subheadline)
                Button(tr("Open Settings", "افتح الإعدادات")) {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .padding()
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            .padding()
        case .failed(let message):
            Text(message)
                .font(.subheadline)
                .padding()
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                .padding()
        case .idle, .running:
            EmptyView()
        }
    }

    // MARK: - Bottom

    /// Camera-app style lens row: ".5  1×  2  4  8", the active one in a dark circle.
    private var lensSelector: some View {
        HStack(spacing: 6) {
            ForEach(camera.availableZoomStops, id: \.self) { stop in
                let selected = abs(camera.displayZoom - stop) < 0.05
                Button {
                    camera.setDisplayZoom(stop)
                } label: {
                    Text(selected ? Self.label(for: stop) + "×" : Self.label(for: stop))
                        .font(.system(size: selected ? 15 : 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(selected ? Color.yellow : Color.white)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(Color.black.opacity(selected ? 0.55 : 0)))
                }
                .accessibilityLabel("\(Self.label(for: stop)) zoom")
            }
        }
        .shadow(color: .black.opacity(0.5), radius: 2)
    }

    private var bottomBar: some View {
        HStack {
            Button {
                if let url = URL(string: "photos-redirect://") { UIApplication.shared.open(url) }
            } label: {
                Group {
                    if let photo = camera.lastPhoto {
                        Image(uiImage: photo).resizable().scaledToFill()
                    } else {
                        Color.white.opacity(0.12)
                    }
                }
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.6), lineWidth: 1.5))
            }
            .overlay(alignment: .topTrailing) {
                if review.latest != nil {
                    Button { showReview = true } label: {
                        Group {
                            if review.isWorking {
                                ProgressView().tint(.black).scaleEffect(0.6)
                            } else if let score = review.score {
                                Text("\(score)").font(.system(size: 13, weight: .heavy, design: .rounded))
                            } else {
                                Image(systemName: "sparkles").font(.system(size: 11, weight: .bold))
                            }
                        }
                        .foregroundStyle(.black)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.yellow))
                    }
                    .offset(x: 10, y: -10)
                    .accessibilityLabel(tr("Photo review", "تقييم الصورة"))
                }
            }
            .frame(maxWidth: .infinity)

            shutterButton
                .frame(maxWidth: .infinity)

            Button {
                if coach.scanState == .idle {
                    review.beginSession()
                    coach.startScan()
                } else {
                    coach.endScan()
                }
            } label: {
                let idle = coach.scanState == .idle
                Image(systemName: idle ? "sparkles" : "xmark")
                    .font(.system(size: idle ? 22 : 18, weight: .semibold))
                    .foregroundStyle(idle ? Color.black : Color.white)
                    .frame(width: 54, height: 54)
                    .background(Circle().fill(idle ? Color.yellow : Color.white.opacity(0.15)))
            }
            .accessibilityLabel(coach.scanState == .idle ? tr("Find my shot", "دوّر لي لقطة") : tr("Cancel", "إلغاء"))
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 12)
    }

    private var shutterButton: some View {
        Button {
            takePhoto()
        } label: {
            ZStack {
                Circle()
                    .strokeBorder(Color.white, lineWidth: 4)
                    .frame(width: 80, height: 80)
                Circle()
                    .fill(Color.white)
                    .frame(width: 66, height: 66)
            }
        }
        .buttonStyle(ShutterButtonStyle())
        .disabled(camera.status != .running || countdown != nil)
        .opacity(camera.status == .running ? 1 : 0.4)
        .accessibilityLabel("Take photo")
    }

    private func takePhoto() {
        guard timer > 0 else {
            camera.capturePhoto()
            return
        }
        let seconds = timer
        Task { @MainActor in
            for remaining in stride(from: seconds, to: 0, by: -1) {
                countdown = remaining
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            countdown = nil
            camera.capturePhoto()
        }
    }

    /// The photographer's tip, plus the one thing stealing attention, if any.
    static func planLine(_ plan: ShotPlan) -> String {
        var text = plan.tip
        if plan.verdict == .keep { text = "Good framing. " + text }
        let distraction = plan.distraction.trimmingCharacters(in: .whitespacesAndNewlines)
        if !distraction.isEmpty, plan.background == .competes {
            text += tr(" · Move the \(distraction) out of the frame", " · شيل \(distraction) من الكادر")
        }
        return text
    }

    static func warningText(_ warning: CoachModel.ShotWarning) -> String {
        switch warning {
        case .shake: return tr("Hold still, the photo will blur", "ثبّت يدك، الصورة بتطلع مهزوزة")
        case .highlights: return tr("Bright area burning: drag the sun down", "فيه منطقة محترقة: نزّل الشمس شوي")
        case .backlit: return tr("Light is behind the subject", "الضوء ورا الموضوع")
        case .tooDark: return tr("Too dark: rest the phone on something", "المكان مظلم: سند الجوال على شي")
        }
    }

    private static func sceneName(_ id: String) -> String {
        switch id {
        case "coffee": return tr("Coffee", "قهوة")
        case "portrait": return tr("Portrait", "بورتريه")
        case "kids": return tr("Kids", "أطفال")
        default: return ""
        }
    }

    private static func label(for stop: CGFloat) -> String {
        stop < 1 ? ".5" : "\(Int(stop))"
    }
}

/// Slight shrink while pressed, like the system Camera app.
private struct ShutterButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}
