import SwiftUI
import UIKit

/// Camera screen: live preview, overlays, suggestion card, lens selector,
/// Apply and Auto buttons, shutter (spec section 4).
struct CameraScreen: View {
    @StateObject private var camera = CameraManager()
    @StateObject private var coach = CoachModel()
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage("autoApply") private var autoApply = false
    @AppStorage("showGrid") private var showGrid = true
    @AppStorage("language") private var language = "en"

    @State private var flashVisible = false
    @State private var showSettings = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            CameraPreview(session: camera.session)
                .ignoresSafeArea()

            if showGrid { GridOverlay() }
            LevelIndicator(motion: coach.motion)
            AimGuide(coach: coach)

            Color.black
                .opacity(flashVisible ? 0.85 : 0)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            VStack(spacing: 8) {
                SuggestionCard(coach: coach, camera: camera) { showSettings = true }
                    .padding(.top, 8)
                if let toast = camera.toast {
                    Text(toast)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .transition(.opacity)
                }
                Spacer()
                statusMessage
                lensSelector
                    .padding(.bottom, 12)
                bottomRow
                    .padding(.bottom, 28)
            }
            .animation(.easeInOut(duration: 0.2), value: camera.toast)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(camera: camera)
        }
        .onAppear {
            coach.attach(camera)
            camera.start()
        }
        .onDisappear {
            camera.stop()
            coach.stop()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                camera.start()
                coach.resume()
            case .background:
                camera.stop()
                coach.stop()
            default: break
            }
        }
        .onChange(of: camera.captureCount) { _, _ in
            withAnimation(.easeIn(duration: 0.04)) { flashVisible = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                withAnimation(.easeOut(duration: 0.2)) { flashVisible = false }
            }
        }
        .onChange(of: autoApply) { _, isOn in
            if isOn { coach.applyExposureNow() }
        }
    }

    // MARK: - Pieces

    @ViewBuilder
    private var statusMessage: some View {
        switch camera.status {
        case .unauthorized:
            VStack(spacing: 12) {
                Text("Camera access is off.")
                    .font(.headline)
                Text("Turn it on in Settings to use Camera Coach.")
                    .font(.subheadline)
                Button("Open Settings") {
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

    private var bottomRow: some View {
        HStack {
            sideButton(title: tr("Auto", "تلقائي"),
                       systemImage: autoApply ? "wand.and.stars" : "wand.and.stars.inverse",
                       highlighted: autoApply) {
                autoApply.toggle()
            }
            .frame(maxWidth: .infinity)

            shutterButton
                .frame(maxWidth: .infinity)

            sideButton(title: tr("Apply", "تطبيق"),
                       systemImage: "checkmark.circle.fill",
                       highlighted: false) {
                coach.applyNow()
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 12)
    }

    private func sideButton(title: String, systemImage: String, highlighted: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 22, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(highlighted ? Color.black : Color.white)
            .frame(width: 66, height: 56)
            .background(RoundedRectangle(cornerRadius: 14)
                .fill(highlighted ? Color.yellow : Color.black.opacity(0.45)))
        }
        .disabled(coach.suggestion == nil)
        .opacity(coach.suggestion == nil ? 0.4 : 1)
    }

    private var shutterButton: some View {
        Button {
            camera.capturePhoto()
        } label: {
            ZStack {
                Circle()
                    .strokeBorder(Color.white, lineWidth: 4)
                    .frame(width: 78, height: 78)
                Circle()
                    .fill(Color.white)
                    .frame(width: 64, height: 64)
            }
        }
        .buttonStyle(ShutterButtonStyle())
        .disabled(camera.status != .running)
        .opacity(camera.status == .running ? 1 : 0.4)
        .accessibilityLabel("Take photo")
    }

    private var lensSelector: some View {
        HStack(spacing: 10) {
            ForEach(camera.availableZoomStops, id: \.self) { stop in
                let selected = abs(camera.displayZoom - stop) < 0.05
                Button {
                    camera.setDisplayZoom(stop)
                } label: {
                    Text(Self.label(for: stop))
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(selected ? Color.yellow : Color.white)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(Color.black.opacity(selected ? 0.7 : 0.4)))
                }
                .accessibilityLabel("\(Self.label(for: stop)) zoom")
            }
        }
        .padding(6)
        .background(Capsule().fill(Color.black.opacity(0.3)))
    }

    private static func label(for stop: CGFloat) -> String {
        stop < 1 ? ".5" : "\(Int(stop))x"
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
