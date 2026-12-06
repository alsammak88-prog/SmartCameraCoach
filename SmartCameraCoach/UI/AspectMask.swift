import SwiftUI

/// Photo shapes the Aspect control offers. Width over height in portrait.
enum PhotoAspect {
    static func ratio(_ id: String) -> CGFloat {
        switch id {
        case "16:9": return 9.0 / 16.0
        case "1:1": return 1
        case "4:5": return 4.0 / 5.0
        default: return 3.0 / 4.0
        }
    }
}

/// Darkens everything outside the chosen photo shape, like the Camera app's
/// letterbox bars. The preview is a 3:4 image filled into the screen, so the
/// shape is cut out of that image's rectangle.
struct AspectMask: View {
    let aspect: String

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let image = AimGuide.toScreen(CGRect(x: 0, y: 0, width: 1, height: 1), in: size)
            let r = PhotoAspect.ratio(aspect)
            let imageRatio = image.width / max(image.height, 1)
            let w = r >= imageRatio ? image.width : image.height * r
            let h = r >= imageRatio ? image.width / r : image.height
            let hole = CGRect(x: image.midX - w / 2, y: image.midY - h / 2, width: w, height: h)
            Path { path in
                path.addRect(CGRect(origin: .zero, size: size))
                path.addRect(hole)
            }
            .fill(Color.black.opacity(0.72), style: FillStyle(eoFill: true))

            // Stories (9:16): app buttons cover the top and bottom, keep text and faces out.
            if aspect == "16:9" {
                let band = hole.height * 0.13
                ForEach([hole.minY + band, hole.maxY - band], id: \.self) { y in
                    Path { p in
                        p.move(to: CGPoint(x: hole.minX, y: y))
                        p.addLine(to: CGPoint(x: hole.maxX, y: y))
                    }
                    .stroke(Color.white.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [5, 5]))
                }
            }
        }
        .allowsHitTesting(false)
    }
}
