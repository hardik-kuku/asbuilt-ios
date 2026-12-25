import Foundation

/// Where a piece of a scan belongs: a turn about the vertical axis through `pivot`, then a shift.
/// The phone senses gravity well, so tilt is never changed.
public struct Placement: Codable, Hashable, Sendable {
    /// Turn about the vertical (Y) axis, radians.
    public var yaw: Double
    /// Shift in metres, applied after the turn.
    public var shift: Vec3
    /// Centre of the turn (capture frame, metres).
    public var pivot: Vec3

    public init(yaw: Double = 0, shift: Vec3 = .zero, pivot: Vec3 = .zero) {
        self.yaw = yaw
        self.shift = shift
        self.pivot = pivot
    }

    /// Moves packed x y z points (capture frame, metres).
    public func apply(to xyz: [Float]) -> [Float] {
        let m = Motion(self)
        var out = xyz
        for i in 0..<(xyz.count / 3) {
            let p = m.point(Vec3(Double(xyz[3 * i]), Double(xyz[3 * i + 1]), Double(xyz[3 * i + 2])))
            out[3 * i] = Float(p.x)
            out[3 * i + 1] = Float(p.y)
            out[3 * i + 2] = Float(p.z)
        }
        return out
    }
}

/// A `Placement` with its cosine and sine at hand, for inner loops.
struct Motion {
    let yaw: Double
    let shift: Vec3
    let pivot: Vec3
    private let c: Double
    private let s: Double

    init(yaw: Double = 0, shift: Vec3 = .zero, pivot: Vec3) {
        self.yaw = yaw
        self.shift = shift
        self.pivot = pivot
        c = cos(yaw)
        s = sin(yaw)
    }

    init(_ p: Placement) { self.init(yaw: p.yaw, shift: p.shift, pivot: p.pivot) }

    var placement: Placement { Placement(yaw: yaw, shift: shift, pivot: pivot) }

    /// Where the pivot ends up.
    var center: Vec3 { pivot + shift }

    /// Rough distance moved near the pivot; the turn counts as if seen from 1.5 m away.
    var size: Double { shift.length + abs(yaw) * 1.5 }

    @inline(__always)
    func direction(_ d: Vec3) -> Vec3 { Vec3(c * d.x + s * d.z, d.y, c * d.z - s * d.x) }

    @inline(__always)
    func inverseDirection(_ d: Vec3) -> Vec3 { Vec3(c * d.x - s * d.z, d.y, s * d.x + c * d.z) }

    @inline(__always)
    func point(_ p: Vec3) -> Vec3 { direction(p - pivot) + pivot + shift }

    @inline(__always)
    func inversePoint(_ q: Vec3) -> Vec3 { inverseDirection(q - shift - pivot) + pivot }

    /// The same movement, written about another pivot.
    func about(_ other: Vec3) -> Motion { Motion(yaw: yaw, shift: point(other) - other, pivot: other) }

    /// This movement changed by a small solver step.
    func adding(yaw dYaw: Double, shift dShift: Vec3) -> Motion {
        Motion(yaw: yaw + dYaw, shift: shift + dShift, pivot: pivot)
    }

    /// Distance between the results of two movements, near `p`.
    func distance(to other: Motion, at p: Vec3) -> Double {
        (point(p) - other.point(p)).length + 1.5 * abs(yaw - other.yaw)
    }
}
