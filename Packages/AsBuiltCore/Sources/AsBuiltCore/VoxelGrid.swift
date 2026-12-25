import Foundation

/// One average point per voxel, with the number of samples behind it.
public struct WeightedCloud: Sendable {
    public var points = PointCloud()
    public var counts: [UInt16] = []

    public init() {}

    /// Points seen at least `minObservations` times for which `include` returns true.
    public func cloud(minObservations: Int, where include: (Vec3) -> Bool) -> PointCloud {
        var out = PointCloud()
        for i in 0..<points.count where Int(counts[i]) >= minObservations && include(points.point(i)) {
            out.positions.append(contentsOf: points.positions[(3 * i)..<(3 * i + 3)])
            out.colors.append(contentsOf: points.colors[(3 * i)..<(3 * i + 3)])
        }
        return out
    }
}

/// Fuses many LiDAR depth frames into one clean point cloud.
///
/// Every point that falls in the same voxel (e.g. a 1 cm cube) is averaged.
/// Scanning the same surface again (a 2nd or 3rd pass) adds more samples to
/// the same voxels, so random noise goes down roughly with 1/sqrt(samples).
/// Voxels seen only once are dropped as noise ("flying pixels").
///
/// Not thread-safe: use from one serial queue.
public final class VoxelGrid {
    public let voxelSize: Double
    private let inverse: Double

    private struct Cell {
        var sx = 0.0, sy = 0.0, sz = 0.0
        var r: UInt32 = 0, g: UInt32 = 0, b: UInt32 = 0
        var n: UInt32 = 0

        mutating func add(_ x: Float, _ y: Float, _ z: Float, _ r: UInt8, _ g: UInt8, _ b: UInt8) {
            sx += Double(x)
            sy += Double(y)
            sz += Double(z)
            self.r += UInt32(r)
            self.g += UInt32(g)
            self.b += UInt32(b)
            n += 1
        }

        mutating func merge(_ o: Cell) {
            sx += o.sx
            sy += o.sy
            sz += o.sz
            r += o.r
            g += o.g
            b += o.b
            n += o.n
        }
    }

    private var cells: [Int64: Cell] = [:]
    public private(set) var observations: Int = 0

    public init(voxelSize: Double) {
        precondition(voxelSize > 0, "voxel size must be positive")
        self.voxelSize = voxelSize
        self.inverse = 1 / voxelSize
    }

    /// Number of occupied voxels.
    public var count: Int { cells.count }

    private static let bias: Int64 = 1 << 20
    private static let mask: Int64 = (1 << 21) - 1

    @inline(__always)
    private func key(_ x: Float, _ y: Float, _ z: Float) -> Int64 {
        let ix = Int64((Double(x) * inverse).rounded(.down)) + Self.bias
        let iy = Int64((Double(y) * inverse).rounded(.down)) + Self.bias
        let iz = Int64((Double(z) * inverse).rounded(.down)) + Self.bias
        return ((ix & Self.mask) << 42) | ((iy & Self.mask) << 21) | (iz & Self.mask)
    }

    public func add(_ x: Float, _ y: Float, _ z: Float, _ r: UInt8, _ g: UInt8, _ b: UInt8) {
        guard x.isFinite, y.isFinite, z.isFinite,
              abs(x) < 10_000, abs(y) < 10_000, abs(z) < 10_000 else { return }
        cells[key(x, y, z), default: Cell()].add(x, y, z, r, g, b)
        observations += 1
    }

    /// Adds packed xyz / rgb arrays (same layout as `PointCloud`).
    public func add(points xyz: [Float], colors rgb: [UInt8]) {
        let n = min(xyz.count / 3, rgb.count / 3)
        for i in 0..<n {
            add(xyz[3 * i], xyz[3 * i + 1], xyz[3 * i + 2], rgb[3 * i], rgb[3 * i + 1], rgb[3 * i + 2])
        }
    }

    /// Adds all samples of another grid with the same voxel size.
    public func merge(_ other: VoxelGrid) {
        precondition(other.voxelSize == voxelSize, "voxel sizes differ")
        for (k, c) in other.cells {
            cells[k, default: Cell()].merge(c)
        }
        observations += other.observations
    }

