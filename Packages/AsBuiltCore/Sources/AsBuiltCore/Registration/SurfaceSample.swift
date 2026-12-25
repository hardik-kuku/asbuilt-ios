import Foundation

/// A small patch of seen surface: where it is and which way it faces (towards the phone).
struct SurfaceSample {
    var x: Float, y: Float, z: Float
    var nx: Float, ny: Float, nz: Float

    init(_ p: Vec3, normal n: Vec3) {
        x = Float(p.x); y = Float(p.y); z = Float(p.z)
        nx = Float(n.x); ny = Float(n.y); nz = Float(n.z)
    }

    @inline(__always)
    var position: Vec3 { Vec3(Double(x), Double(y), Double(z)) }
    @inline(__always)
    var normal: Vec3 { Vec3(Double(nx), Double(ny), Double(nz)) }

    @inline(__always)
    func moved(by m: Motion) -> SurfaceSample {
        SurfaceSample(m.point(position), normal: m.direction(normal))
    }
}

/// Averages samples per grid cell. Surfaces that face opposite ways inside one cell stay apart,
/// so the two sides of a thin wall are never mixed.
struct SampleAverager {
    let cell: Double
    private var index = KeyIndex()
    private var means: [SurfaceSample] = []
    private var counts: [Float] = []

    init(cell: Double) { self.cell = cell }

    init(_ samples: [SurfaceSample], cell: Double) {
        self.cell = cell
        for s in samples { add(s) }
    }

    var isEmpty: Bool { means.isEmpty }

    mutating func add(_ s: SurfaceSample) {
        let key = PointHash.key(s.position, cell: cell)
        var i = index.insert(key)
        if i < means.count, means[i].normal.dot(s.normal) < 0 { i = index.insert(~key) }
        if i == means.count {
            means.append(s)
            counts.append(1)
            return
        }
        counts[i] += 1
        let w = 1 / counts[i]
        var m = means[i]
        m.x += (s.x - m.x) * w
        m.y += (s.y - m.y) * w
        m.z += (s.z - m.z) * w
        m.nx += (s.nx - m.nx) * w
        m.ny += (s.ny - m.ny) * w
        m.nz += (s.nz - m.nz) * w
        means[i] = m
    }

    /// One averaged sample per cell, optionally only inside a box.
    func samples(in box: Bounds? = nil) -> [SurfaceSample] {
        var out: [SurfaceSample] = []
        if box == nil { out.reserveCapacity(means.count) }
        for m in means {
            if let box, !box.contains(m.position) { continue }
            out.append(SurfaceSample(m.position, normal: m.normal.normalized))
        }
        return out
    }
}

/// Ten facing groups: eight around the vertical axis (group 0 looks along `axis`), then up and down.
/// Evidence is balanced over the groups, so the small side faces of a beam count as much as a long wall.
enum Facing {
    static let count = 10

    static func group(_ n: Vec3, axis: Vec3) -> Int {
        if abs(n.y) > 0.7 { return n.y > 0 ? 8 : 9 }
        let angle = atan2(n.z * axis.x - n.x * axis.z, n.x * axis.x + n.z * axis.z)
        return (Int((angle / (Double.pi / 4)).rounded()) + 8) % 8
    }

    /// Main wall direction. Walls at right angles to each other vote for the same direction.
    static func mainAxis(_ samples: [SurfaceSample]) -> Vec3 {
        var c = 0.0, s = 0.0
        for q in samples where abs(q.ny) <= 0.5 {
            let f = 4 * atan2(Double(q.nz), Double(q.nx))
            c += cos(f)
            s += sin(f)
        }
        let t = atan2(s, c) / 4
        return Vec3(cos(t), 0, sin(t))
    }

    /// At most `limit` samples per 30 cm cube and facing group.
    static func spread(_ samples: [SurfaceSample], limit: Int, axis: Vec3) -> [SurfaceSample] {
        var index = KeyIndex()
        var groups: [[SurfaceSample]] = []
        for s in samples {
            let p = s.position
            let x = Int64((p.x / 0.3).rounded(.down)), y = Int64((p.y / 0.3).rounded(.down))
            let z = Int64((p.z / 0.3).rounded(.down))
            let i = index.insert(PointHash.key(x, y, z * 16 + Int64(group(s.normal, axis: axis))))
            if i == groups.count { groups.append([]) }
            groups[i].append(s)
        }
        return groups.flatMap { evenly($0, limit) }
    }

