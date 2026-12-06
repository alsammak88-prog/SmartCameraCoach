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
        /// Real height / width of the subject box (the image is 3:4 portrait).
        var aspect: Double { Double(rect.height * 4) / max(Double(rect.width * 3), 0.001) }
    }

    /// Edge strength and bright pixels of the scored frame, as integral images
    /// so any rectangle can be summed quickly.
    private struct Maps {
        let width: Int
        let height: Int
        let gradient: [Double]    // (width+1) * (height+1)
        let bright: [Double]

        func sum(_ table: [Double], _ r: CGRect) -> Double {
            let x0 = min(max(Int((r.minX * CGFloat(width)).rounded()), 0), width)
            let x1 = min(max(Int((r.maxX * CGFloat(width)).rounded()), 0), width)
            let y0 = min(max(Int((r.minY * CGFloat(height)).rounded()), 0), height)
            let y1 = min(max(Int((r.maxY * CGFloat(height)).rounded()), 0), height)
            guard x1 > x0, y1 > y0 else { return 0 }
            let w = width + 1
            return table[y1 * w + x1] - table[y0 * w + x1] - table[y1 * w + x0] + table[y0 * w + x0]
        }

        func pixels(_ r: CGRect) -> Double {
            Double(max(0, r.width * CGFloat(width))) * Double(max(0, r.height * CGFloat(height)))
        }
    }

    struct Result {
        var crop: CGRect?
        var subject: Subject?
        var rotationX: Double     // gyro totals when the frame was taken
        var rotationY: Double
        var zoom: Double
        var backgroundClutter: Double   // 0 plain to 1 very busy, behind the subject in the chosen frame
        var view: ViewQuality = ViewQuality()
    }

    /// How good the whole current view is as a photo, not just the best crop inside it.
    struct ViewQuality {
        var aesthetics: Double?   // Apple's score, about -1 (poor) to 1 (great)
        var clutter: Double = 0   // 0 plain to 1 very busy, outside the subject
        var objects: Int = 0      // separate things Apple's model sees in the foreground
        var subjectFill: Double = 0
        var labels: [String] = []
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

    private var snapshotRequest: ((CGImage?) -> Void)?

    /// Asks for the next camera frame as an upright picture, about 768 pixels wide.
    func snapshot(_ completion: @escaping (CGImage?) -> Void) {
        lock.withLock { snapshotRequest = completion }
    }

    /// Called on the analysis queue with a camera frame.
    func submit(_ buffer: CVPixelBuffer) {
        if let request = lock.withLock({ () -> ((CGImage?) -> Void)? in
            let r = snapshotRequest
            snapshotRequest = nil
            return r
        }) {
            let upright = CIImage(cvPixelBuffer: buffer).oriented(.right)
            let scale = 768 / max(upright.extent.width, 1)
            let small = upright.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let image = context.createCGImage(small, from: small.extent)
            DispatchQueue.main.async { request(image) }
        }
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
                                rotationX: motion.rotationX, rotationY: motion.rotationY, zoom: zoom,
                                backgroundClutter: found.clutter, view: found.view)
            DispatchQueue.main.async { self.onResult?(result) }
        }
    }

    // MARK: - Search

    private func analyze(_ image: CGImage, currentBox: CGRect?, zoom: Double, maxZoom: Double)
        async -> (crop: CGRect?, subject: Subject?, clutter: Double, view: ViewQuality) {
        let scan = findSubject(in: image)
        let subject = scan.subject
        let maps = Self.makeMaps(image)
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

        var ranked = candidates.map { ($0, Self.ruleScore($0, subject: subject, maps: maps)) }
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
        // Judge the whole view as it is now.
        var view = ViewQuality()
        view.aesthetics = await aesthetics(image)
        view.clutter = maps.map { Self.clutter(full, subject: subject, maps: $0) } ?? 0
        view.objects = scan.objects
        view.labels = scan.labels
        view.subjectFill = subject.map { Double($0.rect.width * $0.rect.height) } ?? 0

        guard var best = scored.max(by: { $0.1 < $1.1 }) else { return (nil, subject, 0, view) }
        if let current, let kept = scored.first(where: { $0.0 == current }),
           kept.1 + Tuning.framingKeepMargin >= best.1 {
            best = kept
        }
        let clutter = maps.map { Self.clutter(best.0, subject: subject, maps: $0) } ?? 0
        return (best.0, subject, clutter, view)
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
        if height > 0.5 {
            // Tall subject: on a vertical third, centred top to bottom.
            return [CGPoint(x: third, y: 0.5), CGPoint(x: 2 * third, y: 0.5)]
        }
        return [CGPoint(x: third, y: third), CGPoint(x: 2 * third, y: third),
                CGPoint(x: third, y: 2 * third), CGPoint(x: 2 * third, y: 2 * third)]
    }

    private static func ruleScore(_ crop: CGRect, subject: Subject?, maps: Maps?) -> Double {
        // Slight preference for wider framings: less zoom, more detail.
        let sizeBonus = 0.15 * Double(crop.width)
        var edgePenalty = 0.0
        var clutterPenalty = 0.0
        if let maps {
            // Things cut by the frame edge, and bright spots (lamps, windows) on the edge.
            let band = crop.width * 0.04
            let inner = crop.insetBy(dx: band, dy: band)
            let ringPixels = max(maps.pixels(crop) - maps.pixels(inner), 1)
            let ringGradient = (maps.sum(maps.gradient, crop) - maps.sum(maps.gradient, inner)) / ringPixels
            let ringBright = (maps.sum(maps.bright, crop) - maps.sum(maps.bright, inner)) / ringPixels
            edgePenalty = 0.35 * min(1, max(0, ringGradient - 0.008) / 0.02) + 1.5 * min(0.3, ringBright)
            clutterPenalty = 0.3 * clutter(crop, subject: subject, maps: maps)
        }
        guard let subject else { return sizeBonus - edgePenalty - clutterPenalty }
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

        return 0.45 * placement + 0.30 * fillScore + sizeBonus - penalty - edgePenalty - clutterPenalty
    }

    /// How busy the picture is outside the subject: 0 plain wall, 1 very busy.
    private static func clutter(_ crop: CGRect, subject: Subject?, maps: Maps) -> Double {
        var gradient = maps.sum(maps.gradient, crop)
        var pixels = maps.pixels(crop)
        if let subject {
            let inside = subject.rect.intersection(crop)
            if !inside.isNull {
                gradient -= maps.sum(maps.gradient, inside)
                pixels -= maps.pixels(inside)
            }
        }
        let mean = gradient / max(pixels, 1)
        return min(1, max(0, (mean - Tuning.plainGradient) / (Tuning.busyGradient - Tuning.plainGradient)))
    }

    private static func makeMaps(_ image: CGImage) -> Maps? {
        let w = image.width
        let h = image.height
        guard w > 2, h > 2,
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let luma = data.bindMemory(to: UInt8.self, capacity: w * h)
        let stride = w + 1
        var gradient = [Double](repeating: 0, count: stride * (h + 1))
        var bright = [Double](repeating: 0, count: stride * (h + 1))
        for y in 0..<h {
            var rowGradient = 0.0
            var rowBright = 0.0
            for x in 0..<w {
                let v = Int(luma[y * w + x])
                let right = Int(luma[y * w + min(x + 1, w - 1)])
                let down = Int(luma[min(y + 1, h - 1) * w + x])
                rowGradient += Double(abs(v - right) + abs(v - down)) / 510
                rowBright += v >= 245 ? 1 : 0
                gradient[(y + 1) * stride + x + 1] = gradient[y * stride + x + 1] + rowGradient
                bright[(y + 1) * stride + x + 1] = bright[y * stride + x + 1] + rowBright
            }
        }
        return Maps(width: w, height: h, gradient: gradient, bright: bright)
    }

    // MARK: - Subject

    private struct Scan {
        var subject: Subject?
        var labels: [String]
        var objects: Int
    }

    private func findSubject(in image: CGImage) -> Scan {
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        let faces = VNDetectFaceRectanglesRequest()
        let objects = VNGenerateObjectnessBasedSaliencyImageRequest()
        try? handler.perform([faces, objects])

        // Separate calls, so one model failing does not stop the others.
        let classify = VNClassifyImageRequest()
        try? handler.perform([classify])
        let labels = (classify.results ?? [])
            .filter { $0.confidence >= Tuning.labelConfidence }
            .map { $0.identifier.lowercased() }
        let instances = VNGenerateForegroundInstanceMaskRequest()
        try? handler.perform([instances])
        let count = instances.results?.first?.allInstances.count ?? 0

        return Scan(subject: Self.pickSubject(faces: faces, objects: objects), labels: labels, objects: count)
    }

    private static func pickSubject(faces: VNDetectFaceRectanglesRequest,
                                    objects: VNGenerateObjectnessBasedSaliencyImageRequest) -> Subject? {
        let faceRects = (faces.results ?? []).map { topLeft($0.boundingBox) }
        if let first = faceRects.first {
            return Subject(rect: faceRects.dropFirst().reduce(first) { $0.union($1) }, isFace: true)
        }
        let boxes = (objects.results?.first?.salientObjects ?? [])
            .map { topLeft($0.boundingBox) }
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
