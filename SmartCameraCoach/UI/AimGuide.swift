import SwiftUI

/// The angle guide: a yellow phone-shaped target frame where the picture should
/// be centred, a crosshair at the current centre, and a dashed line between them.
/// Move the phone until the crosshair is inside the frame: it turns green.
/// A pill under it says how far to tilt the phone up or down.
struct AimGuide: View {
    @ObservedObject var coach: CoachModel
    @AppStorage("language") private var language = "en"

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            if let aim = coach.aim {
                let target = Self.toScreen(aim, in: size)
                let color = coach.aimAligned ? Color.green : Color.yellow
                let boxWidth = size.width * 0.22
                let boxHeight = boxWidth * size.height / max(size.width, 1)

                ZStack {
                    if !coach.aimAligned {
                        Path { path in
                            path.move(to: center)
                            path.addLine(to: target)
                        }
                        .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [5, 7]))
                    }

                    RoundedRectangle(cornerRadius: 18)
                        .stroke(color, lineWidth: 4)
                        .frame(width: boxWidth, height: boxHeight)
                        .shadow(color: .black.opacity(0.4), radius: 3)
                        .position(target)

                    crosshair(color: coach.aimAligned ? .green : .white)
                        .position(center)

                    VStack(spacing: 6) {
                        if coach.allAligned {
                            pill(text: tr("Perfect, take the photo", "ممتاز، صوّر"),
                                 systemImage: "checkmark.circle.fill", color: .green)
                        } else {
                            if !coach.aimAligned {
                                pill(text: tr("Move the + into the frame", "حرّك علامة + داخل الإطار"),
                                     systemImage: "scope", color: .yellow)
                            }
                            if let delta = coach.tiltDelta, abs(delta) > Tuning.tiltTolerance {
                                let degrees = Int(abs(delta).rounded())
                                pill(text: delta > 0
                                        ? tr("Tilt down \(degrees)°", "ميّل للأسفل \(degrees)°")
                                        : tr("Tilt up \(degrees)°", "ميّل للأعلى \(degrees)°"),
                                     systemImage: delta > 0 ? "arrow.down" : "arrow.up",
                                     color: .yellow)
                            }
                        }
                    }
                    .position(x: center.x, y: size.height * 0.62)
                }
                .animation(.linear(duration: 0.15), value: aim)
                .animation(.easeOut(duration: 0.2), value: coach.aimAligned)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private func crosshair(color: Color) -> some View {
        ZStack {
            Rectangle().frame(width: 26, height: 3)
            Rectangle().frame(width: 3, height: 26)
        }
        .foregroundStyle(color)
        .shadow(color: .black.opacity(0.5), radius: 2)
    }

    private func pill(text: String, systemImage: String, color: Color) -> some View {
        Label(text, systemImage: systemImage)
            .font(.footnote.weight(.bold))
            .foregroundStyle(.black)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(color))
    }

    /// The preview fills the screen with a 3:4 portrait image (aspect fill),
    /// so the sides of the image are cropped. Map image points to screen points.
    static func toScreen(_ point: CGPoint, in size: CGSize) -> CGPoint {
        let scale = max(size.width / 3, size.height / 4)
        let imageWidth = 3 * scale
        let imageHeight = 4 * scale
        return CGPoint(x: (size.width - imageWidth) / 2 + point.x * imageWidth,
                       y: (size.height - imageHeight) / 2 + point.y * imageHeight)
    }
}
