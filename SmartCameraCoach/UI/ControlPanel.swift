import SwiftUI

/// The camera controls, laid out like the iPhone Camera app: a grid of round
/// buttons; tapping one shows a row of values to pick from.
enum ControlKind: String, CaseIterable, Identifiable {
    case scene, aspect, flash, timer, exposure, format, aperture, shutter, iso, whiteBalance, focus, grid, histogram, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .scene: return tr("Scene", "المشهد")
        case .aspect: return tr("Aspect", "القياس")
        case .flash: return tr("Flash", "الفلاش")
        case .timer: return tr("Timer", "المؤقت")
        case .exposure: return tr("Exposure", "التعريض")
        case .format: return tr("Format", "الصيغة")
        case .aperture: return tr("Lens Aperture", "فتحة العدسة")
        case .shutter: return tr("Shutter Speed", "سرعة الغالق")
        case .iso: return "ISO"
        case .whiteBalance: return tr("White Balance", "توازن الأبيض")
        case .focus: return tr("Focus", "التركيز")
        case .grid: return tr("Grid", "الشبكة")
        case .histogram: return tr("Histogram", "الهيستوجرام")
        case .settings: return tr("Settings", "الإعدادات")
        }
    }

    /// Maps a suggestion chip to its control.
    static func forChip(_ id: String) -> ControlKind? {
        switch id {
        case "aperture": return .aperture
        case "shutter": return .shutter
        case "iso": return .iso
        case "ev": return .exposure
        default: return nil
        }
    }
}

struct ControlPanel: View {
    @ObservedObject var camera: CameraManager
    @ObservedObject var coach: CoachModel
    @Binding var selected: ControlKind?
    var onClose: () -> Void
    var onSettings: () -> Void

    @AppStorage("flash") private var flash = "off"
    @AppStorage("timer") private var timer = 0
    @AppStorage("format") private var format = "heif-12"
    @AppStorage("scene") private var scene = "auto"
    @AppStorage("aspect") private var aspect = "4:3"
    @AppStorage("showGrid") private var showGrid = true
    @AppStorage("showHistogram") private var showHistogram = false
    @AppStorage("language") private var language = "en"

    private struct Option {
        let label: String
        let action: () -> Void
    }

    private static let isoValues: [Double] = [25, 32, 40, 50, 64, 80, 100, 125, 160, 200, 250, 320, 400, 500,
                                              640, 800, 1000, 1250, 1600, 2000, 2500, 3200, 4000, 5000, 6400,
                                              8000, 10000, 12800]
    private static let evValues: [Double] = [-2, -1.7, -1.3, -1, -0.7, -0.3, 0, 0.3, 0.7, 1, 1.3, 1.7, 2]
    private static let kelvins = [0, 2800, 3200, 4000, 5000, 5500, 6500, 7500]
    private static let focusValues: [Float] = [0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1]

    var body: some View {
        VStack(spacing: 14) {
            Capsule()
                .fill(Color.white.opacity(0.35))
                .frame(width: 40, height: 5)
                .onTapGesture { onClose() }
            if let kind = selected {
                picker(kind)
            } else {
                grid
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 18)
        .padding(.horizontal, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 34))
        .padding(.horizontal, 8)
        .gesture(DragGesture().onEnded { if $0.translation.height > 40 { onClose() } })
    }

    // MARK: - Grid

