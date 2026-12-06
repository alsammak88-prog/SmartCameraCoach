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
                    if !coach.frameAligned {
                        Path { path in
                            path.move(to: center)
                            path.addLine(to: target)
                        }
                        .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [5, 7]))
                    }

                    RoundedRectangle(cornerRadius: min(28, rect.width * 0.12))
                        .stroke(color, lineWidth: coach.frameAligned ? 5 : 4)
                        .frame(width: max(rect.width - 8, 20), height: max(rect.height - 8, 30))
                        .shadow(color: .black.opacity(0.4), radius: 3)
                        .position(target)

                    // Small dot marking the centre of the target.
                    Circle()
                        .fill(color)
                        .frame(width: 8, height: 8)
                        .position(target)

                    crosshair(color: coach.frameAligned ? .green : .white)
                        .position(center)
                }
                .animation(.linear(duration: 0.12), value: box)
                .animation(.easeOut(duration: 0.2), value: coach.frameAligned)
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

/// Instructions under the frame: tilt, zoom, step closer, or "perfect".
struct GuidePills: View {
    @ObservedObject var coach: CoachModel
    @AppStorage("language") private var language = "en"

    var body: some View {
        VStack(spacing: 6) {
            if coach.allAligned {
                pill(tr("Perfect, take the photo", "ممتاز، صوّر") + scoreText, "checkmark.circle.fill", .green)
            } else if coach.frameBox != nil {
                if coach.frameAligned && !coach.problems.isEmpty {
                    pill(tr("Framed well, but", "الإطار مضبوط، بس") + scoreText, "exclamationmark.circle.fill", .white)
                }
                ForEach(coach.problems, id: \.self) { problem in
                    pill(text(for: problem), icon(for: problem), .orange)
                }
                if let stop = coach.zoomHint {
                    Button {
                        coach.setLens(stop)
                    } label: {
                        pill(tr("Tap to zoom to ", "اضغط للتقريب ") + RuleBasedProvider.lensLabel(stop),
                             "plus.magnifyingglass", .yellow)
                    }
                } else if coach.stepCloser {
                    pill(tr("Step closer until the frame fills the screen", "قرّب لين يعبي الإطار الشاشة"),
                         "figure.walk", .yellow)
                } else if !coach.frameAligned {
                    pill(tr("Turn the phone to bring the + into the frame", "حرّك الجوال لين تدخل + في الإطار"),
                         "scope", .yellow)
                }
                if let delta = coach.tiltDelta, let target = coach.tiltTarget, abs(delta) > Tuning.tiltTolerance {
                    let angle = Int(abs(target).rounded())
                    if delta < 0 {
                        // Looking down too steeply: lower the phone and shoot from the side.
                        pill(angle == 0
                                ? tr("Lower the phone to eye level", "نزّل الجوال لمستوى العين")
                                : tr("Too high: lower the phone, aim \(angle)° down", "عالي: نزّل الجوال وخلّ الميلان \(angle)°"),
                             "arrow.down.to.line", .yellow)
                    } else {
                        pill(tr("Raise the phone, aim \(angle)° down", "ارفع الجوال وميّل للأسفل \(angle)°"),
                             "arrow.up.to.line", .yellow)
                    }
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
            return tr("Busy background: lower the phone so the wall is behind, or step back and use 2x",
                      "الخلفية زحمة: نزّل الجوال لين يصير الجدار ورا، أو ارجع خطوة واستخدم 2x")
        case .tooManyThings:
            return tr("Too many things in the shot: clear around the subject or move closer",
                      "أغراض وايد بالصورة: شيل اللي حول الهدف أو قرّب")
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
            .foregroundStyle(.black)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(color))
    }
}
