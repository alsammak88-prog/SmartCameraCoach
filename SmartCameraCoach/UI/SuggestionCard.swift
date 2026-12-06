import SwiftUI

/// Collapsible card at the top. Chips show the suggested lens, aperture,
/// shutter, ISO and EV. Tapping a chip shows why, plus a row of values to pick
/// by hand: the yellow one is what the camera uses now, the green dot marks
/// the suggestion. A "Now" line shows the live settings.
struct SuggestionCard: View {
    @ObservedObject var coach: CoachModel
    @ObservedObject var camera: CameraManager
    var onSettings: () -> Void

    @AppStorage("language") private var language = "en"
    @State private var expanded = true
    @State private var selectedChip: String?

    private static let isoValues: [Double] = [25, 32, 40, 50, 64, 80, 100, 125, 160, 200, 250, 320, 400, 500,
                                              640, 800, 1000, 1250, 1600, 2000, 2500, 3200, 4000, 5000, 6400,
                                              8000, 10000, 12800]
    private static let evValues: [Double] = [-2, -1.7, -1.3, -1, -0.7, -0.3, 0, 0.3, 0.7, 1, 1.3, 1.7, 2]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if expanded {
                if let suggestion = coach.suggestion {
                    chipRow(suggestion)
                    if let id = selectedChip {
                        if let chip = suggestion.chips.first(where: { $0.id == id }) {
                            Text(chip.reason)
                                .font(.footnote)
                                .foregroundStyle(.white.opacity(0.9))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        editor(for: id, suggestion: suggestion)
                    }
                    nowLine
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

    // MARK: - Header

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
                    .frame(width: 34, height: 34)
            }
            .accessibilityLabel(tr("Settings", "الإعدادات"))
        }
    }

    // MARK: - Chips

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

    private var nowLine: some View {
        Group {
            if let live = camera.live {
                let parts = [
                    RuleBasedProvider.lensLabel(live.displayZoom),
                    live.lensAperture > 0 ? "f/" + RuleBasedProvider.number(Double(live.lensAperture)) : nil,
                    RuleBasedProvider.shutterLabel(live.exposureDuration),
                    "ISO \(Int(live.iso.rounded()))",
                    live.isCustom ? nil : RuleBasedProvider.evLabel(Double(live.bias)),
                ].compactMap { $0 }
                Text(tr("Now: ", "الحين: ") + parts.joined(separator: " · "))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
    }

    // MARK: - Manual editors

    @ViewBuilder
    private func editor(for id: String, suggestion: Suggestion) -> some View {
        let live = camera.live
        switch id {
        case "lens":
            optionRow(values: camera.availableZoomStops.map { Double($0) },
                      label: RuleBasedProvider.lensLabel,
                      current: live?.displayZoom,
                      suggested: suggestion.lens,
                      logScale: true) { coach.setLens($0) }
        case "aperture":
            if let stops = live?.apertureStops, stops.count > 1 {
                optionRow(values: stops.map { Double($0) },
                          label: { "f/" + RuleBasedProvider.number($0) },
                          current: live.map { Double($0.lensAperture) },
                          suggested: suggestion.aperture.map { Double($0) },
                          logScale: true) { coach.setAperture(Float($0)) }
            } else {
                Text(tr("This lens has a fixed aperture. Switch to 1x or 2x to change it.",
                        "هذي العدسة فتحتها ثابتة. حوّل على 1x أو 2x عشان تغيرها."))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.8))
            }
        case "shutter":
            let range = live?.shutterRange ?? (1.0 / 8000)...1
            optionRow(values: Tuning.standardShutters.filter { range.contains($0) }.reversed(),
                      label: RuleBasedProvider.shutterLabel,
                      current: live?.exposureDuration,
                      suggested: suggestion.shutter,
                      logScale: true) { coach.setShutter($0) }
        case "iso":
            let range = live?.isoRange ?? 50...3200
            optionRow(values: Self.isoValues.filter { range.contains(Float($0)) },
                      label: { "\(Int($0))" },
                      current: live.map { Double($0.iso) },
                      suggested: Double(suggestion.iso),
                      logScale: true) { coach.setISO(Float($0)) }
        case "ev":
            let range = live?.biasRange ?? -2...2
            optionRow(values: Self.evValues.filter { range.contains(Float($0)) },
                      label: { abs($0) < 0.05 ? "0" : String(format: "%+.1f", $0) },
                      current: (live?.isCustom ?? true) ? nil : live.map { Double($0.bias) },
                      suggested: suggestion.ev,
                      logScale: false) { coach.setEV(Float($0)) }
        default:
            EmptyView()
        }
    }

    private func optionRow(values: [Double],
                           label: @escaping (Double) -> String,
                           current: Double?,
                           suggested: Double?,
                           logScale: Bool,
                           pick: @escaping (Double) -> Void) -> some View {
        func nearest(_ value: Double?) -> Int? {
            guard let value, !values.isEmpty else { return nil }
            func distance(_ a: Double) -> Double {
                logScale ? abs(log2(max(a, 1e-6) / max(value, 1e-6))) : abs(a - value)
            }
            return values.indices.min(by: { distance(values[$0]) < distance(values[$1]) })
        }
        let currentIndex = nearest(current)
        let suggestedIndex = nearest(suggested)

        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(values.indices, id: \.self) { index in
                        let isCurrent = index == currentIndex
                        Button {
                            pick(values[index])
                        } label: {
                            VStack(spacing: 3) {
                                Text(label(values[index]))
                                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .foregroundStyle(isCurrent ? Color.black : Color.white)
                                    .background(Capsule().fill(isCurrent ? Color.yellow : Color.white.opacity(0.15)))
                                Circle()
                                    .fill(index == suggestedIndex ? Color.green : Color.clear)
                                    .frame(width: 5, height: 5)
                            }
                        }
                        .id(index)
                    }
                }
                .padding(.vertical, 2)
            }
            .onAppear {
                if let currentIndex { proxy.scrollTo(currentIndex, anchor: .center) }
            }
        }
    }
}