    /// Fraction of sampled occupied cells having a nearby observed surface in the reference.
    /// A screening signal for repeat passes; it cannot establish registration or coverage.
    public func repeatOverlap(with reference: VoxelGrid, tolerance: Double = 0.03) -> Double? {
        guard voxelSize == reference.voxelSize, !reference.cells.isEmpty,
              tolerance > 0, tolerance.isFinite else { return nil }
        let radius = Int(ceil(tolerance / voxelSize)) + 1
        let stride = max(1, cells.count / 1500)
        var sampled = 0, matched = 0
        for (index, cell) in cells.values.enumerated() where index % stride == 0 && cell.n >= 2 {
            let n = Double(cell.n)
            let x = cell.sx / n, y = cell.sy / n, z = cell.sz / n
            let ix = Int64(floor(x * inverse)) + Self.bias
            let iy = Int64(floor(y * inverse)) + Self.bias
            let iz = Int64(floor(z * inverse)) + Self.bias
            sampled += 1
            search: for dx in -radius...radius {
                for dy in -radius...radius {
                    for dz in -radius...radius {
                        let key = (((ix + Int64(dx)) & Self.mask) << 42)
                            | (((iy + Int64(dy)) & Self.mask) << 21) | ((iz + Int64(dz)) & Self.mask)
                        guard let other = reference.cells[key], other.n >= 2 else { continue }
                        let m = Double(other.n)
                        let a = x - other.sx / m, b = y - other.sy / m, c = z - other.sz / m
                        if a * a + b * b + c * c <= tolerance * tolerance {
                            matched += 1
                            break search
                        }
                    }
                }
            }
        }
        guard sampled >= 30 else { return nil }
        return Double(matched) / Double(sampled)
    }

    /// Supported voxel centroids thinned to one averaged point per `spacing` cube,
    /// optionally only inside a box. Memory is bounded by surface area / spacing²,
    /// not by the number of voxels, so it is safe on large fused grids.
    public func thinnedCentroids(spacing: Double, minObservations: Int = 2,
                                 within box: (min: Vec3, max: Vec3)? = nil) -> [Vec3] {
        guard spacing > 0, spacing.isFinite else { return [] }
        let minN = UInt32(max(1, minObservations))
        var sums: [Int64: (Double, Double, Double, Double)] = [:]
        for c in cells.values where c.n >= minN {
            let n = Double(c.n)
            let p = Vec3(c.sx / n, c.sy / n, c.sz / n)
            if let b = box, p.x < b.min.x || p.y < b.min.y || p.z < b.min.z
                || p.x > b.max.x || p.y > b.max.y || p.z > b.max.z { continue }
            let k = PointHash.key(p, cell: spacing)
            let s = sums[k] ?? (0, 0, 0, 0)
            sums[k] = (s.0 + p.x, s.1 + p.y, s.2 + p.z, s.3 + 1)
        }
        return sums.values.map { Vec3($0.0 / $0.3, $0.1 / $0.3, $0.2 / $0.3) }
    }

    /// Adds only the cells of `other` whose centroid passes `include`.
    /// Used to fuse the agreeing part of a repeat pass while holding suspect areas back.
    public func merge(_ other: VoxelGrid, where include: (Vec3) -> Bool) {
        precondition(other.voxelSize == voxelSize, "voxel sizes differ")
        for (k, c) in other.cells {
            let n = Double(c.n)
            guard include(Vec3(c.sx / n, c.sy / n, c.sz / n)) else { continue }
            cells[k, default: Cell()].merge(c)
            observations += Int(c.n)
        }
    }

    /// Everything in the grid in compact form: about a quarter of the memory.
    public func compact() -> WeightedCloud {
        var out = WeightedCloud()
        out.points = pointCloud(minObservations: 1)
        out.counts = cells.values.map { UInt16(min(65_535, $0.n)) }
        return out
    }

    /// Adds compacted points, optionally only those for which `include` returns true.
    public func merge(_ other: WeightedCloud, where include: ((Vec3) -> Bool)? = nil) {
        for i in 0..<other.points.count {
            let p = other.points.point(i)
            if let include, !include(p) { continue }
            let n = UInt32(other.counts[i])
            var c = Cell()
            c.sx = p.x * Double(n)
            c.sy = p.y * Double(n)
            c.sz = p.z * Double(n)
            c.r = UInt32(other.points.colors[3 * i]) * n
            c.g = UInt32(other.points.colors[3 * i + 1]) * n
            c.b = UInt32(other.points.colors[3 * i + 2]) * n
            c.n = n
            cells[key(Float(p.x), Float(p.y), Float(p.z)), default: Cell()].merge(c)
            observations += Int(n)
        }
    }

    /// One averaged point per voxel seen at least `minObservations` times.
    /// `filter`, when given, keeps only centroids for which it returns true.
    public func pointCloud(minObservations: Int = 1, where filter: ((Vec3) -> Bool)? = nil) -> PointCloud {
        let minN = UInt32(max(1, minObservations))
        var pc = PointCloud()
        pc.positions.reserveCapacity(cells.count * 3)
        pc.colors.reserveCapacity(cells.count * 3)
        for c in cells.values where c.n >= minN {
            let n = Double(c.n)
            if let filter, !filter(Vec3(c.sx / n, c.sy / n, c.sz / n)) { continue }
            pc.positions.append(Float(c.sx / n))
            pc.positions.append(Float(c.sy / n))
            pc.positions.append(Float(c.sz / n))
            pc.colors.append(UInt8(min(255, c.r / c.n)))
            pc.colors.append(UInt8(min(255, c.g / c.n)))
            pc.colors.append(UInt8(min(255, c.b / c.n)))
        }
        return pc
    }
}