    /// At most `walls` samples per wall direction and `flat` samples each for floors and ceilings.
    static func balance(_ samples: [SurfaceSample], walls: Int, flat: Int, axis: Vec3) -> [SurfaceSample] {
        var groups = [[SurfaceSample]](repeating: [], count: count)
        for s in samples { groups[group(s.normal, axis: axis)].append(s) }
        return groups.enumerated().flatMap { evenly($0.element, $0.offset < 8 ? walls : flat) }
    }

    /// Up to `limit` items, evenly spread over the list.
    private static func evenly(_ list: [SurfaceSample], _ limit: Int) -> [SurfaceSample] {
        guard list.count > limit else { return list }
        let step = Double(list.count) / Double(limit)
        var out: [SurfaceSample] = []
        out.reserveCapacity(limit)
        var k = 0.0
        while Int(k) < list.count && out.count < limit {
            out.append(list[Int(k)])
            k += step
        }
        return out
    }
}

/// Which way the surface faces at a point, from the points around it.
enum SurfaceNormal {
    /// Nil when there are too few neighbours or they do not lie in a plane.
    static func estimate(at p: Vec3, in hash: PointHash, radius: Double) -> Vec3? {
        var n = 0.0
        var sum = Vec3.zero
        var xx = 0.0, xy = 0.0, xz = 0.0, yy = 0.0, yz = 0.0, zz = 0.0
        hash.forEach(near: p, within: radius) { _, d in
            n += 1
            sum = sum + d
            xx += d.x * d.x; xy += d.x * d.y; xz += d.x * d.z
            yy += d.y * d.y; yz += d.y * d.z; zz += d.z * d.z
        }
        guard n >= 5 else { return nil }
        let c = sum / n
        guard let e = flattest(xx: xx - n * c.x * c.x, xy: xy - n * c.x * c.y, xz: xz - n * c.x * c.z,
                               yy: yy - n * c.y * c.y, yz: yz - n * c.y * c.z, zz: zz - n * c.z * c.z),
              e.second > 0, e.smallest <= 0.25 * e.second else { return nil }
        return e.direction
    }

    /// Direction of least spread of a symmetric 3x3 matrix, with its two smallest eigenvalues (closed form, no allocation).
    static func flattest(xx: Double, xy: Double, xz: Double, yy: Double, yz: Double, zz: Double)
        -> (smallest: Double, second: Double, direction: Vec3)? {
        let q = (xx + yy + zz) / 3
        let a = xx - q, b = yy - q, c = zz - q
        let off = xy * xy + xz * xz + yz * yz
        let p2 = a * a + b * b + c * c + 2 * off
        guard p2 > 1e-24 else { return nil }
        let p = (p2 / 6).squareRoot()
        let det1 = a * (b * c - yz * yz)
        let det2 = xy * (xy * c - yz * xz)
        let det3 = xz * (xy * yz - b * xz)
        let r = (det1 - det2 + det3) / (2 * p * p * p)
        let f = acos(max(-1, min(1, r))) / 3
        let largest = q + 2 * p * cos(f)
        let smallest = q + 2 * p * cos(f + 2 * Double.pi / 3)
        let second = 3 * q - smallest - largest
        let u = Vec3(xx - smallest, xy, xz), v = Vec3(xy, yy - smallest, yz), w = Vec3(xz, yz, zz - smallest)
        let k = u.cross(v), l = u.cross(w), m = v.cross(w)
        let kk = k.dot(k), ll = l.dot(l), mm = m.dot(m)
        let best = kk >= ll && kk >= mm ? k : (ll >= mm ? l : m)
        let length = best.length
        guard length > 0 else { return nil }
        return (smallest, second, best / length)
    }
}

/// What lies around one sample in a `SurfaceCloud`.
enum Contact {
    /// A surface facing the same way within the tolerance.
    case match
    /// A second, parallel surface close by, at this distance across it.
    case layer(Double)
    /// Something is there, but neither of the above.
    case occupied
    /// Nothing within 6 cm.
    case clear
}

/// Surface samples in a uniform grid, searchable by position and facing.
final class SurfaceCloud: Sendable {
    private static let cell = 0.16
    /// Two surfaces face the same way when their normals differ by less than about 40 degrees.
    static let sameFacing = 0.77

    /// Sorted by grid cell.
    let samples: [SurfaceSample]
    /// The piece each sample belongs to. Empty when all samples form one map.
    private let owners: [Int32]
    private let table: CellTable

