import CoreGraphics
import Foundation

/// Every tunable constant of the suggestion engine lives here (spec section 5).
/// These are starting points; adjust them after real shooting.
enum Tuning {
    // MARK: Analysis
    static let analysisInterval: TimeInterval = 0.12     // about 8 analyses per second
    static let holdSeconds: TimeInterval = 1.0           // keep a suggestion at least this long
    static let sceneChangeEV = 1.0                       // EV jump that overrides the hold
    static let sceneChangeMotion = 0.35
    static let evSmoothing = 0.3                         // weight of the newest EV reading

    // MARK: Brightness model
    /// Mean luma (0 to 1, gamma encoded) the auto exposure aims for.
    static let targetLuma = 0.46
    static let lumaGamma = 2.2

    // MARK: Motion
    static let motionDiffFull = 18.0                     // luma difference that counts as motion 1.0
    static let mediumMotion = 0.15
    static let highMotion = 0.40
    static let veryHighMotion = 0.70
    static let shakeStartRate = 0.05                     // rad/s of hand tremor that is ignored
    static let shakeFullRate = 0.55                      // rad/s that counts as shake 1.0
    static let stillRate = 0.04                          // rad/s below which the phone is "still"

    // MARK: Shutter speed (seconds)
    static func handheldFloor(forZoom zoom: Double) -> Double {
        if zoom >= 7 { return 1.0 / 500 }
        if zoom >= 3.5 { return 1.0 / 250 }
        if zoom >= 1.8 { return 1.0 / 125 }
        return 1.0 / 60
    }
    static let mediumMotionShutter = 1.0 / 250
    static let highMotionShutter = 1.0 / 500
    static let veryHighMotionShutter = 1.0 / 1000
    static let faceShutter = 1.0 / 125
    static let handheldSlowest = 1.0 / 15                // slowest handheld shutter when it is too dark
    static let tripodSlowest = 0.5
    static let tripodAllowed = 0.25                      // shutter allowed when the phone is resting
    static let stillSecondsForTripod = 2.0
    static let tripodEV = 7.0                            // darker than this counts as low light
    static let standardShutters: [Double] = [
        1.0 / 8000, 1.0 / 4000, 1.0 / 2000, 1.0 / 1000, 1.0 / 500, 1.0 / 250, 1.0 / 125,
        1.0 / 60, 1.0 / 30, 1.0 / 15, 1.0 / 8, 1.0 / 4, 1.0 / 2, 1.0,
    ]

    // MARK: ISO
    static let comfortISO: Float = 800
    static let hardISO: Float = 3200

    // MARK: Aperture
    static let dimEV = 8.0
    static let brightEV = 13.0
    static let daylightEV = 11.0
    static let closeFaceWidth = 0.28                     // face wider than this fraction = close subject
    static let closeSubjectArea = 0.30

    // MARK: Exposure compensation
    static let clippedThreshold = 0.03
    static let backlitStops = 1.5
    static let nightEV = 4.0

    // MARK: Composition
    static let levelTolerance = 1.5                      // degrees
    static let clutterEdge = 0.05                        // mean gradient (0 to 1) behind the subject
    static let glareFraction = 0.06
    static let maxTips = 2

    // MARK: Framing guide (yellow target frame)
    static let framingInterval: TimeInterval = 1.2       // seconds between framing searches
    static let framingWidth: CGFloat = 360               // pixels of the colour frame that is scored
    static let framingScales: [CGFloat] = [0.85, 0.7, 0.55]  // candidate crop sizes (1 = current view)
    static let framingAestheticCount = 8                 // best candidates scored by Apple's aesthetics model
    static let aestheticWeight = 0.5
    static let framingKeepMargin = 0.08                  // a new framing must beat the current one by this
    static let alignCenter: CGFloat = 0.05               // aligned when the frame centre is this close
    static let alignRelease: CGFloat = 0.08
    static let alignSize: CGFloat = 0.82                 // and the target frame fills this much of the view
    static let framingMissesToHide = 2
    static let plainGradient = 0.008                     // mean edge strength of a plain wall
    static let busyGradient = 0.03                       // mean edge strength of a cluttered table
    static let peopleTilt = 0.0                          // eye level
    static let tallObjectTilt = -12.0                    // tall things (pour-over stand, bottle): almost level
    static let objectTilt = -30.0                        // ordinary objects and food
    static let flatObjectTilt = -50.0                    // flat things (plate, book): from well above
    static let flatLayElevation = -70.0                  // pointing straight down is a deliberate flat lay
    static let tiltTolerance = 12.0
    static let autoFocusEvery: TimeInterval = 3          // refocus on the subject at most this often
    static let tapFocusHold: TimeInterval = 6            // after a tap, leave focus alone this long

    // MARK: Shot check (what "Perfect" needs beyond lining up the frame)
    static let perfectMaxClutter = 0.40                  // background busier than this blocks "Perfect"
    static let perfectMaxObjects = 3                     // more separate things than this = cluttered shot
    static let perfectMinFill = 0.08                     // an object smaller than this share of the view = too far
    static let perfectMinAesthetics = 0.05               // Apple's score below this = weak shot
    static let labelConfidence: Float = 0.30
    static let scanTimeout: TimeInterval = 5              // give up "Finding your shot" after this
    static let photographerTimeout: TimeInterval = 12     // wait this long for the on-device photographer
    static let closeEnoughFill = 0.18                     // "step closer" is done when the subject fills this much
    static let farEnoughFill = 0.55                       // "step back" is done below this
    static let stepHold: TimeInterval = 0.6               // a measured step must hold this long             // scene label confidence for auto scene detection
    static let coffeeLabels = ["coffee", "cup", "mug", "beverage", "drink", "tea", "espresso", "cappuccino", "latte"]
}