    private var grid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 10) {
            ForEach(ControlKind.allCases) { kind in
                Button {
                    if kind == .settings { onSettings() } else { selected = kind }
                } label: {
                    VStack(spacing: 8) {
                        ZStack {
                            Circle().fill(Color.black.opacity(0.55)).frame(width: 62, height: 62)
                            icon(kind)
                        }
                        Text(kind.title.uppercased())
                            .font(.system(size: 11, weight: .medium))
                            .tracking(1)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .foregroundStyle(.white)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func icon(_ kind: ControlKind) -> some View {
        let active = isActive(kind)
        let color: Color = active ? .yellow : .white
        switch kind {
        case .format:
            let parts = currentFormat.label.split(separator: " ")
            VStack(spacing: -2) {
                Text(String(parts.first ?? "HEIF")).font(.system(size: 17, weight: .semibold))
                Text(String(parts.last ?? "12")).font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(color)
        case .iso:
            Text("ISO").font(.system(size: 16, weight: .bold)).foregroundStyle(color)
        default:
            Image(systemName: symbol(kind)).font(.system(size: 24, weight: .regular)).foregroundStyle(color)
        }
    }

    private func symbol(_ kind: ControlKind) -> String {
        switch kind {
        case .scene: return "sparkles"
        case .aspect: return "aspectratio"
        case .flash: return flash == "on" ? "bolt.fill" : (flash == "auto" ? "bolt.badge.automatic.fill" : "bolt.slash.fill")
        case .timer: return "timer"
        case .exposure: return "plusminus"
        case .aperture: return "camera.aperture"
        case .shutter: return "stopwatch"
        case .whiteBalance: return "cloud.sun"
        case .focus: return "viewfinder"
        case .grid: return "grid"
        case .histogram: return "chart.bar.fill"
        case .settings: return "gearshape"
        case .format, .iso: return "circle"
        }
    }

    /// Yellow when the control is not at its default, like the Camera app.
    private func isActive(_ kind: ControlKind) -> Bool {
        let live = camera.live
        switch kind {
        case .scene: return scene != "auto"
        case .aspect: return aspect != "4:3"
        case .flash: return flash != "off"
        case .timer: return timer > 0
        case .exposure: return !(live?.isCustom ?? false) && abs(live?.bias ?? 0) > 0.05
        case .format: return currentFormat.isRaw
        case .aperture, .shutter, .iso: return camera.isCustomExposure
        case .whiteBalance: return camera.whiteBalance != 0
        case .focus: return camera.focusPosition != nil
        case .grid: return showGrid
        case .histogram: return showHistogram
        case .settings: return false
        }
    }

    private var currentFormat: PhotoFormat {
        camera.formatOptions.first(where: { $0.id == format })
            ?? PhotoFormat(id: format, isRaw: format.hasPrefix("raw"),
                           megapixels: Int(format.split(separator: "-").last ?? "12") ?? 12)
    }

    // MARK: - Picker

    private func picker(_ kind: ControlKind) -> some View {
        let model = options(for: kind)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button {
                    selected = nil
                } label: {
                    Image(systemName: "chevron.left").font(.system(size: 16, weight: .bold))
                        .frame(width: 32, height: 32)
                }
                Text(kind.title.uppercased())
                    .font(.system(size: 13, weight: .semibold))
                    .tracking(1)
                Spacer()
                if let note = model.note {
                    Text(note).font(.caption).foregroundStyle(.white.opacity(0.7))
                }
            }
            .foregroundStyle(.white)

            if model.options.isEmpty {
                Text(model.empty ?? "")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(model.options.indices, id: \.self) { index in
                                let isCurrent = index == model.current
                                Button {
                                    model.options[index].action()
                                } label: {
                                    VStack(spacing: 4) {
                                        Text(model.options[index].label)
                                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 8)
                                            .foregroundStyle(isCurrent ? Color.black : Color.white)
                                            .background(Capsule().fill(isCurrent ? Color.yellow : Color.white.opacity(0.15)))
                                        Circle()
                                            .fill(index == model.suggested ? Color.green : Color.clear)
                                            .frame(width: 6, height: 6)
                                    }
                                }
                                .id(index)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .onAppear {
                        if let current = model.current { proxy.scrollTo(current, anchor: .center) }
                    }
                }
                if model.suggested != nil {
                    Label(tr("Green dot: the coach's suggestion", "النقطة الخضرا: اقتراح المدرّب"), systemImage: "circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.green)
                }
            }
        }
    }

    private struct Model {
        var options: [Option] = []
        var current: Int?
        var suggested: Int?
        var note: String?
        var empty: String?
    }

    private func nearest(_ values: [Double], _ value: Double?, log: Bool) -> Int? {
        guard let value, !values.isEmpty else { return nil }
        func distance(_ a: Double) -> Double {
            log ? abs(log2(max(a, 1e-6) / max(value, 1e-6))) : abs(a - value)
        }
        return values.indices.min(by: { distance(values[$0]) < distance(values[$1]) })
    }

    private func options(for kind: ControlKind) -> Model {
        let live = camera.live
        let suggestion = coach.suggestion
        var model = Model()
        switch kind {
        case .scene:
            let values = ["auto", "coffee", "portrait", "kids"]
            model.options = [tr("Auto", "تلقائي"), tr("Coffee corner", "ركن القهوة"),
                             tr("Portrait", "بورتريه"), tr("Kids", "أطفال")].enumerated().map { i, label in
                Option(label: label) { scene = values[i] }
            }
            model.current = values.firstIndex(of: scene)
            model.note = tr("Tunes the tips for what you shoot", "يضبط النصايح حسب اللي تصوره")
        case .aspect:
            let values = ["4:3", "4:5", "16:9", "1:1"]
            model.options = values.map { v in Option(label: v) { aspect = v } }
            model.current = values.firstIndex(of: aspect)
            model.note = tr("Photo shape (RAW stays full)", "شكل الصورة (RAW يبقى كامل)")
        case .flash:
            let values = ["off", "auto", "on"]
            model.options = [tr("Off", "مطفي"), tr("Auto", "تلقائي"), tr("On", "شغال")].enumerated().map { i, label in
                Option(label: label) { flash = values[i] }
            }
            model.current = values.firstIndex(of: flash)
        case .timer:
            let values = [0, 3, 10]
            model.options = values.map { v in Option(label: v == 0 ? tr("Off", "مطفي") : "\(v)s") { timer = v } }
            model.current = values.firstIndex(of: timer)
        case .exposure:
            let range = live?.biasRange ?? -2...2
            let values = Self.evValues.filter { range.contains(Float($0)) }
            model.options = values.map { v in
                Option(label: abs(v) < 0.05 ? "0" : String(format: "%+.1f", v)) { coach.setEV(Float(v)) }
            }
            model.current = (live?.isCustom ?? false) ? nil : nearest(values, live.map { Double($0.bias) }, log: false)
            model.suggested = nearest(values, suggestion?.ev, log: false)
            model.note = (live?.isCustom ?? false) ? tr("Manual exposure on", "التعريض يدوي")
                : tr("+ brighter · − darker", "+ أفتح · − أغمق")
        case .format:
            let formats = camera.formatOptions
            model.options = formats.map { f in Option(label: f.label + " MP") { format = f.id } }
            model.current = formats.firstIndex(where: { $0.id == format })
            model.note = tr("RAW: bigger files, more editing room", "RAW: ملفات أكبر ومجال تعديل أكثر")
        case .aperture:
            if let stops = live?.apertureStops, stops.count > 1 {
                let values = stops.map { Double($0) }
                model.options = values.map { v in
                    Option(label: "f/" + RuleBasedProvider.number(v)) { coach.setAperture(Float(v)) }
                }
                model.current = nearest(values, live.map { Double($0.lensAperture) }, log: true)
                model.suggested = nearest(values, suggestion?.aperture.map { Double($0) }, log: true)
                model.note = tr("Lower f = more light, blurrier back", "f أقل = ضوء أكثر وخلفية أنعم")
            } else {
                model.empty = tr("This lens has a fixed aperture. Switch to 1x or 2x to change it.",
                                 "هذي العدسة فتحتها ثابتة. حوّل على 1x أو 2x عشان تغيرها.")
            }
        case .shutter:
            let range = live?.shutterRange ?? (1.0 / 8000)...1
            let values = Array(Tuning.standardShutters.filter { range.contains($0) }.reversed())
            model.options = values.map { v in Option(label: RuleBasedProvider.shutterLabel(v)) { coach.setShutter(v) } }
            model.current = nearest(values, live?.exposureDuration, log: true)
            model.suggested = nearest(values, suggestion?.shutter, log: true)
            model.note = tr("ISO follows to keep brightness", "ISO يتعدل عشان تبقى الإضاءة")
        case .iso:
            let range = live?.isoRange ?? 50...3200
            let values = Self.isoValues.filter { range.contains(Float($0)) }
            model.options = values.map { v in Option(label: "\(Int(v))") { coach.setISO(Float(v)) } }
            model.current = nearest(values, live.map { Double($0.iso) }, log: true)
            model.suggested = nearest(values, suggestion.map { Double($0.iso) }, log: true)
            model.note = tr("Higher = brighter but grainier", "أعلى = أفتح لكن تشويش أكثر")
        case .whiteBalance:
            model.options = Self.kelvins.map { k in
                Option(label: k == 0 ? tr("Auto", "تلقائي") : "\(k)K") { camera.setWhiteBalance(k) }
            }
            model.current = Self.kelvins.firstIndex(of: camera.whiteBalance)
            model.note = tr("Low K warmer · High K cooler", "K أقل أدفى · أعلى أبرد")
        case .focus:
            var options = [Option(label: tr("Auto", "تلقائي")) { camera.setFocus(nil) }]
            options += Self.focusValues.map { v -> Option in
                let label = v == 0 ? tr("Near", "قريب") : (v == 1 ? tr("Far", "بعيد") : String(format: "%.1f", v))
                return Option(label: label) { camera.setFocus(v) }
            }
            model.options = options
            if let position = camera.focusPosition {
                model.current = nearest(Self.focusValues.map { Double($0) }, Double(position), log: false).map { $0 + 1 }
            } else {
                model.current = 0
            }
            model.note = tr("Or tap the screen to focus", "أو اضغط على الشاشة للتركيز")
        case .grid:
            model.options = [Option(label: tr("Off", "مطفي")) { showGrid = false },
                             Option(label: tr("On", "شغال")) { showGrid = true }]
            model.current = showGrid ? 1 : 0
        case .histogram:
            model.options = [Option(label: tr("Off", "مطفي")) { showHistogram = false },
                             Option(label: tr("On", "شغال")) { showHistogram = true }]
            model.current = showHistogram ? 1 : 0
        case .settings:
            break
        }
        return model
    }
}

/// Small luma histogram, like the Camera app's.
struct HistogramView: View {
    let bins: [Double]

    var body: some View {
        Canvas { context, size in
            guard !bins.isEmpty else { return }
            let width = size.width / CGFloat(bins.count)
            var path = Path()
            path.move(to: CGPoint(x: 0, y: size.height))
            for (i, value) in bins.enumerated() {
                path.addLine(to: CGPoint(x: CGFloat(i) * width + width / 2, y: size.height * (1 - CGFloat(value))))
            }
            path.addLine(to: CGPoint(x: size.width, y: size.height))
            path.closeSubpath()
            context.fill(path, with: .color(.white.opacity(0.8)))
        }
        .frame(width: 110, height: 44)
        .padding(6)
        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
        .allowsHitTesting(false)
    }
}
