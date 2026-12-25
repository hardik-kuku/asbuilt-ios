import Foundation

/// Compares a new scan pass with what earlier passes already captured, area by area.
///
/// Why local: a room can agree well overall (walls, floor, ceiling) while one beam or
/// column in the new pass sits a few centimetres away from where the first pass put it.
/// Fusing that pass draws the beam twice. A single global overlap score hides this.
///
/// For each cube of space (`regionSize`) the check asks:
/// 1. Do the new samples lie on surfaces already captured? -> `consistent`.
/// 2. If not, is there an earlier surface parallel to them within `maxShift`?
///    No -> `newSurface` (hidden face now visible, new room, new element). Kept.
/// 3. Yes -> estimate one translation (point-to-plane, translation only) that moves the
///    unmatched samples onto the earlier surfaces. If it explains them, the area looks like
///    the same geometry captured twice with a shift: `possibleDuplicate`. A second real
///    element close beside the first looks the same, so this is a review flag, never a merge.
///    Otherwise `unexplained` (moved object, partial hidden face, distortion): also review.
///
/// Nothing is removed or moved here. The caller keeps held areas separate. Shifts larger
/// than `maxShift`, and shifts smaller than about 1.5 x `tolerance`, cannot be detected.
public enum RepeatPassCheck {
    public struct Settings: Sendable {
        /// Thinning spacing for the comparison (metres).
        public var spacing = 0.02
        /// Edge of the cubic areas that are judged separately (metres).
        public var regionSize = 0.6
        /// A sample agrees when an earlier sample lies within this distance (metres).
        public var tolerance = 0.03
        /// Largest misalignment searched for (metres).
        public var maxShift = 0.15
        /// Neighbourhood radius for local surface normals (metres).
        public var normalRadius = 0.05
        /// Areas with fewer new samples are not judged.
        public var minSamples = 40
        /// Samples per area are thinned to at most this many (speed bound).
        public var maxSamplesPerRegion = 600
        public var consistentFraction = 0.75
        public var partnerFraction = 0.5
        public var alignedFraction = 0.6

        public init() {}
    }

    public enum Kind: String, Codable, Sendable {
        case consistent, newSurface, possibleDuplicate, unexplained

        /// Areas that must not be fused without review.
        public var isHeld: Bool { self == .possibleDuplicate || self == .unexplained }
    }

    public struct Region: Codable, Sendable, Equatable {
        /// Integer cube index (capture frame, Y up): cube spans index * regionSize ... + regionSize.
        public let index: [Int]
        public let center: Vec3
        public let samples: Int
        /// Fraction of new samples already on an earlier surface.
        public let matchedFraction: Double
        public let kind: Kind
        /// Translation that moves the new samples onto the earlier ones (pass -> reference),
        /// only along directions the surfaces constrain. Set for `possibleDuplicate` and `unexplained`.
        public let shift: Vec3?
    }

    public struct Report: Codable, Sendable {
        public let regionSize: Double
        public let regions: [Region]

        public func count(_ kind: Kind) -> Int { regions.filter { $0.kind == kind }.count }
        public func samples(_ kind: Kind) -> Int { regions.filter { $0.kind == kind }.reduce(0) { $0 + $1.samples } }
        public var heldRegions: [Region] { regions.filter { $0.kind.isHeld } }
        public var largestDuplicateShift: Double? {
            regions.filter { $0.kind == .possibleDuplicate }.compactMap { $0.shift?.length }.max()
        }

        /// Returns a test for "this point lies in an area held for review". Build it once,
        /// then call it per voxel.
        public func heldTest() -> (Vec3) -> Bool {
            let held = Set(heldRegions.map(\.index))
            let size = regionSize
            guard size > 0, !held.isEmpty else { return { _ in false } }
            return { held.contains(RepeatPassCheck.regionIndex($0, size: size)) }
        }
    }

    static func regionIndex(_ p: Vec3, size: Double) -> [Int] {
        [Int((p.x / size).rounded(.down)), Int((p.y / size).rounded(.down)), Int((p.z / size).rounded(.down))]
    }

