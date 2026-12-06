import SwiftUI
import UIKit

/// First-build camera screen: live preview, status message, lens selector.
/// The suggestion card, overlays and shutter arrive in later steps (spec section 4).
struct CameraScreen: View {
    @StateObject private var camera = CameraManager()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            CameraPreview(session: camera.session)
                .ignoresSafeArea()

            VStack {
                Spacer()
                statusMessage
                lensSelector
                    .padding(.bottom, 32)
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
