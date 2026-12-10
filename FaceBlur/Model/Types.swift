import CoreGraphics
import CoreImage
import UIKit

/// How a face is covered.
enum BlurStyle: String, CaseIterable, Identifiable, Codable {
    case documentary, news, tone, pixel, softPixel, black

    var id: String { rawValue }

    var title: String {
        switch self {
        case .documentary: return "Documentary"
        case .news: return "News"
        case .tone: return "Tone"
        case .pixel: return "Pixel"
        case .softPixel: return "Soft Pixel"
        case .black: return "Black"
        }
    }

    /// Styles drawn with a hard edge instead of a feathered one.
    var hardEdge: Bool { self == .pixel || self == .black }
}

enum MaskShape: String, CaseIterable, Identifiable, Codable {
    case oval, rect

    var id: String { rawValue }
    var title: String { self == .oval ? "Oval" : "Rectangle" }
}

struct BlurSettings: Equatable, Codable {
    var style: BlurStyle = .documentary
    var shape: MaskShape = .oval
    /// 1...10
    var strength: Double = 7
    /// Extra area around each face, percent of the face size.
    var padding: Double = 20

    /// News always uses a soft rectangle.
    var effectiveShape: MaskShape { style == .news ? .rect : shape }
    var effectivePadding: Double { style == .news ? max(padding, 30) : padding }
}

/// One face (or manual area). Coordinates are normalized 0...1 with a
/// top-left origin, in the upright image, so they work at any resolution.
struct FaceRegion: Identifiable, Equatable {
    let id = UUID()
    var rect: CGRect
    var enabled = true
    var manual = false

    /// The area actually covered, after padding (more padding on top for the forehead and hair).
    func padded(_ percent: Double) -> CGRect {
        let k = CGFloat(percent / 100)
        let px = rect.width * k
        let py = rect.height * k
        let r = CGRect(x: rect.minX - px,
                       y: rect.minY - py * 1.2,
                       width: rect.width + px * 2,
                       height: rect.height + py * 2.2)
        return r.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /// Builds a region whose padded area equals `covered` (used for areas drawn by hand).
    static func fromCovered(_ covered: CGRect, padding percent: Double) -> FaceRegion {
        let k = CGFloat(percent / 100)
        let w = covered.width / (1 + 2 * k)
        let h = covered.height / (1 + 2.2 * k)
        let r = CGRect(x: covered.minX + w * k, y: covered.minY + h * k * 1.2, width: w, height: h)
        return FaceRegion(rect: r, enabled: true, manual: true)
    }
}

/// The format a photo is saved in: the same as the original, at the highest quality.
/// RAW (DNG/ProRAW) is saved as a lossless 16-bit TIFF, because blurred pixels can't be written back into raw sensor data.
enum OutputFormat: String {
    case jpeg, heic, png, tiff

    var uti: String {
        switch self {
        case .jpeg: return "public.jpeg"
        case .heic: return "public.heic"
        case .png: return "public.png"
        case .tiff: return "public.tiff"
        }
    }
    var ext: String {
        switch self {
        case .jpeg: return "jpg"
        case .heic: return "heic"
        case .png: return "png"
        case .tiff: return "tif"
        }
    }
    var lossy: Bool { self == .jpeg || self == .heic }
    var label: String { self == .tiff ? "TIFF 16-bit" : rawValue.uppercased() }

    static func from(sourceType: String?, isRaw: Bool) -> OutputFormat {
        if isRaw { return .tiff }
        switch sourceType ?? "" {
        case "public.jpeg": return .jpeg
        case "public.heic", "public.heif", "public.avci": return .heic
        case "public.png": return .png
        case "public.tiff": return .tiff
        default: return .jpeg
        }
    }
}

struct PhotoItem: Identifiable {
    let id = UUID()
    /// Full-resolution upright image (lazy, decoded on export).
    let full: CIImage
    /// ~1600 px upright bitmap used for the live preview.
    let preview: CIImage
    let thumb: UIImage
    var faces: [FaceRegion]
    /// What the original was (e.g. "DNG", "HEIC") and what it is saved as.
    let sourceLabel: String
    let format: OutputFormat
    /// 16-bit output for RAW, TIFF and 10-bit HEIC sources.
    let deep: Bool
    let colorSpace: CGColorSpace
    /// Original metadata (camera, lens, date), with location removed.
    let metadata: [String: Any]

    var enabledCount: Int { faces.filter { $0.enabled }.count }
    var aspect: CGFloat { preview.extent.width / max(preview.extent.height, 1) }
}

struct ShareFile: Identifiable {
    let id = UUID()
    let url: URL
}
