import Foundation

/// The part of a scan that matters, for example without the next house. Nothing is removed from the scan itself.
/// Z up, metres. A limit that is not set leaves nothing out.
public struct ScanRegion: Codable, Hashable, Sendable {
    /// Corners in plan, in order around the area. Fewer than three: no outline.
    public var outline: [PlanPoint]
    /// Z limits.
    public var lowest: Double?
    public var highest: Double?
    /// Where the phone was carried.
    public var path: [Vec3] { didSet { zones = PathZones(path, reach: reach) } }
    /// Keep surface at most this far (3D) from the path. Nil or an empty path: no limit.
    public var reach: Double? { didSet { zones = PathZones(path, reach: reach) } }
    /// Prepared from `path` and `reach`, because `contains` is asked about every point of a scan.
    private var zones: PathZones?

    public init(outline: [PlanPoint] = [], lowest: Double? = nil, highest: Double? = nil,
                path: [Vec3] = [], reach: Double? = nil) {
        self.outline = outline
        self.lowest = lowest
        self.highest = highest
        self.path = path
        self.reach = reach
        zones = PathZones(path, reach: reach)
    }

    public var isUnlimited: Bool { outline.count < 3 && lowest == nil && highest == nil && zones == nil }

    /// Is this point (Z up) inside every limit? Never true for broken coordinates.
    public func contains(_ p: Vec3) -> Bool {
        guard p.x.isFinite, p.y.isFinite, p.z.isFinite else { return false }
        if let lowest, p.z < lowest { return false }
        if let highest, p.z > highest { return false }
        guard outline.count < 3 || isInsideOutline(p) else { return false }
        return zones?.contains(p) ?? true
    }

    /// Counts how often the outline is crossed on the way from the point towards larger x.
    private func isInsideOutline(_ p: Vec3) -> Bool {
        var isInside = false
        var a = outline[outline.count - 1]
        for b in outline {
            if (a.y > p.y) != (b.y > p.y) {
                let x = a.x + (p.y - a.y) * (b.x - a.x) / (b.y - a.y)
                if p.x < x { isInside.toggle() }
            }
            a = b
        }
        return isInside
    }

    // MARK: Same five settings, same region

    public static func == (a: ScanRegion, b: ScanRegion) -> Bool {
        a.outline == b.outline && a.lowest == b.lowest && a.highest == b.highest && a.path == b.path && a.reach == b.reach
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(outline)
        hasher.combine(lowest)
        hasher.combine(highest)
        hasher.combine(path)
        hasher.combine(reach)
    }

    private enum CodingKeys: String, CodingKey {
        case outline, lowest, highest, path, reach
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(outline: try c.decodeIfPresent([PlanPoint].self, forKey: .outline) ?? [],
                  lowest: try c.decodeIfPresent(Double.self, forKey: .lowest),
                  highest: try c.decodeIfPresent(Double.self, forKey: .highest),
                  path: try c.decodeIfPresent([Vec3].self, forKey: .path) ?? [],
                  reach: try c.decodeIfPresent(Double.self, forKey: .reach))
    }
}

/// The space around the path in cubes: near it, far from it, or undecided.
/// Only for a point in an undecided cube every position of the path has to be looked at.
private struct PathZones: Sendable {
    private static let far: UInt8 = 0, undecided: UInt8 = 1, near: UInt8 = 2

    private let path: [Vec3]
    private let reach: Double
    private let cell: Double
    private let low: Vec3
    private let nx: Int, ny: Int, nz: Int
    private var zones: [UInt8]

    /// Nil when there is nothing to limit.
    init?(_ path: [Vec3], reach limit: Double?) {
        let usable = path.filter { $0.isUsable }
        // No two usable points are 40 km apart, so such a reach would leave nothing out.
        guard let limit, limit < 40_000, !usable.isEmpty else { return nil }
        self.path = usable
        reach = max(0, limit)
        let margin = reach + 0.001
        let box = Bounds(usable).grown(by: Vec3(margin, margin, margin)), size = box.size
        low = box.low
        // At most 65 cubes in each direction, however long the path is.
        cell = max(reach / 4, max(size.x, size.y, size.z) / 64, 0.05)
        nx = Int(size.x / cell) + 1
        ny = Int(size.y / cell) + 1
        nz = Int(size.z / cell) + 1
        zones = [UInt8](repeating: PathZones.far, count: nx * ny * nz)
        for q in usable { mark(around: q) }
    }

    private mutating func mark(around q: Vec3) {
        // A cube counts as near or far only when that holds for all of it, with a micrometre to spare for rounding.
        let inner = max(0, reach - 1e-6) * max(0, reach - 1e-6), outer = (reach + 1e-6) * (reach + 1e-6)
        let ys = spans(q.y - low.y, ny), zs = spans(q.z - low.z, nz)
        for x in spans(q.x - low.x, nx) {
            for y in ys {
                for z in zs {
                    let i = (x.cube * ny + y.cube) * nz + z.cube
                    if x.far + y.far + z.far <= inner {
                        zones[i] = PathZones.near
                    } else if zones[i] == PathZones.far && x.near + y.near + z.near <= outer {
                        zones[i] = PathZones.undecided
                    }
                }
            }
        }
    }

    /// The cubes within reach along one axis, with the squared distance to their nearest and farthest side.
    private func spans(_ v: Double, _ count: Int) -> [(cube: Int, near: Double, far: Double)] {
        let first = max(0, Int((v - reach) / cell)), last = min(count - 1, Int((v + reach) / cell))
        guard first <= last else { return [] }
        return (first...last).map { k in
            let from = Double(k) * cell - v, to = from + cell
            let near = max(from, 0, -to), far = max(-from, to)
            return (cube: k, near: near * near, far: far * far)
        }
    }

    func contains(_ p: Vec3) -> Bool {
        let x = (p.x - low.x) / cell, y = (p.y - low.y) / cell, z = (p.z - low.z) / cell
        guard x >= 0, y >= 0, z >= 0, x < Double(nx), y < Double(ny), z < Double(nz) else { return false }
        let zone = zones[(Int(x) * ny + Int(y)) * nz + Int(z)]
        guard zone == PathZones.undecided else { return zone == PathZones.near }
        let limit = reach * reach
        return path.contains { q in
            let d = p - q
            return d.dot(d) <= limit
        }
    }
}

extension Vec3 {
    /// False for broken coordinates and for anything more than 10 km away, whose grid numbers would not fit.
    var isUsable: Bool { abs(x) < 10_000 && abs(y) < 10_000 && abs(z) < 10_000 }
}
