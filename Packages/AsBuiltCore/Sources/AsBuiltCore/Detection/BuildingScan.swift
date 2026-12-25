import Foundation

/// The points of a scan the way the detector needs them: one per 2 cm cube, turned so that x and y follow the building
/// (z stays up), and each with the way its surface faces.
struct BuildingScan {
    /// How the surface lies at a point. Empty where the points around it do not form a clean surface.
    struct Surface: OptionSet {
        let rawValue: UInt8

        static let level = Surface(rawValue: 1)
        static let upright = Surface(rawValue: 2)
        /// Faces along x or along y, within about 37 degrees.
        static let facesX = Surface(rawValue: 4)
        static let facesY = Surface(rawValue: 8)

        /// The side face of a beam or wall that runs along `axis`.
        static func side(of axis: PlanAxis) -> Surface { axis == .x ? [.upright, .facesY] : [.upright, .facesX] }
    }

    let points: [Vec3]
    let surfaces: [Surface]
    /// Main direction of the building in the scan, radians.
    let direction: Double
    /// Points of the scan inside the region, before thinning.
    let kept: Int
    private let plan: CellTable
    private static let planCell = 0.25

    /// `point` gives the points of the scan, Z up.
    init(count: Int, region: ScanRegion?, point: (Int) -> Vec3) {
        let thinned = BuildingScan.thinned(count: count, region: region, point: point)
        let facing = FacingMap(thinned.points)
        let angle = BuildingDirection.find(thinned.points, facing) * Double.pi / 180
        let c = cos(angle), s = sin(angle)

        let kinds: [Surface] = facing.normals.map { n in
            guard let n else { return [] }
            var surface: Surface = abs(n.z) > DetectorSettings.level ? .level : (abs(n.z) < DetectorSettings.upright ? .upright : [])
            if abs(n.x * c + n.y * s) > 0.8 { surface.insert(.facesX) }
            if abs(n.y * c - n.x * s) > 0.8 { surface.insert(.facesY) }
            return surface
        }
        let turned = thinned.points.map { Vec3($0.x * c + $0.y * s, $0.y * c - $0.x * s, $0.z) }
        points = turned
        surfaces = facing.ofPoint.map { $0 < 0 ? [] : kinds[Int($0)] }
        direction = angle
        kept = thinned.kept
        plan = CellTable(count: turned.count) { PlanCell(turned[$0], size: BuildingScan.planCell).key }
    }

    /// The first point in every 2 cm cube, sorted so that points from the same place stand together in memory.
    private static func thinned(count: Int, region: ScanRegion?, point: (Int) -> Vec3) -> (points: [Vec3], kept: Int) {
        let size = DetectorSettings.thinning
        // One bit per cube, in blocks of 4 x 4 x 4: far smaller than a table of all cubes.
        var blocks = KeyIndex()
        var taken: [UInt64] = []
        var first: [Int32] = [], blockOf: [Int32] = []
        var kept = 0
        for i in 0..<count {
            let p = point(i)
            guard p.isUsable, region?.contains(p) ?? true else { continue }
            kept += 1
            let x = Int64((p.x / size).rounded(.down)), y = Int64((p.y / size).rounded(.down))
            let z = Int64((p.z / size).rounded(.down))
            let block = blocks.insert(PointHash.key(x >> 2, y >> 2, z >> 2))
            if block == taken.count { taken.append(0) }
            let bit = UInt64(1) << UInt64((x & 3) << 4 | (y & 3) << 2 | (z & 3))
            if taken[block] & bit != 0 { continue }
            taken[block] |= bit
            first.append(Int32(i))
            blockOf.append(Int32(block))
        }
        let sorted = CellTable(count: first.count) { Int64(blockOf[$0]) }.order
        return (sorted.map { point(Int(first[Int($0)])) }, kept)
    }

