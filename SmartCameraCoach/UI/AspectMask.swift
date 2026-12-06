import SwiftUI

/// Photo shapes the Aspect control offers. Width over height in portrait.
enum PhotoAspect {
    static func ratio(_ id: String) -> CGFloat {
        switch id {
        case "16:9": return 9.0 / 16.0
        case "1:1": return 1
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
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}
