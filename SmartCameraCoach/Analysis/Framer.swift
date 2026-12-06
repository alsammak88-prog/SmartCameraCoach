import AVFoundation
import CoreImage
import Foundation
import Vision

/// Finds the best framing inside the current view, about once a second.
///
/// It takes a small colour frame, finds the subject (faces, or the most
/// prominent object), builds candidate crops (different sizes and positions,
/// including ones that put the subject on a thirds point), scores them with
/// composition rules, then re-scores the best few with Apple's photo
/// aesthetics model. The winner is the yellow target frame.
final class Framer {

    struct Subject {
        var rect: CGRect          // normalised, top-left origin, upright image
        var isFace: Bool
    }

    struct Result {
        var crop: CGRect?
        var subject: Subject?
        var rotationX: Double     // gyro totals when the frame was taken
        var rotationY: Double
        var zoom: Double
    }

    var onResult: ((Result) -> Void)?
    var motionSample: (() -> MotionSensor.Sample)?

    private let lock = NSLock()
    private var busy = false
    private var currentBox: CGRect?
    private var zoom: Double = 1
    private var maxZoom: Double = 8
    private var aestheticsAvailable = true
    private let context = CIContext()

    /// Called by the coach with the frame on screen now (in view coordinates).
    func update(box: CGRect?, zoom: Double, maxZoom: Double) {
        lock.withLock {
            currentBox = box
            self.zoom = zoom
            self.maxZoom = maxZoom
        }
    }

