import Foundation

/// Splits a captured cloud (metres, Y up) into display layers and finds the room's main direction.
/// Layers are sorted by position only. They are a viewing aid, not recognised building elements.
public struct CloudLayers: Sendable {
    public enum Layer: Int, CaseIterable, Sendable {
        case floor, ceiling, upright, other
    }

    /// Height of the largest low flat area, or the lowest points when there is none.
    public let floorY: Double
    /// False when `floorY` is only the lowest captured height.
    public let floorFound: Bool
    /// Height of the largest high flat area; nil when no ceiling was captured.
    public let ceilingY: Double?
    /// Robust top of the cloud.
    public let topY: Double
    /// Plan angle of the main direction (radians, 0 ..< 90 degrees): the room runs along (cos yaw, sin yaw) in X/Z.
    public let yaw: Double

    /// Surfaces within this distance of the floor or ceiling height join that layer.
    static let band = 0.08
    static let cell = 0.10
    private let uprightCells: Set<Int64>

    public init?(_ cloud: PointCloud, sampleLimit: Int = 200_000) {
        guard cloud.count >= 50 else { return nil }
        let step = max(1, cloud.count / max(1, sampleLimit))
        var ys: [Double] = []
        ys.reserveCapacity(cloud.count / step + 1)
        for i in stride(from: 0, to: cloud.count, by: step) {
            let y = Double(cloud.positions[3 * i + 1])
            if y.isFinite { ys.append(y) }
        }
        guard ys.count >= 50 else { return nil }
        ys.sort()
        let lo = ys[Int(Double(ys.count - 1) * 0.005)], hi = ys[Int(Double(ys.count - 1) * 0.995)]
        let range = max(hi - lo, 0.001)
        topY = hi

        // Heights of the biggest flat areas in the lowest and highest quarter.
        let bin = 0.02
        let bins = max(1, min(20_000, Int(range / bin) + 1))
        var counts = [Int](repeating: 0, count: bins)
        for y in ys where y >= lo && y <= hi { counts[min(bins - 1, Int((y - lo) / bin))] += 1 }
        let mean = Double(ys.count) / Double(bins)
        func peak(_ r: Range<Int>) -> Double? {
            guard range > 1.5, let b = r.max(by: { counts[$0] < counts[$1] }), Double(counts[b]) > 4 * mean else { return nil }
            return lo + (Double(b) + 0.5) * bin
        }
        let quarter = max(1, bins / 4)
        let low = peak(0..<quarter)
        floorFound = low != nil
        floorY = low ?? lo
        ceilingY = peak(max(0, bins - quarter)..<bins)

        // A 10 cm column of space is upright (wall, column) when points fill most of its height.
        let base = floorY + Self.band, roof = (ceilingY ?? hi) - Self.band
        var filled: [Int64: UInt32] = [:]
        if roof - base > 1.0 {
            let slice = (roof - base) / 16
            for i in stride(from: 0, to: cloud.count, by: step) {
                let y = Double(cloud.positions[3 * i + 1])
                guard y > base, y < roof else { continue }
                let k = Self.key(Double(cloud.positions[3 * i]), Double(cloud.positions[3 * i + 2]))
                filled[k, default: 0] |= 1 << UInt32(min(15, Int((y - base) / slice)))
            }
        }
        uprightCells = Set(filled.filter { $0.value.nonzeroBitCount >= 8 }.keys)
        yaw = Self.mainDirection(cloud)
    }

    public func layer(x: Float, y: Float, z: Float) -> Layer {
        let h = Double(y)
        if h <= floorY + Self.band { return .floor }
        if let ceilingY, h >= ceilingY - Self.band { return .ceiling }
        return uprightCells.contains(Self.key(Double(x), Double(z))) ? .upright : .other
    }

    /// True when the point is not in a hidden layer and not above the cut height.
    public func isVisible(x: Float, y: Float, z: Float, hidden: Set<Layer>, cutY: Double?) -> Bool {
        if let cutY, Double(y) > cutY { return false }
        return hidden.isEmpty || !hidden.contains(layer(x: x, y: y, z: z))
    }

    private static func key(_ x: Double, _ z: Double) -> Int64 {
        let a = Int64(max(-1e6, min(1e6, (x / cell).rounded(.down)))), b = Int64(max(-1e6, min(1e6, (z / cell).rounded(.down))))
        return a << 32 ^ (b & 0xFFFF_FFFF)
    }

    /// Angle of the smallest rectangle around the plan, found in 1 degree steps.
    static func mainDirection(_ cloud: PointCloud) -> Double {
        let step = max(1, cloud.count / 5000)
        var pts: [(Double, Double)] = []
        for i in stride(from: 0, to: cloud.count, by: step) {
            let x = Double(cloud.positions[3 * i]), z = Double(cloud.positions[3 * i + 2])
            if x.isFinite && z.isFinite { pts.append((x, z)) }
        }
        guard pts.count >= 10 else { return 0 }
        var best = (area: Double.infinity, angle: 0.0)
        for deg in 0..<90 {
            let a = Double(deg) * Double.pi / 180, c = cos(a), s = sin(a)
            var u = pts.map { $0.0 * c + $0.1 * s }, v = pts.map { -$0.0 * s + $0.1 * c }
            u.sort(); v.sort()
            let l = pts.count / 100, h = pts.count - 1 - l
            let area = (u[h] - u[l]) * (v[h] - v[l])
            if area < best.area - 1e-9 { best = (area, a) }
        }
        return best.angle
    }
}
