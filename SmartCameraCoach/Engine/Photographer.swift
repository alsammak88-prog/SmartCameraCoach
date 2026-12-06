import CoreGraphics
import Foundation
import FoundationModels

/// What the photographer asks for next.
@Generable
enum ShotAction {
    case lowerPhone, raisePhone, tiltUp, tiltDown
    case stepCloser, stepBack, moveLeft, moveRight
    case clearClutter, faceTheLight, holdSteady
}

@Generable
enum ShotHeight {
    case eyeLevel, chestLevel, tableLevel, fromAbove, straightDown
}

@Generable
enum ShotLens {
    case ultraWide, main, twoX, fourX
}

@Generable
enum ShotSubjectKind {
    case person, child, group, foodOrDrink, object, pet, landscape, interior
}

@Generable
struct ShotStep {
    @Guide(description: "The action the beginner must do")
    var action: ShotAction
    @Guide(description: "The instruction shown on screen, at most 8 words, specific to this scene")
    var text: String
}

/// A professional photographer's plan for the scene in front of the camera.
@Generable
struct ShotPlan {
    @Guide(description: "The main subject in 1 to 3 words, for example 'coffee cup' or 'the boy'")
    var subject: String
    @Guide(description: "What kind of subject it is")
    var kind: ShotSubjectKind
    @Guide(description: "Best camera height: people at eye level, kids at their eye level, drinks at table level or slightly above, plates from above, flat things straight down")
    var height: ShotHeight
    @Guide(description: "Best lens: ultraWide is 0.5x for rooms and landscapes, main is 1x, twoX is 2x for portraits and objects, fourX for far subjects")
    var lens: ShotLens
    @Guide(description: "Up to 3 steps in order, most important first. Empty when the shot is already good.")
    var steps: [ShotStep]
    @Guide(description: "One short professional tip giving the main reason, at most 12 words")
    var tip: String
}

/// The on-device Apple Intelligence model, used as a professional photographer.
/// Free and offline. Returns nil when the model is off or fails, so the app
/// falls back to its rules.
enum Photographer {
    static var isAvailable: Bool {
        SystemLanguageModel.default.isAvailable
    }

    static func plan(for image: CGImage, elevation: Double, zoom: Double, arabic: Bool) async -> ShotPlan? {
        guard isAvailable else { return nil }
        // Apple Intelligence does not support Arabic yet, so the plan is always in English.
        _ = arabic
        let language = "Write the text and tip fields in short, simple English."
        let instructions = """
        You are a professional photographer standing next to a beginner who holds an iPhone. \
        You see the live camera view. Find the main subject and plan the best photo of it. \
        Think like a pro: a plain background behind the subject, nothing distracting at the edges, \
        the subject filling the frame, the right camera height, soft light on the subject, \
        and a longer lens (2x) for people and objects so the background gets simpler. \
        Give only steps the beginner can do now, in the order to do them. Do not repeat a step. \
        \(language)
        """
        let session = LanguageModelSession(instructions: instructions)
        let tilt = Int(elevation.rounded())
        let zoomText = String(format: "%.1f", zoom)
        do {
            let response = try await session.respond(
                generating: ShotPlan.self,
                options: GenerationOptions(samplingMode: .greedy)
            ) {
                "This is the camera view right now. The phone is tilted \(tilt) degrees (0 is level, negative is looking down) at \(zoomText)x zoom. Plan the best photo of the main subject."
                Attachment(image)
            }
            return response.content
        } catch {
            return nil
        }
    }
}
