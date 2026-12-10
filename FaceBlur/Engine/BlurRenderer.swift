import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import UIKit

/// Covers faces with Core Image on the GPU. The same code draws the preview and the full-size export,
/// because every size is relative to the face box.
final class BlurRenderer: @unchecked Sendable {
    let context = CIContext(options: [.cacheIntermediates: false])

    func apply(_ base: CIImage, faces: [FaceRegion], settings s: BlurSettings) -> CIImage {
        let ext = base.extent
        var out = base
        for face in faces where face.enabled {
            let n = face.padded(s.effectivePadding)
            let box = CGRect(x: ext.minX + n.minX * ext.width,
                             y: ext.minY + (1 - n.maxY) * ext.height,
                             width: n.width * ext.width,
                             height: n.height * ext.height).integral.intersection(ext)
            guard box.width >= 2, box.height >= 2 else { continue }

            let blend = CIFilter.blendWithAlphaMask()
            blend.inputImage = effect(base, box: box, s)
            blend.backgroundImage = out
            blend.maskImage = mask(box: box, s)
            if let o = blend.outputImage { out = o }
        }
        return out.cropped(to: ext)
    }

    // MARK: - Effects

    private func effect(_ img: CIImage, box b: CGRect, _ s: BlurSettings) -> CIImage {
        let clamped = img.clampedToExtent()
        let str = CGFloat(s.strength)

        switch s.style {
        case .documentary, .news:
            // Heavy gaussian: no eyes, nose or mouth left, only the colour and light of the area.
            let extra: CGFloat = s.style == .news ? 0.05 : 0
            let sigma = b.width * (0.06 + 0.025 * str + extra)
            return clamped.applyingGaussianBlur(sigma: Double(sigma)).cropped(to: b)

        case .tone:
            // One smooth colour taken from the face and its surroundings, with a hint of the blurred light.
            let avg = CIFilter.areaAverage()
            avg.inputImage = img
            avg.extent = b.insetBy(dx: -b.width * 0.3, dy: -b.height * 0.3).intersection(img.extent)
            let color = (avg.outputImage ?? CIImage(color: .gray)).clampedToExtent().cropped(to: b)
            let soft = clamped.applyingGaussianBlur(sigma: Double(b.width * 0.5)).cropped(to: b)
            let fade = CIFilter.colorMatrix()
            fade.inputImage = soft
            fade.aVector = CIVector(x: 0, y: 0, z: 0, w: 0.35)
            return (fade.outputImage ?? soft).composited(over: color).cropped(to: b)

        case .pixel, .softPixel:
            let blocks = max(3, 12 - str)
            let scale = max(2, b.width / blocks)
            let px = CIFilter.pixellate()
            px.inputImage = clamped
            px.center = CGPoint(x: b.minX, y: b.minY)
            px.scale = Float(scale)
            let mosaic = (px.outputImage ?? clamped).cropped(to: b)
            if s.style == .pixel { return mosaic }
            return mosaic.clampedToExtent().applyingGaussianBlur(sigma: Double(scale * 0.15)).cropped(to: b)

        case .black:
            return CIImage(color: .black).cropped(to: b)
        }
    }

    // MARK: - Masks

    private func mask(box b: CGRect, _ s: BlurSettings) -> CIImage {
        let hard = s.style.hardEdge
        if s.effectiveShape == .oval {
            let r = b.width / 2
            let g = CIFilter.radialGradient()
            g.center = .zero
            g.radius0 = Float(r * (hard ? 0.995 : 0.78))
            g.radius1 = Float(r)
            g.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: 1)
            g.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: 0)
            let circle = g.outputImage ?? CIImage(color: .white)
            return circle
                .transformed(by: CGAffineTransform(scaleX: 1, y: b.height / b.width))
                .transformed(by: CGAffineTransform(translationX: b.midX, y: b.midY))
                .cropped(to: b)
        }
        if hard {
            return CIImage(color: .white).cropped(to: b)
        }
        let feather = min(b.width, b.height) * (s.style == .news ? 0.16 : 0.10)
        return CIImage(color: .white)
            .cropped(to: b.insetBy(dx: feather, dy: feather))
            .applyingGaussianBlur(sigma: Double(feather * 0.5))
            .cropped(to: b)
    }

    // MARK: - Output

    func cgImage(_ img: CIImage) -> CGImage? {
        context.createCGImage(img, from: img.extent.integral)
    }

    /// Encodes the full-size result in the original's format at the highest quality,
    /// keeping its colour space, bit depth and metadata (location removed).
    func encode(_ img: CIImage, item: PhotoItem) -> Data? {
        if item.deep, let d = write(img, item: item, format: .RGBA16) { return d }
        return write(img, item: item, format: .RGBA8)
    }

    private func write(_ img: CIImage, item: PhotoItem, format: CIFormat) -> Data? {
        guard let cg = context.createCGImage(img, from: img.extent.integral, format: format, colorSpace: item.colorSpace) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, item.format.uti as CFString, 1, nil) else { return nil }
        var props = item.metadata
        props[kCGImagePropertyOrientation as String] = 1
        if item.format.lossy { props[kCGImageDestinationLossyCompressionQuality as String] = 1.0 }
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}
