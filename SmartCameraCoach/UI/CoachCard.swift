import SwiftUI

/// The coach at the top: suggested settings as chips (tap one to see why and
/// to change it), Apply and Auto, at most two tips, and a warning.
struct CoachCard: View {
    @ObservedObject var coach: CoachModel
    @ObservedObject var camera: CameraManager
    var onOpenControl: (ControlKind) -> Void

    @AppStorage("autoApply") private var autoApply = false
    @AppStorage("language") private var language = "en"
    @State private var expanded = false
    @State private var selectedChip: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if expanded, let suggestion = coach.suggestion {
                HStack(spacing: 6) {
                    ForEach(suggestion.chips) { chip in
                        let selected = selectedChip == chip.id
                        Button {
                            selectedChip = selected ? nil : chip.id
                            if !selected, let kind = ControlKind.forChip(chip.id) { onOpenControl(kind) }
                        } label: {
                            Text(chip.value)
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .foregroundStyle(selected ? Color.black : Color.white)
                                .background(Capsule().fill(selected ? Color.yellow : Color.black.opacity(0.45)))
                        }
                    }
                }
                if let id = selectedChip, let chip = suggestion.chips.first(where: { $0.id == id }) {
                    Text(chip.reason)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let suggestion = coach.suggestion {
                ForEach(suggestion.tips) { tip in
                    Label(tip.text, systemImage: "lightbulb.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let warning = suggestion.warning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 18))
        .padding(.horizontal, 12)
        .animation(.easeInOut(duration: 0.2), value: expanded)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button {
                expanded.toggle()
                if !expanded { selectedChip = nil }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                    Text(summary)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                }
                .foregroundStyle(.white)
            }

            Spacer(minLength: 4)

            if camera.isCustomExposure {
                Button(tr("Reset", "إعادة")) { coach.resetToAuto() }
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.yellow)
            }
            smallButton(tr("Auto", "تلقائي"), on: autoApply) { autoApply.toggle() }
            smallButton(tr("Apply", "تطبيق"), on: false) { coach.applyNow() }
        }
        .disabled(coach.suggestion == nil)
        .opacity(coach.suggestion == nil ? 0.6 : 1)
    }

    /// One line, e.g. "2x · f/1.8 · 1/125 · ISO 200".
    private var summary: String {
        guard let s = coach.suggestion else { return tr("Coach", "المدرّب") }
        return s.chips.filter { $0.id != "ev" || s.ev != 0 }.map(\.value).joined(separator: " · ")
    }

    private func smallButton(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.bold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .foregroundStyle(on ? Color.black : Color.white)
                .background(Capsule().fill(on ? Color.yellow : Color.white.opacity(0.18)))
        }
    }
}
