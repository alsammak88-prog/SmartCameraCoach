import SwiftUI

/// Horizon line that stays level with the world. Turns green within 1.5 degrees.
/// Only shown when the phone is held roughly upright and pointing forward.
struct LevelIndicator: View {
    @ObservedObject var motion: MotionSensor

    var body: some View {
        let level = abs(motion.roll) <= Tuning.levelTolerance
        // Only while the phone is tilted sideways; it disappears once straight.
        let visible = abs(motion.elevation) < 60 && abs(motion.roll) < 30 && !level
        ZStack {
            // Fixed reference ticks on both sides.
            HStack {
                Rectangle().frame(width: 14, height: 2)
                Spacer()
                Rectangle().frame(width: 14, height: 2)
            }
            .padding(.horizontal, 24)
            .foregroundStyle(Color.white.opacity(0.6))

            Rectangle()
                .frame(width: 130, height: 2)
                .foregroundStyle(level ? Color.green : Color.white.opacity(0.85))
                .rotationEffect(.degrees(-motion.roll))
        }
        .opacity(visible ? 1 : 0)
        .animation(.easeOut(duration: 0.15), value: level)
        .allowsHitTesting(false)
    }
}
