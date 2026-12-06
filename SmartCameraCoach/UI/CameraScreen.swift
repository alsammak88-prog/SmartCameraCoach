import SwiftUI
import UIKit

/// Camera screen: live preview, status message, lens selector, shutter.
/// The suggestion card and overlays arrive in later steps (spec section 4).
struct CameraScreen: View {
    @StateObject private var camera = CameraManager()
    @Environment(\.scenePhase) private var scenePhase
    @State private var flashVisible = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            CameraPreview(session: camera.session)
                .ignoresSafeArea()

            Color.black
                .opacity(flashVisible ? 0.85 : 0)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            VStack {
                if let toast = camera.toast {
                    Text(toast)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.top, 60)
                        .transition(.opacity)
                }
                Spacer()
                statusMessage
                lensSelector
                    .padding(.bottom, 20)
                shutterButton
                    .padding(.bottom, 36)
            }
            .animation(.easeInOut(duration: 0.2), value: camera.toast)
        }
        .onChange(of: camera.captureCount) { _, _ in
            withAnimation(.easeIn(duration: 0.04)) { flashVisible = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                withAnimation(.easeOut(duration: 0.2)) { flashVisible = false }
            }
        }
        .onAppear { camera.start() }
        .onDisappear { camera.stop() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: camera.start()
            case .background: camera.stop()
            default: break
            }
        }
    }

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