    /// Numbers of the points in a rectangle of the plan, measured along and across `axis`, for which `include` holds.
    func numbers(_ axis: PlanAxis, along a: (from: Double, to: Double), across b: (from: Double, to: Double),
                 where include: (Int) -> Bool) -> [Int] {
        let x = axis == .x ? a : b, y = axis == .x ? b : a
        guard x.from <= x.to, y.from <= y.to else { return [] }
        let low = PlanCell(Vec3(x.from, y.from, 0), size: BuildingScan.planCell)
        let high = PlanCell(Vec3(x.to, y.to, 0), size: BuildingScan.planCell)
        var out: [Int] = []
        for cx in low.x...high.x {
            for cy in low.y...high.y {
                for t in plan.range(PlanCell(cx, cy).key) {
                    let i = Int(plan.order[t]), p = points[i]
                    if p.x >= x.from && p.x <= x.to && p.y >= y.from && p.y <= y.to && include(i) { out.append(i) }
                }
            }
        }
        return out
    }

    /// Elevations of the lowest and the highest large level surface.
    func floorAndCeiling() -> (floor: Double?, ceiling: Double?) {
        let level = points.indices.filter { surfaces[$0].contains(.level) }
        let heights = HeightLevels.groups(level.map { points[$0].z })
        guard let floor = heights.first, let top = heights.last else { return (nil, nil) }
        return (floor, top > floor + 2 ? top : nil)
    }

    /// An element found here, at its place in the scan.
    func placed(_ e: ElementDetector.Element) -> ElementDetector.Element {
        let c = cos(direction), s = sin(direction)
        func turned(_ v: Vec3) -> Vec3 { Vec3(v.x * c - v.y * s, v.x * s + v.y * c, v.z) }
        var out = e
        out.center = turned(e.center)
        out.xAxis = turned(e.xAxis)
        return out
    }
}

/// The way the surface faces at every point: from the points in the same 12 cm cube, whose small size keeps edges sharp,
/// or from the 20 cm cube where the small one is too noisy to be flat.
struct FacingMap {
    /// First those of the small cubes, then those of the large ones. Nil where there is no clean surface.
    private(set) var normals: [Vec3?]
    /// Which normal a point uses, or -1.
    private(set) var ofPoint: [Int32]
    /// How many points use each normal.
    private(set) var uses: [Int]

    init(_ points: [Vec3]) {
        let grids = parallelMap(2) { Grid(points, size: $0 == 0 ? DetectorSettings.facingCell : DetectorSettings.wideFacingCell) }
        let small = grids[0], large = grids[1]
        normals = small.normals + large.normals
        ofPoint = [Int32](repeating: -1, count: points.count)
        uses = [Int](repeating: 0, count: normals.count)
        for i in points.indices {
            var k = small.cube(of: points[i])
            if normals[k] == nil { k = small.normals.count + large.cube(of: points[i]) }
            guard normals[k] != nil else { continue }
            ofPoint[i] = Int32(k)
            uses[k] += 1
        }
    }

    private struct Grid {
        private let size: Double
        private var cubes = KeyIndex()
        private(set) var normals: [Vec3?] = []

        init(_ points: [Vec3], size: Double) {
            self.size = size
            var spreads: [Spread] = []
            for p in points {
                let i = cubes.insert(PointHash.key(p, cell: size))
                if i == spreads.count { spreads.append(Spread(origin: p)) }
                spreads[i].add(p)
            }
            normals = spreads.map { $0.normal }
        }

        func cube(of p: Vec3) -> Int { cubes.find(PointHash.key(p, cell: size)) }
    }

    /// Sums over the points of one cube, measured from its first point to keep them exact.
    private struct Spread {
        let origin: Vec3
        private var n = 0.0, sum = Vec3.zero
        private var xx = 0.0, xy = 0.0, xz = 0.0, yy = 0.0, yz = 0.0, zz = 0.0

        init(origin: Vec3) { self.origin = origin }

        mutating func add(_ p: Vec3) {
            let d = p - origin
            n += 1
            sum = sum + d
            xx += d.x * d.x
            xy += d.x * d.y
            xz += d.x * d.z
            yy += d.y * d.y
            yz += d.y * d.z
            zz += d.z * d.z
        }

        /// Nil when the points are too few, do not lie in a plane, or all lie on one line.
        var normal: Vec3? {
            guard n >= 6 else { return nil }
            let c = sum / n
            guard let e = SurfaceNormal.flattest(xx: xx / n - c.x * c.x, xy: xy / n - c.x * c.y, xz: xz / n - c.x * c.z,
                                                 yy: yy / n - c.y * c.y, yz: yz / n - c.y * c.z, zz: zz / n - c.z * c.z),
                  e.second > 1e-9, e.smallest < DetectorSettings.flatness * e.second else { return nil }
            return e.direction
        }
    }
}

