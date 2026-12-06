import SwiftUI

/// The coach, folded into one small line under the top row
/// ("1x · f/1.8 · 1/125 · ISO 200"). Tap it to open the details: each
/// suggested value with why, tips, a warning, and Reset, Auto and Apply.
struct CoachCard: View {
    @ObservedObject var coach: CoachModel
    @ObservedObject var camera: CameraManager
    var onOpenControl: (ControlKind) -> Void

    @AppStorage("autoApply") private var autoApply = false
    @AppStorage("language") private var language = "en"
    @State private var expanded = false
    @State private var selectedChip: String?

    var body: some View {
        Button {
            expanded.toggle()
            if !expanded { selectedChip = nil }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .foregroundStyle(autoApply ? Color.yellow : Color.white)
                Text(summary)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if coach.suggestion?.warning != nil {
                    Circle().fill(Color.orange).frame(width: 7, height: 7)
                }
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10, weight: .bold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(Color.white.opacity(expanded ? 0.22 : 0.12)))
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .top) {
            if expanded {
                details
                    .offset(y: 40)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: expanded)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let suggestion = coach.suggestion {
                HStack(spacing: 6) {
                    ForEach(suggestion.chips) { chip in
                        let selected = selectedChip == chip.id
                        Button {
                            selectedChip = selected ? nil : chip.id
                        } label: {
                            Text(chip.value)
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .foregroundStyle(selected ? Color.black : Color.white)
                                .background(Capsule().fill(selected ? Color.yellow : Color.white.opacity(0.15)))
                        }
                    }
                }
                if let id = selectedChip, let chip = suggestion.chips.first(where: { $0.id == id }) {
                    Text(chip.reason)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                    if let kind = ControlKind.forChip(chip.id) {
                        Button(tr("Change it", "غيّره")) {
                            expanded = false
                            selectedChip = nil
                            onOpenControl(kind)
                        }
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.yellow)
                    }
                } else {
                    Text(tr("Tap a value to see why.", "اضغط على أي قيمة عشان تعرف السبب."))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                }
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
            } else {
                Text(tr("Point the camera at something.", "وجّه الكاميرا على شي."))
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.8))
            }

            HStack(spacing: 8) {
                Spacer()
                if camera.isCustomExposure {
                    Button(tr("Reset", "إعادة")) { coach.resetToAuto() }
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.yellow)
                }
                smallButton(tr("Auto", "تلقائي"), on: autoApply) { autoApply.toggle() }
                smallButton(tr("Apply", "تطبيق"), on: false) { coach.applyNow() }
            }
            .disabled(coach.suggestion == nil)
        }
        .padding(12)
        .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 18))
        .padding(.horizontal, 12)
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
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .foregroundStyle(on ? Color.black : Color.white)
                .background(Capsule().fill(on ? Color.yellow : Color.white.opacity(0.18)))
        }
    }
}
