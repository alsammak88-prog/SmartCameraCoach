import CoreGraphics
import Foundation

/// Works out where the frame should point for a good composition: the point in
/// the current view that should become the centre of the picture.
/// The yellow target frame is drawn there; when the user moves the phone so the
/// centre crosshair sits inside it, the subject lands on a strong position.
enum Composer {

    struct Result {
        var aim: CGPoint          // normalised, top-left origin, in the upright image
        var desired: CGPoint      // where the subject should end up in the picture
        var tilt: Double?         // target camera elevation in degrees, nil = no advice
    }

    static func compose(_ f: FrameStats, previousDesired: CGPoint?) -> Result? {
        let face = f.faces.max(by: { $0.width * $0.height < $1.width * $1.height })
        let rect: CGRect
        if f.faces.count >= 2 {
            rect = f.faces.dropFirst().reduce(f.faces[0]) { $0.union($1) }
        } else if let face {
            rect = face
        } else if let subject = f.subjectRect {
            rect = subject
        } else {
            return nil
        }
        let area = rect.width * rect.height
        let third: CGFloat = 1.0 / 3.0

        // Pick the nearer third line, but keep the previous choice while the
        // subject is near the middle, so the target does not jump sides.
        func pick(_ value: CGFloat, previous: CGFloat?) -> CGFloat {
            if let previous, abs(value - 0.5) < 0.08,
               abs(previous - third) < 0.01 || abs(previous - 2 * third) < 0.01 {
                return previous
            }
            return value < 0.5 ? third : 2 * third
        }

        var desired = CGPoint(x: 0.5, y: 0.5)
        var tilt: Double?

        if f.faces.count >= 2 {
            // Group: centred, eyes on the upper third line.
            desired.x = 0.5
            desired.y = third + 0.1 * rect.height
            tilt = Tuning.peopleTilt
        } else if let face {
            // One person: face on a vertical third (centred if very close),
            // eyes (about 40% down the face box) on the upper third line.
            desired.x = face.width > 0.4 ? 0.5 : pick(face.midX, previous: previousDesired?.x)
            desired.y = third + 0.1 * face.height
            tilt = Tuning.peopleTilt
        } else if area > 0.35 {
            // Large object filling the frame: centre it.
            desired = CGPoint(x: 0.5, y: 0.5)
            tilt = Tuning.objectTilt
        } else {
            // Object: on a thirds intersection.
            desired.x = pick(rect.midX, previous: previousDesired?.x)
            desired.y = pick(rect.midY, previous: previousDesired?.y)
            if area > 0.08 { tilt = Tuning.objectTilt }
        }

        let aim = CGPoint(x: min(0.9, max(0.1, 0.5 + rect.midX - desired.x)),
                          y: min(0.9, max(0.1, 0.5 + rect.midY - desired.y)))
        return Result(aim: aim, desired: desired, tilt: tilt)
    }
}
