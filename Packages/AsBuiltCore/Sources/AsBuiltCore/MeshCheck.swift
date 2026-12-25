import Foundation

/// What a mesh is fit for: its size, and whether it is one closed surface. Nothing is repaired.
///
/// A phone scan of an object usually has holes (the side it stood on, thin or shiny parts). A 3D printer needs a closed
/// surface, so these counts say what still has to be repaired or scanned again.
public struct MeshCheck: Codable, Equatable, Sendable {
    /// Triangles with an area, after equal corners were joined.
    public var triangles = 0
    /// Extent along the axes of the file, metres.
    public var size = Vec3.zero
    /// Separate connected pieces.
    public var parts = 0
    /// Edges with a triangle on one side only: the rims of holes.
    public var openEdges = 0
    /// Closed or open chains of such edges.
    public var holes = 0
    /// Length of the longest rim, metres.
    public var largestHole = 0.0
    /// Edges shared by three or more triangles.
    public var sharedEdges = 0
    /// Edges where the two triangles face opposite ways.
    public var turnedEdges = 0
    /// Triangles without an area (left out of the other counts).
    public var emptyTriangles = 0

    public init() {}

    /// One closed surface that has an inside and an outside, as a slicer needs it.
    public var isClosed: Bool { triangles > 0 && openEdges == 0 && sharedEdges == 0 && turnedEdges == 0 }

    /// One line for the notes of a scan. The mesh is Y up.
    public var summary: String {
        guard triangles > 0 else { return "The model is empty." }
        func mm(_ v: Double) -> String { String(format: "%.0f", v * 1000) }
        var text = "Model \(mm(size.x)) × \(mm(size.z)) × \(mm(size.y)) mm (width, depth, height), size not checked: compare one side with a tape or caliper. "
        if isClosed { text += "The surface is closed." } else {
            var found: [String] = []
            if holes > 0 { found.append("\(holes) \(holes == 1 ? "hole" : "holes"), longest rim \(mm(largestHole)) mm") }
            if sharedEdges > 0 { found.append("\(sharedEdges) edges with more than two triangles") }
            if turnedEdges > 0 { found.append("\(turnedEdges) edges with sides turned the wrong way") }
            text += "Not ready for 3D printing: " + found.joined(separator: ", ") + "."
        }
        if parts > 1 { text += " It has \(parts) separate pieces." }
        return text
    }

    /// Corners at the same place count as one: texture seams store them several times.
    public static func check(_ mesh: Mesh) -> MeshCheck {
        var out = MeshCheck()
        var lo = Vec3(.infinity, .infinity, .infinity), hi = Vec3(-.infinity, -.infinity, -.infinity)
        var known: [SIMD3<Float>: Int32] = [:]
        known.reserveCapacity(mesh.vertexCount)
        var points: [Vec3] = []
        var corner = [Int32](repeating: -1, count: mesh.vertexCount)
        for i in 0..<mesh.vertexCount {
            let key = SIMD3(mesh.positions[3 * i], mesh.positions[3 * i + 1], mesh.positions[3 * i + 2])
            guard key.x.isFinite, key.y.isFinite, key.z.isFinite else { continue }
            if let k = known[key] { corner[i] = k } else {
                known[key] = Int32(points.count)
                corner[i] = Int32(points.count)
                points.append(mesh.vertex(i))
            }
        }

        // Every edge once: how many triangles use it, and the sum of their directions along it (0 for a proper pair).
        var edges: [UInt64: (uses: Int32, balance: Int32)] = [:]
        edges.reserveCapacity(mesh.indices.count / 2)
        var tree = Array(Int32(0)..<Int32(points.count)), used = [Bool](repeating: false, count: points.count)
        for t in 0..<mesh.triangleCount {
            guard let (i, j, k) = mesh.triangle(t) else { out.emptyTriangles += 1; continue }
            let a = corner[i], b = corner[j], c = corner[k]
            guard a >= 0, b >= 0, c >= 0, a != b, b != c, a != c else { out.emptyTriangles += 1; continue }
            out.triangles += 1
            for (p, q) in [(a, b), (b, c), (c, a)] {
                let key = UInt64(min(p, q)) << 32 | UInt64(max(p, q))
                var e = edges[key] ?? (uses: 0, balance: 0)
                e.uses += 1
                e.balance += p < q ? 1 : -1
                edges[key] = e
                join(&tree, p, q)
            }
            for v in [a, b, c] where !used[Int(v)] {
                used[Int(v)] = true
                let p = points[Int(v)]
                lo = Vec3(min(lo.x, p.x), min(lo.y, p.y), min(lo.z, p.z))
                hi = Vec3(max(hi.x, p.x), max(hi.y, p.y), max(hi.z, p.z))
            }
        }
        guard out.triangles > 0 else { return out }
        out.size = hi - lo
        for v in points.indices where used[v] && root(&tree, Int32(v)) == Int32(v) { out.parts += 1 }

        // Rims: open edges that touch belong together.
        var rim = Array(Int32(0)..<Int32(points.count)), open: [(Int32, Int32)] = []
        for (key, e) in edges {
            if e.uses == 1 {
                let p = Int32(key >> 32), q = Int32(key & 0xFFFF_FFFF)
                open.append((p, q))
                join(&rim, p, q)
            } else if e.uses > 2 {
                out.sharedEdges += 1
            } else if e.balance != 0 {
                out.turnedEdges += 1
            }
        }
        out.openEdges = open.count
        var length: [Int32: Double] = [:]
        for (p, q) in open { length[root(&rim, p), default: 0] += (points[Int(p)] - points[Int(q)]).length }
        out.holes = length.count
        out.largestHole = length.values.max() ?? 0
        return out
    }

    private static func root(_ tree: inout [Int32], _ v: Int32) -> Int32 {
        var r = v
        while tree[Int(r)] != r { r = tree[Int(r)] }
        var k = v
        while tree[Int(k)] != r { (k, tree[Int(k)]) = (tree[Int(k)], r) }
        return r
    }

    private static func join(_ tree: inout [Int32], _ a: Int32, _ b: Int32) {
        let x = root(&tree, a), y = root(&tree, b)
        if x != y { tree[Int(max(x, y))] = min(x, y) }
    }
}
