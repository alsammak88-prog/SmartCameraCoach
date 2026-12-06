import SwiftUI

/// The framing guide: a yellow phone-shaped frame showing the best framing,
/// a crosshair at the current centre and a dashed line between them.
/// Turn the phone until the + sits in the middle of the frame and zoom until
/// it fills the screen: it turns green.
struct AimGuide: View {
    @ObservedObject var coach: CoachModel

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            if let box = coach.frameBox {
                let rect = Self.toScreen(box, in: size)
                let target = CGPoint(x: rect.midX, y: rect.midY)
                let color = coach.frameAligned ? Color.green : Color.yellow

                ZStack {
                    RoundedRectangle(cornerRadius: min(18, rect.width * 0.08))
                        .stroke(color, lineWidth: coach.frameAligned ? 3 : 2)
                        .frame(width: max(rect.width - 6, 20), height: max(rect.height - 6, 30))
                        .shadow(color: .black.opacity(0.35), radius: 2)
                        .position(target)

                    // Small dot marking the centre of the target.
                    if !coach.frameAligned {
                        Circle()
                            .fill(color)
                            .frame(width: 7, height: 7)
                            .position(target)
                    }

                    crosshair(color: coach.frameAligned ? .green : .white)
                        .position(center)
                }
                .animation(.linear(duration: 0.12), value: box)
                .animation(.easeOut(duration: 0.2), value: coach.frameAligned)
            }
        }
        .allowsHitTesting(false)
    }

    private func crosshair(color: Color) -> some View {
        ZStack {
            Rectangle().frame(width: 18, height: 2)
            Rectangle().frame(width: 2, height: 18)
        }
        .foregroundStyle(color)
        .shadow(color: .black.opacity(0.5), radius: 2)
    }

    /// The preview fills the screen with a 3:4 portrait image (aspect fill),
    /// so the sides of the image are cropped. Map image rectangles to the screen.
    static func toScreen(_ rect: CGRect, in size: CGSize) -> CGRect {
        let scale = max(size.width / 3, size.height / 4)
        let imageWidth = 3 * scale
        let imageHeight = 4 * scale
        let x0 = (size.width - imageWidth) / 2
        let y0 = (size.height - imageHeight) / 2
        return CGRect(x: x0 + rect.minX * imageWidth, y: y0 + rect.minY * imageHeight,
                      width: rect.width * imageWidth, height: rect.height * imageHeight)
    }
}

/// One instruction at a time, under the picture: the most important thing to do next.
struct GuidePills: View {
    @ObservedObject var coach: CoachModel
    @AppStorage("language") private var language = "en"

    var body: some View {
        ZStack {
            if coach.allAligned {
                pill(tr("Perfect, take the photo", "ممتاز، صوّر") + scoreText, "checkmark.circle.fill", .green)
            } else if coach.frameBox != nil {
                if let delta = coach.tiltDelta, abs(delta) > Tuning.tiltTolerance {
                    if delta < 0 {
                        pill(tr("Lower the phone and tilt it up a little", "نزّل الجوال وارفع زاويته شوي"),
                             "arrow.down", .yellow)
                    } else {
                        pill(tr("Raise the phone and tilt it down a little", "ارفع الجوال وميّله لتحت شوي"),
                             "arrow.up", .yellow)
                    }
                } else if let stop = coach.zoomHint {
                    Button {
                        coach.setLens(stop)
                    } label: {
                        pill(tr("Tap to zoom to ", "اضغط للتقريب ") + RuleBasedProvider.lensLabel(stop),
                             "plus.magnifyingglass", .yellow)
                    }
                } else if coach.stepCloser {
                    pill(tr("Step closer", "قرّب شوي"), "figure.walk", .yellow)
                } else if !coach.frameAligned {
                    pill(tr("Turn the phone to bring the + into the frame", "حرّك الجوال لين تدخل + في الإطار"),
                         "scope", .yellow)
                } else if let problem = coach.problems.first {
                    pill(text(for: problem), icon(for: problem), .orange)
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: coach.allAligned)
        .animation(.easeOut(duration: 0.2), value: coach.problems)
    }

    private var scoreText: String {
        coach.shotScore.map { "  \($0)/100" } ?? ""
    }

    private func text(for problem: CoachModel.ShotProblem) -> String {
        switch problem {
        case .busyBackground:
            return tr("Busy background: lower the phone a bit", "الخلفية زحمة: نزّل الجوال شوي")
        case .tooManyThings:
            return tr("Too many things: move closer", "أغراض وايد: قرّب أكثر")
        case .subjectSmall:
            return tr("The subject is small: move closer", "الهدف صغير: قرّب منه")
        case .weakShot:
            return tr("Try a lower angle or another side", "جرّب زاوية أوطى أو من جهة ثانية")
        }
    }

    private func icon(for problem: CoachModel.ShotProblem) -> String {
        switch problem {
        case .busyBackground: return "square.on.square.dashed"
        case .tooManyThings: return "square.grid.3x3.fill"
        case .subjectSmall: return "arrow.up.left.and.arrow.down.right"
        case .weakShot: return "camera.rotate"
        }
    }

    private func pill(_ text: String, _ systemImage: String, _ color: Color) -> some View {
        Label(text, systemImage: systemImage)
            .font(.footnote.weight(.bold))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .foregroundStyle(.black)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(color))
    }
}
