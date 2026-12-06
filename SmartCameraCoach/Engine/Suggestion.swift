import Foundation

/// The engine's output: settings to apply, chips to show, and angle tips.
struct Suggestion: Equatable {
    struct Chip: Equatable, Identifiable {
        let id: String
        let value: String
        let reason: String
    }

    struct Tip: Equatable, Identifiable {
        let id: String
        let text: String
        let reason: String
    }

    var lens: Double
    var aperture: Float?          // nil when the aperture cannot be set (advice only or fixed)
    var shutter: Double           // seconds
    var iso: Float
    var ev: Double
    var chips: [Chip]
    var tips: [Tip]
    var warning: String?

    /// True when both suggestions would produce the same exposure.
    func sameExposure(as other: Suggestion) -> Bool {
        aperture == other.aperture
            && abs(shutter - other.shutter) < 1e-9
            && iso == other.iso
    }
}
