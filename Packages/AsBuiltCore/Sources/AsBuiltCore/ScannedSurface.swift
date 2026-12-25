import Foundation

/// What the LiDAR saw during a room scan: surface points, each with the direction it faces.
/// Capture frame (ARKit): Y up, metres. This is the evidence. The walls RoomPlan draws are kept apart from it.
public struct ScannedSurface: Sendable {
    /// Packed x y z.
    public private(set) var positions: [Float] = []
    /// Packed x y z, unit length, towards the side the surface was seen from.
    public private(set) var normals: [Float] = []

    public init() {}

    public var count: Int { positions.count / 3 }
    public var isEmpty: Bool { positions.isEmpty }

    public func point(_ i: Int) -> Vec3 {
        Vec3(Double(positions[3 * i]), Double(positions[3 * i + 1]), Double(positions[3 * i + 2]))
    }

    public func normal(_ i: Int) -> Vec3 {
        Vec3(Double(normals[3 * i]), Double(normals[3 * i + 1]), Double(normals[3 * i + 2]))
    }

    public mutating func append(_ p: Vec3, normal n: Vec3) {
        positions.append(Float(p.x))
        positions.append(Float(p.y))
        positions.append(Float(p.z))
        normals.append(Float(n.x))
        normals.append(Float(n.y))
        normals.append(Float(n.z))
    }

    /// Samples a LiDAR mesh evenly, about one point per `spacing` squared.
    public init(mesh: Mesh, spacing: Double = 0.04) {
        guard !mesh.isEmpty, spacing > 0 else { return }
        var random = SplitMix64(seed: 0x5EED)
        var carry = 0.0
        var low = Double.infinity, high = -Double.infinity
        for t in 0..<mesh.triangleCount {
            guard let (ia, ib, ic) = mesh.triangle(t) else { continue }
            let a = mesh.vertex(ia)
            let ab = mesh.vertex(ib) - a, ac = mesh.vertex(ic) - a
            let across = ab.cross(ac)
            let size = across.length
            guard size > 0 else { continue } // also skips broken triangles
            carry += size / 2 / (spacing * spacing)
            while carry >= 1 {
                carry -= 1
                var u = random.nextUnit(), v = random.nextUnit()
                if u + v > 1 {
                    u = 1 - u
                    v = 1 - v
                }
                let p = a + ab * u + ac * v
                low = min(low, p.y)
                high = max(high, p.y)
                append(p, normal: across / size)
            }
        }
        // Floors face up and ceilings face down. When the mesh says the opposite, its triangles are wound the other way.
        let middle = (low + high) / 2
        var vote = 0.0
        for i in 0..<count {
            let up = normal(i).y
            if abs(up) > 0.9 { vote += point(i).y < middle ? up : -up }
        }
        if vote < 0 { normals = normals.map { -$0 } }
    }

    /// Works out the surface of a finished point cloud, for scans that have no record of the side they were seen from.
    /// Each point then faces the nearest place where the phone was. That is a guess: it can be wrong on a thin partition
    /// that was scanned from both sides.
    /// - Parameters:
    ///   - path: where the phone was, in the frame of the cloud.
    ///   - cell: one averaged point per cube of this size (metres).
    public init(cloud: PointCloud, path: [Vec3], cell: Double = 0.03) {
        guard !path.isEmpty, cell > 0 else { return }
        var index = KeyIndex(capacity: cloud.count / 4)
        var sums: [(sum: Vec3, count: Double)] = []
        for i in 0..<cloud.count {
            let p = cloud.point(i)
            guard abs(p.x) < 10_000, abs(p.y) < 10_000, abs(p.z) < 10_000 else { continue } // also drops NaN
            let c = index.insert(PointHash.key(p, cell: cell))
            if c == sums.count { sums.append((sum: p, count: 1)) } else { sums[c] = (sum: sums[c].sum + p, count: sums[c].count + 1) }
        }
        let points = sums.map { $0.sum / $0.count }
        // A few hundred places are enough to tell the sides apart.
        let every = max(1, path.count / 300)
        let places = stride(from: 0, to: path.count, by: every).map { path[$0] }
        let radius = 2 * cell
        let hash = PointHash(points, cell: radius)
        for p in points {
            guard let n = SurfaceNormal.estimate(at: p, in: hash, radius: radius) else { continue }
            var nearest = places[0], least = Double.infinity
            for q in places {
                let v = q - p, d = v.dot(v)
                if d < least {
                    least = d
                    nearest = q
                }
            }
            append(p, normal: n.dot(nearest - p) < 0 ? -n : n)
        }
    }