    /// `pass` and `reference` are surface samples (voxel centroids) in the same frame.
    public static func compare(pass: [Vec3], reference: [Vec3], settings s: Settings = Settings()) -> Report {
        let ps = thin(pass, spacing: s.spacing)
        let ref = thin(reference, spacing: s.spacing)
        let refHash = PointHash(ref, cell: max(s.tolerance, 0.05))
        let passHash = PointHash(ps, cell: max(s.normalRadius, 0.05))
        var refNormals = NormalCache(points: ref, hash: refHash, radius: s.normalRadius)
        var passNormals = NormalCache(points: ps, hash: passHash, radius: s.normalRadius)

        var buckets: [[Int]: [Int]] = [:]
        for (i, p) in ps.enumerated() { buckets[regionIndex(p, size: s.regionSize), default: []].append(i) }

        var regions: [Region] = []
        let partnerRadius = s.maxShift + s.tolerance
        let parallel = cos(20 * Double.pi / 180)
        for key in buckets.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            let all = buckets[key]!
            guard all.count >= s.minSamples else { continue }
            let step = max(1, all.count / s.maxSamplesPerRegion)
            let idx = stride(from: 0, to: all.count, by: step).map { all[$0] }
            let center = Vec3((Double(key[0]) + 0.5) * s.regionSize, (Double(key[1]) + 0.5) * s.regionSize,
                              (Double(key[2]) + 0.5) * s.regionSize)

            let unmatched = idx.filter { refHash.nearest(to: ps[$0], within: s.tolerance) == nil }
            let f0 = Double(idx.count - unmatched.count) / Double(idx.count)
            func region(_ kind: Kind, _ shift: Vec3? = nil) -> Region {
                Region(index: key, center: center, samples: all.count, matchedFraction: f0, kind: kind, shift: shift)
            }
            if f0 >= s.consistentFraction || unmatched.count < s.minSamples / 2 {
                regions.append(region(.consistent)); continue
            }

            // Is there an earlier surface parallel to the unmatched samples, close by?
            var withPartner = 0
            for i in unmatched {
                guard let n = passNormals.normal(i) else { continue }
                let p = ps[i]
                let found = refHash.indices(near: p, within: partnerRadius).contains { j in
                    guard let m = refNormals.normal(j), abs(n.dot(m)) >= parallel else { return false }
                    let d = p - ref[j]
                    let dn = d.dot(m)
                    return (d - m * dn).length <= 0.04 && abs(dn) >= s.tolerance * 0.5
                }
                if found { withPartner += 1 }
            }
            if Double(withPartner) / Double(unmatched.count) < s.partnerFraction {
                regions.append(region(.newSurface)); continue
            }

            // Translation-only point-to-plane alignment of the unmatched samples.
            var t = Vec3.zero
            var lastA: [[Double]] = [[0, 0, 0], [0, 0, 0], [0, 0, 0]]
            for _ in 0..<12 {
                var a: [[Double]] = [[0, 0, 0], [0, 0, 0], [0, 0, 0]]
                var b = Vec3.zero
                var used = 0
                for i in unmatched {
                    guard let n = passNormals.normal(i) else { continue }
                    let q = ps[i] + t
                    var best: Int?
                    var bestD = Double.infinity
                    for j in refHash.indices(near: q, within: partnerRadius) {
                        guard let m = refNormals.normal(j), abs(n.dot(m)) >= parallel else { continue }
                        let d = (q - ref[j]).length
                        if d < bestD { bestD = d; best = j }
                    }
                    guard let j = best, let m = refNormals.normal(j) else { continue }
                    let e = (q - ref[j]).dot(m)
                    b = b - m * e
                    let mv = [m.x, m.y, m.z]
                    for r in 0..<3 { for c in 0..<3 { a[r][c] += mv[r] * mv[c] } }
                    used += 1
                }
                guard used >= 10 else { break }
                lastA = a
                let reg = 1e-4 * Double(used)
                guard let delta = solve3([[a[0][0] + reg, a[0][1], a[0][2]],
                                          [a[1][0], a[1][1] + reg, a[1][2]],
                                          [a[2][0], a[2][1], a[2][2] + reg]], b) else { break }
                t = t + delta
                if t.length > s.maxShift { t = t * (s.maxShift / t.length) }
                if delta.length < 1e-4 { break }
            }
            // Keep only directions the surfaces actually constrain (e.g. not along a beam axis).
            let eig = symmetricEigen3(lastA)
            let top = eig.values.max() ?? 0
            var constrained = Vec3.zero
            if top > 0 {
                for (v, vec) in zip(eig.values, eig.vectors) where v >= 0.05 * top {
                    constrained = constrained + vec * t.dot(vec)
                }
            }
            let aligned = unmatched.filter { refHash.nearest(to: ps[$0] + constrained, within: s.tolerance) != nil }.count
            let fU = Double(aligned) / Double(unmatched.count)
            let kind: Kind = fU >= s.alignedFraction && constrained.length >= 1.5 * s.tolerance
                ? .possibleDuplicate : .unexplained
            regions.append(region(kind, constrained))
        }
        return Report(regionSize: s.regionSize, regions: regions)
    }

    static func thin(_ points: [Vec3], spacing: Double) -> [Vec3] {
        var sums: [Int64: (Double, Double, Double, Double)] = [:]
        for p in points where p.x.isFinite && p.y.isFinite && p.z.isFinite {
            let k = PointHash.key(p, cell: spacing)
            let v = sums[k] ?? (0, 0, 0, 0)
            sums[k] = (v.0 + p.x, v.1 + p.y, v.2 + p.z, v.3 + 1)
        }
        return sums.values.map { Vec3($0.0 / $0.3, $0.1 / $0.3, $0.2 / $0.3) }
    }

    /// Solves a 3x3 system by Gaussian elimination with partial pivoting.
    static func solve3(_ m: [[Double]], _ b: Vec3) -> Vec3? {
        var a = [[m[0][0], m[0][1], m[0][2], b.x],
                 [m[1][0], m[1][1], m[1][2], b.y],
                 [m[2][0], m[2][1], m[2][2], b.z]]
        for c in 0..<3 {
            var piv = c
            for r in c..<3 where abs(a[r][c]) > abs(a[piv][c]) { piv = r }
            guard abs(a[piv][c]) > 1e-12 else { return nil }
            a.swapAt(c, piv)
            for r in 0..<3 where r != c {
                let f = a[r][c] / a[c][c]
                for k in c..<4 { a[r][k] -= f * a[c][k] }
            }
        }
        return Vec3(a[0][3] / a[0][0], a[1][3] / a[1][1], a[2][3] / a[2][2])
    }
}

