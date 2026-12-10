import CoreImage
import UIKit
import Vision

/// Finds faces with Apple's on-device Vision framework. Nothing leaves the phone.
enum FaceDetector {
    /// Returns face boxes normalized 0...1 with a top-left origin.
    static func detect(_ image: CIImage) -> [CGRect] {
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        let found = request.results ?? []
        return found.map { obs in
            let b = obs.boundingBox  // normalized, bottom-left origin
            return CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
        }
    }
}

enum PhotoLoader {
    /// Decodes a photo upright, makes the preview and thumbnail, and finds the faces.
    static func load(data: Data, renderer: BlurRenderer) -> PhotoItem? {
        guard var full = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return nil }
        full = full.transformed(by: CGAffineTransform(translationX: -full.extent.minX, y: -full.extent.minY))
        let side = max(full.extent.width, full.extent.height)
        guard side > 1 else { return nil }

        func scaled(_ maxSide: CGFloat) -> CIImage {
            let s = min(1, maxSide / side)
            if s >= 1 { return full }
            return full.applyingFilter("CILanczosScaleTransform",
                                       parameters: [kCIInputScaleKey: s, kCIInputAspectRatioKey: 1.0])
        }

        guard let previewCG = renderer.cgImage(scaled(1600)),
              let thumbCG = renderer.cgImage(scaled(240)) else { return nil }

        let faces = FaceDetector.detect(scaled(3000))
        return PhotoItem(full: full,
                         preview: CIImage(cgImage: previewCG),
                         thumb: UIImage(cgImage: thumbCG),
                         faces: faces.map { FaceRegion(rect: $0) })
    }
}
