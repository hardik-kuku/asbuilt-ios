import Foundation

/// ARKit mesh classes (same raw values as ARMeshClassification).
public enum MeshClass: UInt8, CaseIterable, Sendable {
    case none = 0, wall, floor, ceiling, table, seat, window, door

    public var name: String {
        switch self {
        case .none: return "other"
        case .wall: return "wall"
        case .floor: return "floor"
        case .ceiling: return "ceiling"
        case .table: return "table"
        case .seat: return "seat"
        case .window: return "window"
        case .door: return "door"
        }
    }
}

/// Triangle mesh in metres (capture frame, Y up).
public struct Mesh: Sendable {
    public var positions: [Float]
    public var indices: [UInt32]
    /// Optional per-triangle class (`MeshClass` raw value); empty when unknown.
    public var faceClasses: [UInt8]

    public init(positions: [Float] = [], indices: [UInt32] = [], faceClasses: [UInt8] = []) {
        self.positions = positions
        self.indices = indices
        self.faceClasses = faceClasses
    }

    public var vertexCount: Int { positions.count / 3 }
    public var triangleCount: Int { indices.count / 3 }
    public var isEmpty: Bool { indices.count < 3 || positions.count < 9 }

    @inline(__always)
    public func vertex(_ i: Int) -> Vec3 {
        Vec3(Double(positions[3 * i]), Double(positions[3 * i + 1]), Double(positions[3 * i + 2]))
    }

    /// Triangle `t` as three vertex indices, or nil when an index is out of range.
    @inline(__always)
    public func triangle(_ t: Int) -> (Int, Int, Int)? {
        let a = Int(indices[3 * t]), b = Int(indices[3 * t + 1]), c = Int(indices[3 * t + 2])
        let n = vertexCount
        guard a < n, b < n, c < n else { return nil }
        return (a, b, c)
    }

    /// Area-weighted smooth vertex normals (packed xyz).
    public func vertexNormals() -> [Float] {
        var acc = [Double](repeating: 0, count: positions.count)
        for t in 0..<triangleCount {
            guard let (a, b, c) = triangle(t) else { continue }
            let pa = vertex(a)
            let fn = (vertex(b) - pa).cross(vertex(c) - pa)
            for v in [a, b, c] {
                acc[3 * v] += fn.x
                acc[3 * v + 1] += fn.y
                acc[3 * v + 2] += fn.z
            }
        }
        var out = [Float](repeating: 0, count: positions.count)
        for v in 0..<vertexCount {
            let n = Vec3(acc[3 * v], acc[3 * v + 1], acc[3 * v + 2]).normalized
            out[3 * v] = Float(n.x)
            out[3 * v + 1] = Float(n.y)
            out[3 * v + 2] = Float(n.z)
        }
        return out
    }

    public var surfaceArea: Double {
        var area = 0.0
        for t in 0..<triangleCount {
            guard let (a, b, c) = triangle(t) else { continue }
            let pa = vertex(a)
            area += 0.5 * (vertex(b) - pa).cross(vertex(c) - pa).length
        }
        return area
    }

    /// Evenly samples the surface (about one point per spacing^2), deterministic.
    /// Used to measure on small object models whose vertices are too sparse.
    public func sampleSurface(spacing: Double, maxPoints: Int = 3_000_000) -> PointCloud {
        var pc = PointCloud()
        let area = surfaceArea
        guard area > 0, spacing > 0 else { return pc }
        var density = 1 / (spacing * spacing)
        if area * density > Double(maxPoints) { density = Double(maxPoints) / area }
        var rng = SplitMix64(seed: 0x5EED)
        var carry = 0.0
        for t in 0..<triangleCount {
            guard let (ia, ib, ic) = triangle(t) else { continue }
            let a = vertex(ia), b = vertex(ib), c = vertex(ic)
            let ab = b - a, ac = c - a
            carry += 0.5 * ab.cross(ac).length * density
            let n = Int(carry)
            carry -= Double(n)
            for _ in 0..<n {
                var u = rng.nextUnit(), v = rng.nextUnit()
                if u + v > 1 {
                    u = 1 - u
                    v = 1 - v
                }
                pc.append(a + ab * u + ac * v, r: 200, g: 200, b: 200)
            }
        }
        return pc
    }

    /// The mesh vertices as a grey point cloud.
    public func vertexCloud() -> PointCloud {
        PointCloud(positions: positions)
    }
}

/// Small deterministic random generator (no Foundation randomness, same on every platform).
struct SplitMix64 {
    var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in [0, 1).
    mutating func nextUnit() -> Double {
        Double(next() >> 11) / 9_007_199_254_740_992.0
    }
}

/// Compact internal mesh file (`mesh.bin`) so big scans reload fast.
public enum MeshIO {
    static let magic: UInt32 = 0x4853_4D41 // "AMSH"

    public static func encode(_ m: Mesh) -> Data {
        var w = ByteWriter(capacity: 16 + m.positions.count * 4 + m.indices.count * 4 + m.faceClasses.count)
        w.u32(magic)
        w.u32(UInt32(m.positions.count))
        w.u32(UInt32(m.indices.count))
        w.u32(UInt32(m.faceClasses.count))
        for f in m.positions { w.f32(f) }
        for i in m.indices { w.u32(i) }
        w.append(m.faceClasses)
        return w.data
    }

    public static func decode(_ data: Data) throws -> Mesh {
        let b = [UInt8](data)
        guard b.count >= 16, readU32(b, 0) == magic else { throw FormatError.badFile("mesh.bin") }
        let np = Int(readU32(b, 4)), ni = Int(readU32(b, 8)), nc = Int(readU32(b, 12))
        guard b.count >= 16 + np * 4 + ni * 4 + nc else { throw FormatError.truncated }
        var o = 16
        var positions = [Float]()
        positions.reserveCapacity(np)
        for _ in 0..<np {
            positions.append(Float(bitPattern: readU32(b, o)))
            o += 4
        }
        var indices = [UInt32]()
        indices.reserveCapacity(ni)
        for _ in 0..<ni {
            indices.append(readU32(b, o))
            o += 4
        }
        let classes = Array(b[o..<(o + nc)])
        return Mesh(positions: positions, indices: indices, faceClasses: classes)
    }
}