/// Lazily computed local surface normals (PCA of neighbours). Nil where not planar enough.
struct NormalCache {
    let points: [Vec3]
    let hash: PointHash
    let radius: Double
    private var cache: [Int: Vec3?] = [:]

    init(points: [Vec3], hash: PointHash, radius: Double) {
        self.points = points
        self.hash = hash
        self.radius = radius
    }

    mutating func normal(_ i: Int) -> Vec3? {
        if let c = cache[i] { return c }
        let n = compute(i)
        cache[i] = .some(n)
        return n
    }

    private func compute(_ i: Int) -> Vec3? {
        let nb = hash.indices(near: points[i], within: radius)
        guard nb.count >= 5 else { return nil }
        var c = Vec3.zero
        for j in nb { c = c + hash.points[j] }
        c = c / Double(nb.count)
        var xx = 0.0, xy = 0.0, xz = 0.0, yy = 0.0, yz = 0.0, zz = 0.0
        for j in nb {
            let d = hash.points[j] - c
            xx += d.x * d.x; xy += d.x * d.y; xz += d.x * d.z
            yy += d.y * d.y; yz += d.y * d.z; zz += d.z * d.z
        }
        let e = symmetricEigen3([[xx, xy, xz], [xy, yy, yz], [xz, yz, zz]])
        guard e.values[1] > 0, e.values[0] <= 0.25 * e.values[1] else { return nil }
        return e.vectors[0]
    }
}
