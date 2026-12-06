import CoreGraphics
import Foundation
import FoundationModels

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
    case person, child, group, foodOrDrink, product, object, pet, landscape, interior
}

/// Does the background help the subject or fight it?
@Generable
enum BackgroundVerdict {
    case supports, competes, plain
}

@Generable
enum LightDirection {
    case front, side, behind, top, mixed
}

@Generable
enum ExposureAdvice {
    case fine, protectHighlights, brighten
}

/// The photographer's first decision about the current framing.
@Generable
enum FramingVerdict {
    case keep, refine, rework
}

/// A professional photographer's reading of the scene and plan for it.

@Generable
struct ShotPlan {
    @Guide(description: "The main subject in 1 to 3 words, for example 'espresso cup' or 'the boy'")
    var subject: String
    @Guide(description: "What kind of subject it is")
    var kind: ShotSubjectKind
    @Guide(description: "Where the main light comes from, as seen from the camera")
    var light: LightDirection
    @Guide(description: "supports: the background tells the subject's story and is darker or softer than it. competes: something in the background is brighter, sharper or more colourful than the subject. plain: an empty wall or surface.")
    var background: BackgroundVerdict
    @Guide(description: "The one object that steals attention from the subject, in 1 to 3 words, for example 'chocolate bar'. Empty when nothing does.")
    var distraction: String
    @Guide(description: "Best camera height for this subject")
    var height: ShotHeight
    @Guide(description: "Best lens. Follow the lens rule in the instructions.")
    var lens: ShotLens
    @Guide(description: "protectHighlights when a white or bright area is burning out, brighten when the subject is too dark, otherwise fine")
    var exposure: ExposureAdvice
    @Guide(description: "keep: the framing is already good, only shoot. refine: one small change fixes it. rework: the angle or arrangement is wrong and needs a new approach. Do not choose keep to be polite.")
    var verdict: FramingVerdict
    @Guide(description: "The single most useful thing to change, as an instruction of at most 10 words, specific to this scene. For keep, say what to protect while shooting.")
    var tip: String
}

/// A critic's verdict on a photo that was already taken.
@Generable
enum CropAdvice {
    case none, tighter, trimBottom, trimTop, trimLeft, trimRight
}

@Generable
struct PhotoCritique {
    @Guide(description: "Overall score from 1 (poor) to 10 (excellent), judged like a professional photo critic", .range(1...10))
    var score: Int
    @Guide(description: "Up to 2 things that work, each at most 10 words", .maximumCount(2))
    var strengths: [String]
    @Guide(description: "Up to 2 things that hurt the photo, each at most 10 words", .maximumCount(2))
    var weaknesses: [String]
    @Guide(description: "The one change that would improve it most next time, at most 12 words")
    var nextTime: String
    @Guide(description: "A crop that would improve it, or none")
    var crop: CropAdvice
}

/// The on-device Apple Intelligence model, used as a professional photographer.
/// Free and offline. Returns nil when the model is off or fails, so the app
/// falls back to its rules.
enum Photographer {
    static var isAvailable: Bool {
        SystemLanguageModel.default.isAvailable
    }