    // MARK: File (`surface.bin`)

    private static let magic: UInt32 = 0x4652_5341 // "ASRF"

    public func encode() -> Data {
        var w = ByteWriter(capacity: 8 + positions.count * 8)
        w.u32(Self.magic)
        w.u32(UInt32(count))
        for f in positions { w.f32(f) }
        for f in normals { w.f32(f) }
        return w.data
    }

    public static func decode(_ data: Data) throws -> ScannedSurface {
        let b = [UInt8](data)
        guard b.count >= 8, readU32(b, 0) == magic else { throw FormatError.badFile("surface.bin") }
        let n = Int(readU32(b, 4)) * 3
        guard b.count >= 8 + n * 8 else { throw FormatError.truncated }
        func floats(from start: Int) -> [Float] {
            var out: [Float] = []
            out.reserveCapacity(n)
            for i in 0..<n { out.append(Float(bitPattern: readU32(b, start + 4 * i))) }
            return out
        }
        var s = ScannedSurface()
        s.positions = floats(from: 8)
        s.normals = floats(from: 8 + 4 * n)
        return s
    }
}

/// Collects depth frames into a `ScannedSurface`.
/// Not thread-safe: use from one serial queue.
public final class SurfaceRecorder {
    private struct Cell {
        var sum = Vec3.zero
        /// Sum of the directions towards the phone.
        var towards = Vec3.zero
        var count = 0.0
    }

    private let cell: Double
    private let limit: Int
    private var index = KeyIndex(capacity: 1 << 14)
    private var cells: [Cell] = []

    /// - Parameters:
    ///   - cell: one averaged point per cube of this size (metres).
    ///   - limit: no new cubes are opened above this number.
    public init(cell: Double = 0.04, limit: Int = 400_000) {
        self.cell = cell
        self.limit = limit
    }

    /// Adds one frame. `points`: packed x y z of its reliable depth pixels, seen from `camera`.
    public func add(points: [Float], camera: Vec3) {
        for i in 0..<(points.count / 3) {
            let p = Vec3(Double(points[3 * i]), Double(points[3 * i + 1]), Double(points[3 * i + 2]))
            guard abs(p.x) < 10_000, abs(p.y) < 10_000, abs(p.z) < 10_000 else { continue } // also drops NaN
            let key = PointHash.key(p, cell: cell)
            if cells.count >= limit && index.find(key) < 0 { continue }
            let c = index.insert(key)
            if c == cells.count { cells.append(Cell()) }
            cells[c].sum = cells[c].sum + p
            cells[c].towards = cells[c].towards + (camera - p).normalized
            cells[c].count += 1
        }
    }

    /// Finds the direction of every surface point. Takes a moment for a large scan.
    public func surface() -> ScannedSurface {
        var points: [Vec3] = []
        var towards: [Vec3] = []
        for c in cells where c.count >= 3 {
            points.append(c.sum / c.count)
            towards.append(c.towards)
        }
        // Small enough to keep the two sides of a thin wall apart.
        let radius = 2 * cell
        let hash = PointHash(points, cell: radius)
        var out = ScannedSurface()
        for i in points.indices {
            guard let n = SurfaceNormal.estimate(at: points[i], in: hash, radius: radius) else { continue }
            out.append(points[i], normal: n.dot(towards[i]) < 0 ? -n : n)
        }
        return out
    }
}
