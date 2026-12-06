import Foundation

/// Turns the app's own measurements into short plain lines for the photographer,
/// so the model does not have to guess what the camera already knows.
enum SceneFacts {
    static func describe(stats: FrameStats?, view: Framer.ViewQuality?, sceneEV: Double?, taste: String = "") -> String {
        var lines: [String] = []
        if !taste.isEmpty { lines.append(taste) }

        if let ev = sceneEV {
            let light: String
            switch ev {
            case ..<4: light = "very dark"
            case ..<7: light = "dim indoor light"
            case ..<10: light = "normal indoor light"
            case ..<13: light = "bright, near a window or shade outside"
            default: light = "bright sunlight"
            }
            lines.append("Light level: \(light) (EV \(Int(ev.rounded()))).")
        }

        if let stats {
            if !stats.faces.isEmpty {
                lines.append("Faces found: \(stats.faces.count).")
            }
            if let s = stats.subjectLuma, let b = stats.backgroundLuma {
                let stops = log2(max(b, 0.02) / max(s, 0.02)) * Tuning.lumaGamma
                if stops > 1.2 {
                    lines.append("The subject is much darker than the background (light behind it).")
                } else if stops < -1.2 {
                    lines.append("The subject is much brighter than the background (it stands out well).")
                } else {
                    lines.append("The subject and background are similar in brightness.")
                }
            }
            if stats.clippedFraction > Tuning.clippedThreshold {
                lines.append("Burnt-out white areas: \(Int(stats.clippedFraction * 100))% of the frame.")
            }
            if stats.glareFraction > Tuning.glareFraction {
                lines.append("A bright reflection sits on or next to the subject.")
            }
            if stats.motion > Tuning.highMotion {
                lines.append("Something in the frame is moving fast.")
            }
        }

        if let view {
            let clutter: String
            switch view.clutter {
            case ..<0.25: clutter = "plain"
            case ..<0.55: clutter = "some detail"
            default: clutter = "very busy"
            }
            lines.append("Background detail: \(clutter).")
            if view.objects > 0 { lines.append("Separate objects in front: \(view.objects).") }
            if view.subjectFill > 0 {
                lines.append("The subject fills \(Int(view.subjectFill * 100))% of the frame.")
            }
            if let a = view.aesthetics {
                lines.append(String(format: "Apple's photo score for this view: %.2f (from -1 poor to 1 great).", a))
            }
            let labels = view.labels.prefix(6).map { $0.replacingOccurrences(of: "_", with: " ") }
            if !labels.isEmpty { lines.append("Things seen: \(labels.joined(separator: ", ")).") }
        }

        return lines.isEmpty ? "No measurements yet." : lines.map { "- " + $0 }.joined(separator: "\n")
    }
}