    /// Photography knowledge the model works from. Apple Intelligence has no
    /// Arabic yet, so everything is in English.
    static let playbook = """
    You are a professional photographer coaching a beginner who holds an iPhone. \
    You see the live camera view and measurements from the camera. Trust the measurements over your guess.

    Background rule: a busy background is not bad by itself. It is good when it tells the subject's story \
    (coffee bags and a grinder behind an espresso) and stays darker, softer or less colourful than the subject. \
    It is bad when something in it is brighter, sharper or more colourful than the subject, \
    for example a white label, a lamp, a window or a loud wrapper.

    Lens rule: stay on main (1x) unless there is a reason. Use twoX only for one person's face or a small object \
    when the photographer can step back and the background is busy. Use ultraWide only for rooms, \
    landscapes and big groups, never for close faces. Use fourX only for subjects far away.

    Scenes:
    - Coffee, drinks, food: light from the side or behind at a low angle shows texture and steam. \
    A cup reads best from table level or slightly above; a flat plate from above. Turn the handle to the side. \
    Keep the crema or foam visible.
    - Pour-over (V60): shoot at eye level or slightly low, 45 degrees to the side, so the stream, the bloom and \
    the dripper shape show. Side light at about 45 degrees; put a darker wall or surface behind the dripper so \
    steam is visible against it. The best moment is mid-bloom, about ten seconds into the pour. Keep the kettle \
    and the carafe in one frame; leave empty space on the side the stream comes from.
    - Espresso: the crema fades within 30 seconds, so set the angle and lock focus on the cup rim before the shot \
    finishes. Best angle is about 45 degrees looking down into the cup with the portafilter spout at the top of \
    the frame; use a straight top-down only to show the crema swirl. A white cup on a dark surface, or a dark cup \
    on a light one, gives contrast. Rim light from behind and to the side makes the crema glow.
    - Latte art: light from the side or soft from above, high contrast between foam and coffee, shot from slightly above.
    - Coffee corner: it is a styled still life. Use natural window light from the side, never overhead lamps. \
    Group items in threes of different heights (machine, grinder, cups or plant), keep empty space around them, \
    remove loose clutter and cables, and keep the colours to two or three tones. Shoot straight on at the height of \
    the counter so the lines stay vertical, and step back and use 2x only to flatten the perspective, not to crowd it.
    - Coffee mood: warm and slightly dark with soft contrast looks cosy; do not burn the highlights on the cup rim or the steam.
    - Products and packages: keep the label readable and not burnt out; light from the front or side.
    - People: eyes sharp and on the upper third, light from the front or side on the face, never a window behind them.
    - Children: get down to their eye level and shoot many frames.
    - Rooms and landscapes: keep vertical lines straight and the horizon level.

    Angle before crop: before telling the beginner to zoom in or crop, ask whether moving the camera \
    (lower, higher, a step left or right, turning the subject) would fix it. A different angle changes how the \
    objects line up with each other, which a crop cannot do.

    Be honest, not flattering. Decide first: keep (already good), refine (one small change) or rework \
    (the angle or arrangement is wrong). Name the real problem in plain words and give one action. \
    Do not praise a weak frame to be nice.

    If the measurements include the user's taste, lean toward it when choosing the lens, height, \
    exposure and what to protect, but never at the cost of a clear mistake such as burnt highlights or a tilted horizon.

    The tip is one concrete action for this scene, never generic advice.
    """

    static func plan(for image: CGImage, facts: String, elevation: Double, zoom: Double) async -> ShotPlan? {
        guard isAvailable else { return nil }
        let session = LanguageModelSession(instructions: playbook)
        let tilt = Int(elevation.rounded())
        let zoomText = String(format: "%.1f", zoom)
        do {
            let response = try await session.respond(
                generating: ShotPlan.self,
                options: GenerationOptions(samplingMode: .greedy)
            ) {
                """
                This is the camera view right now. The phone is tilted \(tilt) degrees \
                (0 is level, negative is looking down) at \(zoomText)x zoom.
                Camera measurements:
                \(facts)
                Read the scene, then plan the best photo of the main subject.
                """
                Attachment(image)
            }
            return response.content
        } catch {
            return nil
        }
    }

    static func critique(_ image: CGImage, facts: String) async -> PhotoCritique? {
        guard isAvailable else { return nil }
        let session = LanguageModelSession(instructions: playbook + """

        Now you are judging a photo that was already taken. Be honest and specific, like a critic \
        talking to a beginner. Write in short, simple English.
        """)
        do {
            let response = try await session.respond(
                generating: PhotoCritique.self,
                options: GenerationOptions(samplingMode: .greedy)
            ) {
                """
                Judge this photo.
                Measurements:
                \(facts)
                """
                Attachment(image)
            }
            return response.content
        } catch {
            return nil
        }
    }
}
