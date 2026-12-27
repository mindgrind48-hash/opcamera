import Foundation
import CoreMotion
import Combine

@MainActor
public final class AGMotionManager: ObservableObject {
    @Published public private(set) var rollDegrees: Double = 0.0
    @Published public private(set) var pitchDegrees: Double = 0.0
    @Published public private(set) var isLevel: Bool = false
    @Published public private(set) var isAvailable: Bool = false
    @Published public private(set) var stabilityScore: Double = 1.0 // 1 = steady, 0 = shaking

    private let motionManager = CMMotionManager()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.mindgrind.agiphonecamera.motion"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInteractive
        return q
    }()

    public init() {
        isAvailable = motionManager.isDeviceMotionAvailable
    }

    public func start() {
        guard motionManager.isDeviceMotionAvailable, !motionManager.isDeviceMotionActive else { return }
        motionManager.deviceMotionUpdateInterval = 1.0 / 30.0
        motionManager.startDeviceMotionUpdates(to: queue) { [weak self] motion, _ in
            guard let motion = motion else { return }
            let gravity = motion.gravity
            let rawRoll = atan2(gravity.x, -gravity.y) * 180.0 / .pi
            // Normalize so portrait upright is ~0, landscape left/right snap to nearest 90-degree axis
            let snapped = Self.nearestAxisOffset(angleDegrees: rawRoll)
            let pitch = asin(AGMath.clamp(-gravity.z, min: -1.0, max: 1.0)) * 180.0 / .pi
            let rot = motion.rotationRate
            let mag = sqrt(rot.x * rot.x + rot.y * rot.y + rot.z * rot.z)
            let stability = AGMath.clamp(1.0 - (mag / 1.8), min: 0.0, max: 1.0)
            let leveled = abs(snapped) < 0.85

            Task { @MainActor [weak self] in
                guard let self else { return }
                let wasLevel = self.isLevel
                self.rollDegrees = snapped
                self.pitchDegrees = pitch
                self.stabilityScore = stability
                self.isLevel = leveled
                if leveled && !wasLevel {
                    AGHaptics.softTap()
                }
            }
        }
    }

    public func stop() {
        guard motionManager.isDeviceMotionActive else { return }
        motionManager.stopDeviceMotionUpdates()
    }

    public static func nearestAxisOffset(angleDegrees: Double) -> Double {
        let candidates = [-180.0, -90.0, 0.0, 90.0, 180.0]
        var best = angleDegrees
        for c in candidates {
            let diff = angleDegrees - c
            if abs(diff) < abs(best) {
                best = diff
            }
        }
        return best
    }
}