    /// Called on the analysis queue with a camera frame.
    func submit(_ buffer: CVPixelBuffer) {
        let start: Bool = lock.withLock {
            if busy { return false }
            busy = true
            return true
        }
        guard start else { return }

        let motion = motionSample?() ?? MotionSensor.Sample()
        let (box, zoom, maxZoom) = lock.withLock { (currentBox, self.zoom, self.maxZoom) }

        // Render a small upright colour image now so the camera buffer is released quickly.
        let upright = CIImage(cvPixelBuffer: buffer).oriented(.right)
        let scale = Tuning.framingWidth / max(upright.extent.width, 1)
        let small = upright.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let image = context.createCGImage(small, from: small.extent) else {
            lock.withLock { busy = false }
            return
        }

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let found = await self.analyze(image, currentBox: box, zoom: zoom, maxZoom: maxZoom)
            self.lock.withLock { self.busy = false }
            let result = Result(crop: found.crop, subject: found.subject,
                                rotationX: motion.rotationX, rotationY: motion.rotationY, zoom: zoom)
            DispatchQueue.main.async { self.onResult?(result) }
        }
    }

    // MARK: - Search

    private func analyze(_ image: CGImage, currentBox: CGRect?, zoom: Double, maxZoom: Double)
        async -> (crop: CGRect?, subject: Subject?) {
        let subject = findSubject(in: image)
        let minScale = CGFloat(max(0.45, zoom / max(maxZoom, 1)))
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)

        var candidates: [CGRect] = [full]
        for s in Tuning.framingScales where s >= minScale - 0.001 {
            let free = 1 - s
            for i in 0...2 {
                for j in 0...2 {
                    candidates.append(CGRect(x: free * CGFloat(i) / 2, y: free * CGFloat(j) / 2, width: s, height: s))
                }
            }
            if let subject {
                for target in Self.targets(for: subject, cropSize: s) {
                    let x = subject.rect.midX - target.x * s
                    let y = subject.rect.midY - target.y * s
                    candidates.append(CGRect(x: min(max(x, 0), free), y: min(max(y, 0), free), width: s, height: s))
                }
            }
        }
        // The frame already on screen competes too, so the guide does not jump around.
        var current: CGRect?
        if let box = currentBox, box.width >= minScale - 0.01, box.width <= 1.01 {
            let s = min(box.width, 1)
            let inside = CGRect(x: min(max(box.minX, 0), 1 - s), y: min(max(box.minY, 0), 1 - s), width: s, height: s)
            current = inside
            candidates.append(inside)
        }

        var ranked = candidates.map { ($0, Self.ruleScore($0, subject: subject)) }
        ranked.sort { $0.1 > $1.1 }
        var shortlist = Array(ranked.prefix(Tuning.framingAestheticCount))
        if let current, !shortlist.contains(where: { $0.0 == current }),
           let entry = ranked.first(where: { $0.0 == current }) {
            shortlist.append(entry)
        }

        var scored: [(CGRect, Double)] = []
        for (rect, rules) in shortlist {
            var total = rules
            if let crop = image.cropping(to: Self.pixelRect(rect, image)), let beauty = await aesthetics(crop) {
                total += Tuning.aestheticWeight * beauty
            }
            scored.append((rect, total))
        }
        guard var best = scored.max(by: { $0.1 < $1.1 }) else { return (nil, subject) }
        if let current, let kept = scored.first(where: { $0.0 == current }),
           kept.1 + Tuning.framingKeepMargin >= best.1 {
            best = kept
        }
        return (best.0, subject)
    }

    private func aesthetics(_ image: CGImage) async -> Double? {
        guard lock.withLock({ aestheticsAvailable }) else { return nil }
        do {
            let request = CalculateImageAestheticsScoresRequest()
            let observation = try await request.perform(on: image)
            return Double(observation.overallScore)
        } catch {
            lock.withLock { aestheticsAvailable = false }
            return nil
        }
    }

    // MARK: - Rules

    /// Where the subject's centre should sit inside a crop (crop coordinates 0 to 1).
    private static func targets(for subject: Subject, cropSize s: CGFloat) -> [CGPoint] {
        let third: CGFloat = 1.0 / 3.0
        let width = subject.rect.width / s
        let height = subject.rect.height / s
        if subject.isFace {
            // Eyes (about 40% down the face) on the upper third line.
            let y = third + 0.1 * height
            return width > 0.4 ? [CGPoint(x: 0.5, y: y)] : [CGPoint(x: third, y: y), CGPoint(x: 2 * third, y: y)]
        }
        if width * height > 0.35 {
            return [CGPoint(x: 0.5, y: 0.5)]
        }
        return [CGPoint(x: third, y: third), CGPoint(x: 2 * third, y: third),
                CGPoint(x: third, y: 2 * third), CGPoint(x: 2 * third, y: 2 * third)]
    }

    private static func ruleScore(_ crop: CGRect, subject: Subject?) -> Double {
        // Slight preference for wider framings: less zoom, more detail.
        let sizeBonus = 0.15 * Double(crop.width)
        guard let subject else { return sizeBonus }
        let r = subject.rect
        let subjectArea = Double(r.width * r.height)
        let inside = r.intersection(crop)
        let insideArea = inside.isNull ? 0 : Double(inside.width * inside.height)

        // Cutting the subject is the worst mistake, cutting a face even more.
        let cut = subjectArea > 0 ? 1 - insideArea / subjectArea : 0
        let penalty = cut > 0.02 ? (subject.isFace ? 3.0 : 1.5) * cut : 0

        // Placement: distance from the nearest strong point.
        let u = CGPoint(x: (r.midX - crop.minX) / crop.width, y: (r.midY - crop.minY) / crop.height)
        let distance = targets(for: subject, cropSize: crop.width)
            .map { Double(hypot($0.x - u.x, $0.y - u.y)) }
            .min() ?? 1
        let placement = max(0, 1 - distance / 0.25)

        // Fill: how much of the picture the subject takes.
        let fill = insideArea / Double(crop.width * crop.height)
        let (low, high) = subject.isFace ? (0.03, 0.25) : (0.10, 0.45)
        let fillScore: Double
        if fill < low { fillScore = fill / low }
        else if fill > high { fillScore = max(0, 1 - (fill - high) / 0.4) }
        else { fillScore = 1 }

        return 0.45 * placement + 0.30 * fillScore + sizeBonus - penalty
    }

    // MARK: - Subject

    private func findSubject(in image: CGImage) -> Subject? {
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        let faces = VNDetectFaceRectanglesRequest()
        let objects = VNGenerateObjectnessBasedSaliencyImageRequest()
        try? handler.perform([faces, objects])

        let faceRects = (faces.results ?? []).map { Self.topLeft($0.boundingBox) }
        if let first = faceRects.first {
            return Subject(rect: faceRects.dropFirst().reduce(first) { $0.union($1) }, isFace: true)
        }
        let boxes = (objects.results?.first?.salientObjects ?? [])
            .map { Self.topLeft($0.boundingBox) }
            .filter { $0.width * $0.height > 0.005 && $0.width * $0.height < 0.7 }
        guard let largest = boxes.max(by: { $0.width * $0.height < $1.width * $1.height }) else { return nil }
        return Subject(rect: largest, isFace: false)
    }

    private static func topLeft(_ box: CGRect) -> CGRect {
        CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
    }

    private static func pixelRect(_ rect: CGRect, _ image: CGImage) -> CGRect {
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        return CGRect(x: rect.minX * w, y: rect.minY * h, width: rect.width * w, height: rect.height * h).integral
    }
}
