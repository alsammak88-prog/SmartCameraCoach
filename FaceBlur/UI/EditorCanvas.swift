import SwiftUI

/// The photo with its face frames. Tap a frame to turn it off or on; in Add Area mode, drag to cover any spot.
struct EditorCanvas: View {
    @EnvironmentObject var store: EditorStore
    @State private var dragStart: CGPoint?
    @State private var dragNow: CGPoint?

    var body: some View {
        GeometryReader { geo in
            if let item = store.selected {
                content(item: item, fit: fitRect(aspect: item.aspect, in: geo.size), size: geo.size)
            }
        }
    }

    private func content(item: PhotoItem, fit: CGRect, size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            Group {
                if let image = store.rendered {
                    Image(uiImage: image)
                        .resizable()
                } else {
                    Image(uiImage: item.thumb)
                        .resizable()
                        .overlay(ProgressView())
                }
            }
            .frame(width: fit.width, height: fit.height)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .offset(x: fit.minX, y: fit.minY)

            if store.showFrames {
                ForEach(item.faces) { face in
                    let r = toView(face.padded(store.settings.effectivePadding), fit)
                    FrameShape(oval: store.settings.effectiveShape == .oval)
                        .stroke(face.enabled ? Color.accentColor : Color.white.opacity(0.85),
                                style: StrokeStyle(lineWidth: 2, dash: face.enabled ? [] : [6, 5]))
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                        .allowsHitTesting(false)
                }
            }

            if let a = dragStart, let b = dragNow {
                Rectangle()
                    .stroke(Color.yellow, style: StrokeStyle(lineWidth: 2, dash: [4, 4]))
                    .frame(width: abs(b.x - a.x), height: abs(b.y - a.y))
                    .offset(x: min(a.x, b.x), y: min(a.y, b.y))
                    .allowsHitTesting(false)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { v in
                    guard store.drawMode else { return }
                    dragStart = v.startLocation
                    dragNow = v.location
                }
                .onEnded { v in
                    let moved = hypot(v.translation.width, v.translation.height)
                    if store.drawMode && moved > 8 {
                        let a = toImage(v.startLocation, fit)
                        let b = toImage(v.location, fit)
                        store.addManual(CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
                                               width: abs(a.x - b.x), height: abs(a.y - b.y)))
                    } else if moved <= 8 {
                        store.toggle(at: toImage(v.location, fit))
                    }
                    dragStart = nil
                    dragNow = nil
                }
        )
    }

    private func fitRect(aspect: CGFloat, in size: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0, aspect > 0 else { return .zero }
        var w = size.width
        var h = w / aspect
        if h > size.height {
            h = size.height
            w = h * aspect
        }
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }

    private func toView(_ n: CGRect, _ fit: CGRect) -> CGRect {
        CGRect(x: fit.minX + n.minX * fit.width, y: fit.minY + n.minY * fit.height,
               width: n.width * fit.width, height: n.height * fit.height)
    }

    private func toImage(_ p: CGPoint, _ fit: CGRect) -> CGPoint {
        guard fit.width > 0, fit.height > 0 else { return .zero }
        return CGPoint(x: min(max((p.x - fit.minX) / fit.width, 0), 1),
                       y: min(max((p.y - fit.minY) / fit.height, 0), 1))
    }
}

struct FrameShape: Shape {
    let oval: Bool

    func path(in rect: CGRect) -> Path {
        oval ? Path(ellipseIn: rect) : Path(rect)
    }
}
