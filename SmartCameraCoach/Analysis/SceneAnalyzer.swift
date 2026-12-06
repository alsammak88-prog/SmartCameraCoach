import AVFoundation
import CoreGraphics
import Foundation
import Vision

/// Receives video frames, shrinks each one to a small upright grayscale grid,
/// and measures brightness, clipping, motion, faces and the main subject.
/// Runs about five times per second on its own queue (spec section 5.1).
final class SceneAnalyzer: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {

    static let gridWidth = 180
    static let gridHeight = 240

    let queue = DispatchQueue(label: "SmartCameraCoach.analysis")
    /// Called on the analysis queue.
    var onStats: ((FrameStats) -> Void)?
    /// Hands a frame to the framing guide about once a second (analysis queue).
    var onFrame: ((CVPixelBuffer) -> Void)?
    private var lastFrameHandOff: CFTimeInterval = 0

    private var lastTick: CFTimeInterval = 0
    private var tickCount = 0
    private var previousGrid: [UInt8]?
    private var previousMean: Double = 0
    private var lastSaliency: CGRect?
    private var smoothedMotion: Double = 0

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let now = CACurrentMediaTime()
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if now - lastFrameHandOff >= Tuning.framingInterval {
            lastFrameHandOff = now
            onFrame?(buffer)
        }
        guard now - lastTick >= Tuning.analysisInterval else { return }
        lastTick = now
        analyze(buffer)
    }

    // MARK: - Analysis

    private func analyze(_ buffer: CVPixelBuffer) {
        guard let grid = makeGrid(from: buffer) else { return }
        let w = Self.gridWidth
        let h = Self.gridHeight
        tickCount += 1

        var stats = FrameStats()

        // Whole-frame histogram numbers.
        var sum = 0
        var clipped = 0
        var crushed = 0
        var white = 0
        var bins = [Double](repeating: 0, count: 32)
        for value in grid {
            bins[Int(value) >> 3] += 1
            sum += Int(value)
            if value >= 250 { clipped += 1 }
            if value <= 5 { crushed += 1 }
            if value >= 216 { white += 1 }
        }
        let count = Double(grid.count)
        let mean = Double(sum) / count
        stats.meanLuma = mean / 255
        stats.clippedFraction = Double(clipped) / count
        stats.crushedFraction = Double(crushed) / count
        stats.whiteFraction = Double(white) / count
        let peak = max(bins.max() ?? 1, 1)
        stats.histogram = bins.map { $0 / peak }

        // Vision: faces and attention saliency on every pass.
        var faces: [CGRect] = []
        if let image = makeImage(from: grid) {
            let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
            let faceRequest = VNDetectFaceRectanglesRequest()
            var requests: [VNRequest] = [faceRequest]
            let saliencyRequest = VNGenerateAttentionBasedSaliencyImageRequest()
            let runSaliency = true
            if runSaliency { requests.append(saliencyRequest) }
            try? handler.perform(requests)

            faces = (faceRequest.results ?? []).map { Self.topLeftRect(from: $0.boundingBox) }
            if runSaliency {
                let objects = saliencyRequest.results?.first?.salientObjects ?? []
                let best = objects.max(by: { $0.boundingBox.width * $0.boundingBox.height
                                             < $1.boundingBox.width * $1.boundingBox.height })
                lastSaliency = best.map { Self.topLeftRect(from: $0.boundingBox) }
            }
        }
        stats.faces = faces

        // The subject: the biggest face, otherwise the salient region (if it is not the whole frame).
        let face = faces.max(by: { $0.width * $0.height < $1.width * $1.height })
        var subject: CGRect? = face
        if subject == nil, let salient = lastSaliency, salient.width * salient.height < 0.6 {
            subject = salient
        }
        stats.subjectRect = face == nil ? subject : nil

        // Region measurements.
        let region = subject.map { Self.pixelRect($0, width: w, height: h, grow: 0.0) }
        let ring = subject.map { Self.pixelRect($0, width: w, height: h, grow: 0.2) }

        var subjectSum = 0, subjectCount = 0
        var backgroundSum = 0, backgroundCount = 0
        var edgeSum = 0, edgeCount = 0
        var glare = 0, glareCount = 0
        var diffSum = 0.0, diffCount = 0
        let previous = previousGrid
        let previousMeanValue = previousMean

        for y in 0..<(h - 1) {
            for x in 0..<(w - 1) {
                let value = Int(grid[y * w + x])
                let inRegion = region.map { $0.contains(x: x, y: y) } ?? false
                let inRing = ring.map { $0.contains(x: x, y: y) } ?? false

                if subject != nil {
                    if inRegion { subjectSum += value; subjectCount += 1 }
                    else { backgroundSum += value; backgroundCount += 1 }
                    if inRing {
                        glareCount += 1
                        if value >= 250 { glare += 1 }
                    }
                }
                if !inRing && (x % 2 == 0) && (y % 2 == 0) {
                    let dx = abs(value - Int(grid[y * w + x + 1]))
                    let dy = abs(value - Int(grid[(y + 1) * w + x]))
                    edgeSum += dx + dy
                    edgeCount += 1
                }
                if let previous, subject == nil || inRegion {
                    let now = Double(value) - mean
                    let before = Double(previous[y * w + x]) - previousMeanValue
                    diffSum += abs(now - before)
                    diffCount += 1
                }
            }
        }

        if subjectCount > 0 && backgroundCount > 0 {
            stats.subjectLuma = Double(subjectSum) / Double(subjectCount) / 255
            stats.backgroundLuma = Double(backgroundSum) / Double(backgroundCount) / 255
        }
        if edgeCount > 0 { stats.backgroundEdgeDensity = Double(edgeSum) / Double(edgeCount) / 2 / 255 }
        if glareCount > 0 { stats.glareFraction = Double(glare) / Double(glareCount) }

        if diffCount > 0 {
            let raw = min(1, (diffSum / Double(diffCount)) / Tuning.motionDiffFull)
            smoothedMotion = smoothedMotion * 0.5 + raw * 0.5
        }
        stats.motion = smoothedMotion

        previousGrid = grid
        previousMean = mean
        onStats?(stats)
    }

    // MARK: - Grid and image

    /// Samples the luma plane into an upright (portrait) grid. The sensor buffer
    /// is landscape, so this applies the same rotation as EXIF "right".
    private func makeGrid(from buffer: CVPixelBuffer) -> [UInt8]? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferGetPlaneCount(buffer) > 0,
              let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }

        let bufferWidth = CVPixelBufferGetWidthOfPlane(buffer, 0)
        let bufferHeight = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let pointer = base.assumingMemoryBound(to: UInt8.self)
        let w = Self.gridWidth
        let h = Self.gridHeight

        var grid = [UInt8](repeating: 0, count: w * h)
        for gy in 0..<h {
            let column = min(bufferWidth - 1, gy * bufferWidth / h)
            for gx in 0..<w {
                let row = bufferHeight - 1 - min(bufferHeight - 1, gx * bufferHeight / w)
                grid[gy * w + gx] = pointer[row * stride + column]
            }
        }
        return grid
    }

    private func makeImage(from grid: [UInt8]) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(grid) as CFData) else { return nil }
        return CGImage(width: Self.gridWidth,
                       height: Self.gridHeight,
                       bitsPerComponent: 8,
                       bitsPerPixel: 8,
                       bytesPerRow: Self.gridWidth,
                       space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider,
                       decode: nil,
                       shouldInterpolate: false,
                       intent: .defaultIntent)
    }

    /// Vision rectangles have their origin at the bottom left; ours is top left.
    private static func topLeftRect(from box: CGRect) -> CGRect {
        CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
    }

    private struct PixelRect {
        let minX: Int, maxX: Int, minY: Int, maxY: Int
        func contains(x: Int, y: Int) -> Bool { x >= minX && x < maxX && y >= minY && y < maxY }
    }

    private static func pixelRect(_ rect: CGRect, width: Int, height: Int, grow: CGFloat) -> PixelRect {
        let dx = rect.width * grow
        let dy = rect.height * grow
        let x0 = max(0, (rect.minX - dx) * CGFloat(width))
        let x1 = min(CGFloat(width), (rect.maxX + dx) * CGFloat(width))
        let y0 = max(0, (rect.minY - dy) * CGFloat(height))
        let y1 = min(CGFloat(height), (rect.maxY + dy) * CGFloat(height))
        return PixelRect(minX: Int(x0), maxX: Int(x1), minY: Int(y0), maxY: Int(y1))
    }
}
