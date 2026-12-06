import Combine
import CoreMotion
import Foundation

/// Reads gravity and rotation rate from CoreMotion.
/// `roll` and `elevation` are published (main queue) for the level line;
/// `sample()` gives the engine a thread-safe reading.
final class MotionSensor: ObservableObject {

    struct Sample {
        var rollDegrees: Double = 0
        var elevationDegrees: Double = 0
        var rotationRate: Double = 0
        var stillSeconds: Double = 0
    }

    @Published private(set) var roll: Double = 0
    @Published private(set) var elevation: Double = 0

    private let manager = CMMotionManager()
    private let queue = OperationQueue()
    private let lock = NSLock()
    private var latest = Sample()
    private var lastMovement = Date()
    private var lastPublish = Date.distantPast

    init() {
        queue.maxConcurrentOperationCount = 1
    }

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 20
        manager.startDeviceMotionUpdates(to: queue) { [weak self] motion, _ in
            guard let self, let motion else { return }
            self.handle(motion)
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
    }

    func sample() -> Sample {
        lock.lock()
        defer { lock.unlock() }
        var copy = latest
        copy.stillSeconds = Date().timeIntervalSince(lastMovement)
        return copy
    }

    private func handle(_ motion: CMDeviceMotion) {
        let g = motion.gravity
        // Portrait: 0 degrees when upright. Positive when the phone leans clockwise.
        let roll = atan2(g.x, -g.y) * 180 / .pi
        // Camera pitch: 0 looking at the horizon, negative looking down.
        let elevation = asin(max(-1, min(1, g.z))) * 180 / .pi
        let r = motion.rotationRate
        let rate = (r.x * r.x + r.y * r.y + r.z * r.z).squareRoot()

        lock.lock()
        if rate > Tuning.stillRate { lastMovement = Date() }
        latest.rollDegrees = roll
        latest.elevationDegrees = elevation
        latest.rotationRate = rate
        lock.unlock()

        let now = Date()
        if now.timeIntervalSince(lastPublish) >= 1.0 / 15 {
            lastPublish = now
            DispatchQueue.main.async {
                self.roll = roll
                self.elevation = elevation
            }
        }
    }
}