    init(_ input: [SurfaceSample], owners inputOwners: [Int32] = []) {
        let t = CellTable(count: input.count) { PointHash.key(input[$0].position, cell: SurfaceCloud.cell) }
        samples = t.order.map { input[Int($0)] }
        owners = inputOwners.isEmpty ? [] : t.order.map { inputOwners[Int($0)] }
        table = t
    }

    @inline(__always)
    func owner(of i: Int) -> Int { Int(owners[i]) }

    /// The closest sample within `r` that faces the same way as `n`. `allowed` lists the owners that may be used (empty: all).
    func nearest(to p: Vec3, facing n: Vec3, within r: Double, allowed: [Bool] = []) -> Int? {
        var best = -1
        var bestD = r * r
        for x in PointHash.cells(p.x, r, SurfaceCloud.cell) {
            for y in PointHash.cells(p.y, r, SurfaceCloud.cell) {
                for z in PointHash.cells(p.z, r, SurfaceCloud.cell) {
                    for t in table.range(PointHash.key(x, y, z)) {
                        let s = samples[t]
                        let d = p - s.position
                        let l = d.dot(d)
                        if l >= bestD || n.dot(s.normal) < SurfaceCloud.sameFacing { continue }
                        if !allowed.isEmpty && !allowed[Int(owners[t])] { continue }
                        bestD = l
                        best = t
                    }
                }
            }
        }
        return best < 0 ? nil : best
    }

    /// Is there any sample within `r` of `p`, whichever way it faces?
    func isOccupied(_ p: Vec3, within r: Double) -> Bool {
        let r2 = r * r
        for x in PointHash.cells(p.x, r, SurfaceCloud.cell) {
            for y in PointHash.cells(p.y, r, SurfaceCloud.cell) {
                for z in PointHash.cells(p.z, r, SurfaceCloud.cell) {
                    for t in table.range(PointHash.key(x, y, z)) {
                        let d = samples[t].position - p
                        if d.dot(d) <= r2 { return true }
                    }
                }
            }
        }
        return false
    }

    /// Compares a sample at `p` facing `n` with the surfaces around it. `tolerance` is the distance across the surface.
    func contact(at p: Vec3, facing n: Vec3, tolerance: Double, allowed: [Bool] = []) -> Contact {
        let sideways = 0.04, layerLimit = 0.15, layerSideways = 0.05
        var closest = Double.infinity
        var layers = 0.0
        var gap = Double.infinity
        var side = Vec3.zero
        for step in 0..<2 {
            let wide = step == 1
            let r = wide ? 0.16 : 0.05
            let r2 = r * r
            for x in PointHash.cells(p.x, r, SurfaceCloud.cell) {
                for y in PointHash.cells(p.y, r, SurfaceCloud.cell) {
                    for z in PointHash.cells(p.z, r, SurfaceCloud.cell) {
                        for t in table.range(PointHash.key(x, y, z)) {
                            let s = samples[t]
                            let d = p - s.position
                            let l = d.dot(d)
                            if l > r2 || (!allowed.isEmpty && !allowed[Int(owners[t])]) { continue }
                            if l < closest { closest = l }
                            let m = s.normal
                            if n.dot(m) < SurfaceCloud.sameFacing { continue }
                            let across = d.dot(m)
                            let along = d - m * across
                            let along2 = along.dot(along)
                            if abs(across) <= tolerance {
                                if along2 <= sideways * sideways { return .match }
                            } else if wide && abs(across) <= layerLimit && along2 <= layerSideways * layerSideways {
                                layers += 1
                                side = side + along
                                gap = min(gap, abs(across))
                            }
                        }
                    }
                }
            }
        }
        // A second layer must cover the spot. Samples all to one side mean an edge or a step.
        if layers >= 4 && (side / layers).length <= 0.018 { return .layer(gap) }
        return closest > 0.06 * 0.06 ? .clear : .occupied
    }

    /// Numbers of all samples inside a box, in grid order.
    func indices(in box: Bounds) -> [Int] {
        guard !box.isEmpty else { return [] }
        let c = box.center, h = box.size * 0.5
        var out: [Int] = []
        for x in PointHash.cells(c.x, h.x, SurfaceCloud.cell) {
            for y in PointHash.cells(c.y, h.y, SurfaceCloud.cell) {
                for z in PointHash.cells(c.z, h.z, SurfaceCloud.cell) {
                    for t in table.range(PointHash.key(x, y, z)) where box.contains(samples[t].position) { out.append(t) }
                }
            }
        }
        return out
    }
}
