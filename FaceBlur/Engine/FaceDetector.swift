import CoreImage
import ImageIO
import UniformTypeIdentifiers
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
        let source = CGImageSourceCreateWithData(data as CFData, nil)
        let type = source.flatMap { CGImageSourceGetType($0) as String? }
        let isRaw = type.map { UTType($0)?.conforms(to: .rawImage) ?? false } ?? false

        var decoded: CIImage?
        if isRaw, let raw = CIRAWFilter(imageData: data, identifierHint: type) {
            decoded = raw.outputImage   // full-quality RAW develop, orientation applied
        }
        if decoded == nil {
            decoded = CIImage(data: data, options: [.applyOrientationProperty: true])
        }
        guard var full = decoded else { return nil }
        let space = full.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3)!
        full = full.transformed(by: CGAffineTransform(translationX: -full.extent.minX, y: -full.extent.minY))

        // Metadata to carry over, minus location and orientation (pixels are already upright).
        var meta: [String: Any] = [:]
        var depth = 8
        if let source, let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] {
            depth = props[kCGImagePropertyDepth as String] as? Int ?? 8
            for key in [kCGImagePropertyExifDictionary, kCGImagePropertyIPTCDictionary] {
                if let d = props[key as String] { meta[key as String] = d }
            }
            if var tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
                tiff[kCGImagePropertyTIFFOrientation as String] = 1
                meta[kCGImagePropertyTIFFDictionary as String] = tiff
            }
        }
        let format = OutputFormat.from(sourceType: type, isRaw: isRaw)
        let deep = isRaw || format == .tiff || (format == .heic && depth > 8) || (format == .png && depth > 8)
        let sourceLabel = isRaw ? "DNG" : (type.flatMap { UTType($0)?.preferredFilenameExtension?.uppercased() } ?? "Photo")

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
                         faces: faces.map { FaceRegion(rect: $0) },
                         sourceLabel: sourceLabel,
                         format: format,
                         deep: deep,
                         colorSpace: space,
                         metadata: meta)
    }
}
