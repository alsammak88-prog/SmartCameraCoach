import Combine
import CoreGraphics
import Foundation
import UIKit

/// Learns what the user likes from thumbs up / thumbs down on their own photos.
/// Everything stays on the phone. Each rated photo is stored as a few numbers
/// (how bright, how contrasty, how warm, which lens, how much it fills the
/// frame...) and the summary is handed to the photographer as the user's taste.
@MainActor
final class StyleProfile: ObservableObject {

    struct Sample: Codable, Identifiable {
        var id = UUID()
        var liked: Bool
        // Measured on the photo itself, all 0 to 1 except warmth (-1 cool to 1 warm).
        var brightness: Double
        var contrast: Double
        var warmth: Double
        var saturation: Double
        // Measured while shooting.
        var lens: Double
        var tilt: Double
        var fill: Double
        var clutter: Double
    }

    @Published private(set) var samples: [Sample] = []
    private static let key = "styleSamples"
    /// Likes needed before the profile starts steering the photographer.
    static let minLikes = 3

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([Sample].self, from: data) {
            samples = saved
        }
    }

    var likes: [Sample] { samples.filter(\.liked) }
    var dislikes: [Sample] { samples.filter { !$0.liked } }
    var isActive: Bool { likes.count >= Self.minLikes }

    func add(_ sample: Sample) {
        samples.append(sample)
        if samples.count > 300 { samples.removeFirst(samples.count - 300) }
        save()
    }

    /// Changes the rating of the newest sample (the user tapped the other thumb).
    func rateLast(liked: Bool) {
        guard !samples.isEmpty else { return }
        samples[samples.count - 1].liked = liked
        save()
    }

    func reset() {
        samples = []
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(samples) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    // MARK: - Summary for the photographer

    /// Plain lines about the user's taste. Empty until there are enough likes.
    func summary() -> String {
        guard isActive else { return "" }
        let liked = likes
        func mean(_ path: KeyPath<Sample, Double>, _ list: [Sample]) -> Double {
            list.isEmpty ? 0 : list.map { $0[keyPath: path] }.reduce(0, +) / Double(list.count)
        }
        var lines: [String] = []

        let brightness = mean(\.brightness, liked)
        lines.append(brightness < 0.36 ? "likes dark, moody photos"
                     : brightness > 0.58 ? "likes bright, airy photos" : "likes medium brightness")
        let contrast = mean(\.contrast, liked)
        lines.append(contrast > 0.27 ? "likes strong contrast" : "likes soft contrast")
        let warmth = mean(\.warmth, liked)
        if warmth > 0.08 { lines.append("likes warm colours") }
        else if warmth < -0.08 { lines.append("likes cool colours") }

        let lensCounts = Dictionary(grouping: liked, by: { Self.lensName($0.lens) }).mapValues(\.count)
        if let best = lensCounts.max(by: { $0.value < $1.value }), best.value * 2 >= liked.count {
            lines.append("usually shoots at \(best.key)")
        }
        let fill = mean(\.fill, liked)
        if fill > 0.3 { lines.append("likes the subject big in the frame") }
        else if fill > 0 { lines.append("likes some space around the subject") }
        let clutter = mean(\.clutter, liked)
        lines.append(clutter < 0.25 ? "prefers plain backgrounds"
                     : clutter > 0.5 ? "likes busy, story-telling backgrounds" : "accepts some background detail")

        let skipped = dislikes
        if skipped.count >= 2 {
            let b = mean(\.brightness, skipped)
            if abs(b - brightness) > 0.1 {
                lines.append(b > brightness ? "dislikes photos that are too bright" : "dislikes photos that are too dark")
            }
        }
        return "The user's taste, learned from \(liked.count) liked photos: " + lines.joined(separator: "; ") + "."
    }

    static func lensName(_ zoom: Double) -> String {
        zoom < 0.8 ? "0.5x" : zoom < 1.5 ? "1x" : zoom < 3 ? "2x" : zoom < 6 ? "4x" : "8x"
    }

    // MARK: - Measuring a photo

    /// Brightness, contrast, warmth and saturation of a photo, from a 48 pixel copy.
    static func measure(_ image: UIImage) -> (brightness: Double, contrast: Double, warmth: Double, saturation: Double)? {
        guard let cg = image.cgImage else { return nil }
        let side = 48
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .low
        context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))

        var lumas: [Double] = []
        var rSum = 0.0, bSum = 0.0, satSum = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255, g = Double(pixels[i + 1]) / 255, b = Double(pixels[i + 2]) / 255
            lumas.append(0.2126 * r + 0.7152 * g + 0.0722 * b)
            rSum += r; bSum += b
            let top = max(r, g, b), bottom = min(r, g, b)
            satSum += top > 0 ? (top - bottom) / top : 0
        }
        let n = Double(lumas.count)
        let mean = lumas.reduce(0, +) / n
        let variance = lumas.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / n
        let warmth = (rSum - bSum) / n
        return (mean, variance.squareRoot(), warmth, satSum / n)
    }
}