/// The main direction of the upright surfaces. Walls at right angles to each other vote for the same one.
private enum BuildingDirection {
    /// Degrees from the x axis of the scan; not always within 0 ..< 90.
    static func find(_ points: [Vec3], _ facing: FacingMap) -> Double {
        var votes: [(angle: Double, count: Int)] = []
        var isUpright = [Bool](repeating: false, count: facing.normals.count)
        for (k, normal) in facing.normals.enumerated() {
            guard let n = normal, abs(n.z) < DetectorSettings.upright, facing.uses[k] > 0 else { continue }
            isUpright[k] = true
            let angle = (atan2(n.y, n.x) * 180 / Double.pi).truncatingRemainder(dividingBy: 90)
            votes.append((angle: angle < 0 ? angle + 90 : angle, count: facing.uses[k]))
        }
        guard !votes.isEmpty else { return 0 }
        let guess = usual(votes)

        // Up to 40,000 upright points, evenly spread over the scan.
        let total = votes.reduce(0) { $0 + $1.count }, step = max(1, Double(total) / 40_000)
        var sample: [Vec3] = []
        var seen = 0
        for (i, k) in facing.ofPoint.enumerated() where k >= 0 && isUpright[Int(k)] {
            if seen == Int(Double(sample.count) * step) { sample.append(points[i]) }
            seen += 1
        }
        // The angle at which upright faces are sharpest when seen edge-on, in steps of 0.05 degrees.
        let sharpness = parallelMap(61) { (k: Int) -> Double in
            let angle = (guess - 1.5 + 0.05 * Double(k)) * Double.pi / 180
            return lines(sample, across: Vec3(cos(angle), sin(angle), 0)) + lines(sample, across: Vec3(-sin(angle), cos(angle), 0))
        }
        var best = 0
        for k in sharpness.indices where sharpness[k] > sharpness[best] { best = k }
        return guess - 1.5 + 0.05 * Double(best)
    }

    /// The usual angle: a median around the most common one. Round columns and odd surfaces spread evenly and would pull a mean.
    private static func usual(_ votes: [(angle: Double, count: Int)]) -> Double {
        var perDegree = [Int](repeating: 0, count: 90)
        for v in votes { perDegree[Int(v.angle) % 90] += v.count }
        var peak = 0, most = -1
        for k in 0..<90 {
            var sum = 0
            for d in -2...2 { sum += perDegree[(k + d + 90) % 90] }
            if sum > most {
                most = sum
                peak = k
            }
        }
        let start = Double(peak) + 0.5
        var near: [(off: Double, count: Int)] = []
        for v in votes {
            let turn = (v.angle - start + 135).truncatingRemainder(dividingBy: 90) - 45
            if abs(turn) < 8 { near.append((off: turn, count: v.count)) }
        }
        near.sort { $0.off < $1.off }
        var off = 0.0
        for window in [3.0, 2.0, 1.0, 1.0] {
            let inside = near.filter { abs($0.off - off) < window }
            let total = inside.reduce(0) { $0 + $1.count }
            guard total > 0 else { continue }
            var below: Double?, above = 0.0
            var passed = 0
            for v in inside {
                passed += v.count
                if below == nil && passed > (total - 1) / 2 { below = v.off }
                if passed > total / 2 {
                    above = v.off
                    break
                }
            }
            off = ((below ?? above) + above) / 2
        }
        return start + off
    }

    /// Large when the points gather in few of the 1 cm strips across this direction.
    private static func lines(_ points: [Vec3], across d: Vec3) -> Double {
        let places = points.map { $0.x * d.x + $0.y * d.y }
        guard let low = places.min(), let high = places.max() else { return 0 }
        var counts = [Double](repeating: 0, count: Int((high - low) / 0.01) + 1)
        for p in places { counts[Int((p - low) / 0.01)] += 1 }
        return counts.reduce(0) { $0 + $1 * $1 }
    }
}
