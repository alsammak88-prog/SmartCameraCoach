import SwiftUI

/// Collapsible card at the top: chips for lens, aperture, shutter, ISO and EV,
/// a one-sentence "why" when a chip is tapped, at most two angle tips, and a warning.
struct SuggestionCard: View {
    @ObservedObject var coach: CoachModel
    @ObservedObject var camera: CameraManager
    var onSettings: () -> Void

    @AppStorage("language") private var language = "en"
    @State private var expanded = true
    @State private var selectedChip: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if expanded {
                if let suggestion = coach.suggestion {
                    chipRow(suggestion)
                    if let id = selectedChip, let chip = suggestion.chips.first(where: { $0.id == id }) {
                        Text(chip.reason)
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.9))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(suggestion.tips) { tip in
                        tipRow(tip)
                    }
                    if let warning = suggestion.warning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text(tr("Point the camera at something…", "وجّه الكاميرا على شي…"))
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
        .padding(.horizontal, 12)
        .animation(.easeInOut(duration: 0.2), value: expanded)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12, weight: .bold))
                    Text(tr("Coach", "المدرّب"))
                        .font(.subheadline.weight(.semibold))
                }
            }
            .foregroundStyle(.white)

            if camera.isCustomExposure {
                Text(tr("Manual", "يدوي"))
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.yellow))
                    .foregroundStyle(.black)
                Button(tr("Reset", "إعادة")) { coach.resetToAuto() }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.yellow)
            }

            Spacer()

            Button(action: onSettings) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 17))
                    .foregroundStyle(.white)
            }
            .accessibilityLabel(tr("Settings", "الإعدادات"))
        }
    }

    private func chipRow(_ suggestion: Suggestion) -> some View {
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
                        .background(Capsule().fill(selected ? Color.yellow : Color.black.opacity(0.45)))
                }
            }
        }
    }

    private func tipRow(_ tip: Suggestion.Tip) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(tip.text, systemImage: "lightbulb.fill")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            if selectedChip == tip.id {
                Text(tip.reason).font(.caption).foregroundStyle(.white.opacity(0.8))
            }
        }
        .onTapGesture { selectedChip = selectedChip == tip.id ? nil : tip.id }
    }
}
