import Combine
import Foundation
import UIKit
import Vision

/// After each photo: a critic's verdict, the first and latest shot of the
/// session side by side, and a running log of scores to see progress.
@MainActor
final class ShotReview: ObservableObject {

    struct Entry: Codable, Identifiable {
        var id = UUID()
        var date: Date
        var score: Int            // 1 to 10
    }

    @Published private(set) var latest: UIImage?
    @Published private(set) var first: UIImage?
    @Published private(set) var critique: PhotoCritique?
    /// Apple's score mapped to 1 to 10, used when the critic is not available.
    @Published private(set) var appleScore: Int?
    @Published private(set) var isWorking = false
    @Published private(set) var history: [Entry] = []

    private static let historyKey = "reviewHistory"
    private var token = 0

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.historyKey),
           let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            history = saved
        }
    }

    /// The score shown on the thumbnail badge.
    var score: Int? { critique?.score ?? appleScore }

    /// A new scan starts a new before/after session.
    func beginSession() {
        first = nil
    }

    func review(_ image: UIImage, facts: String) {
        if first == nil { first = image }
        latest = image
        critique = nil
        appleScore = nil
        isWorking = true
        token += 1
        let current = token
        guard let cg = image.cgImage else { isWorking = false; return }
        Task {
            async let verdict = Photographer.critique(cg, facts: facts)
            async let beauty = Self.aesthetics(cg)
            let (c, a) = await (verdict, beauty)
            guard current == self.token else { return }
            self.critique = c
            self.appleScore = a.map { Int(((($0 + 1) / 2) * 9 + 1).rounded()) }
            self.isWorking = false
            if let s = self.score { self.log(s) }
        }
    }

    var average: Double? {
        guard !history.isEmpty else { return nil }
        return Double(history.map(\.score).reduce(0, +)) / Double(history.count)
    }

    private func log(_ score: Int) {
        history.append(Entry(date: Date(), score: min(max(score, 1), 10)))
        if history.count > 200 { history.removeFirst(history.count - 200) }
        if let data = try? JSONEncoder().encode(history) {
            UserDefaults.standard.set(data, forKey: Self.historyKey)
        }
    }

    private static func aesthetics(_ image: CGImage) async -> Double? {
        do {
            let observation = try await CalculateImageAestheticsScoresRequest().perform(on: image)
            return Double(observation.overallScore)
        } catch {
            return nil
        }
    }
}
