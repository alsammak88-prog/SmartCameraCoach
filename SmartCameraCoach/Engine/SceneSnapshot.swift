import CoreGraphics

/// What one analysis pass measured in the frame. Rectangles are normalised
/// (0 to 1) in the upright portrait image with the origin at the top left.
struct FrameStats: Equatable {
    var meanLuma: Double = Tuning.targetLuma
    var clippedFraction: Double = 0
    var crushedFraction: Double = 0
    var whiteFraction: Double = 0
    var subjectLuma: Double?
    var backgroundLuma: Double?
    var motion: Double = 0
    var backgroundEdgeDensity: Double = 0
    var glareFraction: Double = 0
    var faces: [CGRect] = []
    var subjectRect: CGRect?
    var histogram: [Double] = []              // 32 luma bins, largest bin = 1

    var hasSubject: Bool { subjectLuma != nil && backgroundLuma != nil }
}

/// Everything the suggestion engine needs, from the frame, the sensors and the camera.
struct SceneSnapshot {
    var sceneEV: Double                       // scene light level at ISO 100
    var frame: FrameStats
    var rollDegrees: Double
    var elevationDegrees: Double              // camera pitch: 0 level, negative looking down
    var shake: Double                         // 0 to 1
    var stillSeconds: Double
    var currentZoom: Double
    var availableLenses: [Double]
    var currentAperture: Float
    var apertureStops: [Float]                // empty when the aperture is fixed
    var isoRange: ClosedRange<Float>
    var shutterRange: ClosedRange<Double>
    var advanced: Bool                        // tip detail: advanced adds numbers
    var scene: String = "auto"               // picked scene: auto, coffee, portrait, kids
}
