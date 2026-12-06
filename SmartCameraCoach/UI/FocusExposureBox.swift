import SwiftUI

/// Tap-to-focus square with the exposure sun beside it, like the iPhone Camera app.
/// The square marks the focus and metering point. The sun rides on a thin vertical
/// line next to it: drag up to brighten the picture, down to darken it.
struct FocusExposureBox: View {
    /// Exposure compensation shown along the line, up and down from the middle (EV).
    static let evLimit: Float = 3

    /// Centre of the square, in the picture's own coordinates.
    let point: CGPoint
    /// Current exposure compensation in EV.
    let bias: Float

    let side: CGFloat = 78
    let railHalf: CGFloat = 72
    let sunGap: CGFloat = 17

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let half = side / 2
            // The line goes on the right of the square, or on the left near the right edge.
            let railOnRight = point.x + half + 46 < size.width
            let railX = railOnRight ? point.x + half + 20 : point.x - half - 20
            let railCenter = min(max(point.y, railHalf + 12), max(size.height - railHalf - 12, railHalf + 12))
            let shown = min(max(bias, -Self.evLimit), Self.evLimit)
            let sunY = railCenter - CGFloat(shown / Self.evLimit) * railHalf

            ZStack {
                square
                    .frame(width: side, height: side)
                    .position(point)

                rail(x: railX, from: railCenter - railHalf, to: sunY - sunGap)
                rail(x: railX, from: sunY + sunGap, to: railCenter + railHalf)

                Image(systemName: "sun.max.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(Color.yellow)
                    .shadow(color: .black.opacity(0.35), radius: 2)
                    .position(x: railX, y: sunY)
            }
            .animation(.easeOut(duration: 0.1), value: shown)
        }
    }

    /// Thin square with a short tick at the middle of each side, pointing inward.
    private var square: some View {
        ZStack {
            Rectangle().stroke(Color.yellow, lineWidth: 1.4)
            VStack {
                Rectangle().frame(width: 1.4, height: 7)
                Spacer(minLength: 0)
                Rectangle().frame(width: 1.4, height: 7)
            }
            HStack {
                Rectangle().frame(width: 7, height: 1.4)
                Spacer(minLength: 0)
                Rectangle().frame(width: 7, height: 1.4)
            }
        }
        .foregroundStyle(Color.yellow)
        .shadow(color: .black.opacity(0.35), radius: 2)
    }

    private func rail(x: CGFloat, from top: CGFloat, to bottom: CGFloat) -> some View {
        let length = max(0, bottom - top)
        return Rectangle()
            .fill(Color.yellow)
            .frame(width: 1.2, height: length)
            .shadow(color: .black.opacity(0.35), radius: 1.5)
            .position(x: x, y: top + length / 2)
    }
}
