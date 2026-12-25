import Foundation

/// Notices when the phone's reported position jumps. ARKit does this when it recognises a place and corrects
/// itself; what follows may no longer line up with what was recorded before.
/// Feed it every camera frame. The limits are far above normal hand movement and still need field data.
public struct PoseJumpDetector: Sendable {
    public struct Jump: Sendable, Equatable {
        /// Distance (metres) and turn (degrees) beyond what steady movement explains.
        public let distance: Double
        public let degrees: Double
    }

    private struct Pose {
        let time: Double
        let position: Vec3
        let forward: Vec3
    }

    private struct Pace {
        let velocity: Vec3
        let turnRate: Double
    }

    private var last: Pose?
    /// How the phone moved just before; nil until two poses are known.
    private var pace: Pace?

    public init() {}

    /// Forgets the movement so far, for example after tracking was lost.
    public mutating func reset() {
        last = nil
        pace = nil
    }

    /// Returns the jump when this pose cannot be reached by hand movement from the poses before it.
    public mutating func add(time: Double, position: Vec3, forward: Vec3) -> Jump? {
        let new = Pose(time: time, position: position, forward: forward)
        guard let old = last, time > old.time, time - old.time <= 0.2 else {
            reset()
            last = new
            return nil
        }
        last = new
        let dt = time - old.time
        let step = position - old.position
        let turn = angleDegrees(old.forward, forward)
        if let pace {
            let distance = (step - pace.velocity * dt).length
            let degrees = abs(turn - pace.turnRate * dt)
            // Hands reach about 30 m/s² and 3500 degrees/s² for a moment; add a margin for noise.
            if distance > max(0.025, 0.01 + 15 * dt * dt) || degrees > max(2, 0.5 + 1750 * dt * dt) {
                return Jump(distance: distance, degrees: degrees) // the movement before it stays the reference
            }
        }
        pace = Pace(velocity: step / dt, turnRate: turn / dt)
        return nil
    }
}
