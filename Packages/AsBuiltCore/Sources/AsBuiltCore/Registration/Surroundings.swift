import Foundation

/// How well one piece agrees with surfaces recorded before it, at one position.
struct Evidence {
    /// A place where the piece disagrees, in the piece's own uncorrected frame.
    struct Spot {
        let position: Vec3
        let group: Int
    }

    /// Samples that lie on known surfaces, per facing group.
    var matches = [Int](repeating: 0, count: Facing.count)
    /// Own samples that form a second layer beside a known surface, or stand where an earlier frame looked through.
    var spots: [Spot] = []
    var layered = 0
    var seenThrough = 0
    /// Known surfaces this piece looked through. Only some are tested; each counts `missingWeight`.
    var missingSpots: [Spot] = []
    var missingWeight = 1.0
    /// Distance across the surface for each second-layer sample.
    var gaps: [Double] = []

    var matched: Int { matches.reduce(0, +) }
    var missing: Int { Int(Double(missingSpots.count) * missingWeight) }
    var contradicting: Int { layered + seenThrough + missing }
    var judged: Int { matched + contradicting }
    var contradictingShare: Double { judged > 0 ? Double(contradicting) / Double(judged) : 0 }
    var score: Double { Double(matched) - 1.5 * Double(layered + seenThrough) - Double(missing) }

    /// Matches that fix the horizontal position, counted in the direction they fix it least.
    /// A floor or a single wall gives 0: it cannot show a shift along itself.
    var hold: Double { Evidence.hold(matches) }

    static func hold(_ matches: [Int]) -> Double { horizontal(matches.map { Double($0) }).smallest }

    /// Is there a wall direction in which many judged samples disagree?
    var isOneSided: Bool {
        var against = [Int](repeating: 0, count: Facing.count)
        for s in spots { against[s.group] += 1 }
        for (a, m) in zip(against, matches) where a >= 8 && Double(a) > 0.3 * Double(m + a) { return true }
        return false
    }

    /// Contradictions per facing group that belong to large connected surfaces (walls, beams, columns).
    /// Compact things may simply have been moved, so they say nothing about the position of the piece.
    func largeContradictions() -> [Double] {
        var out = [Double](repeating: 0, count: Facing.count)
        for (list, weight) in [(spots, 1.0), (missingSpots, missingWeight)] {
            let points = list.map(\.position)
            for group in PointHash.clusters(points, reach: 0.35) where group.count >= 4 {
                let box = Bounds(group.map { points[$0] })
                guard box.footprint >= 1.3 || box.size.y >= 2.3 else { continue }
                for i in group { out[list[i].group] += weight }
            }
        }
        return out
    }

    /// How far large contradictions outweigh the matches, in the worst direction.
    func refutation(by large: [Double]) -> Double {
        let sideways = Evidence.horizontal((0..<8).map { large[$0] - Double(matches[$0]) }).largest
        return max(sideways, large[8] + large[9] - Double(matches[8] + matches[9]))
    }

    /// Eigenvalues of the sum of w · n · nᵀ over the eight wall directions.
    private static func horizontal(_ w: [Double]) -> (smallest: Double, largest: Double) {
        var a = 0.0, b = 0.0, c = 0.0
        for i in 0..<8 {
            let t = Double(i) * Double.pi / 4
            a += w[i] * cos(t) * cos(t)
            b += w[i] * sin(t) * sin(t)
            c += w[i] * cos(t) * sin(t)
        }
        let r = ((a - b) * (a - b) + 4 * c * c).squareRoot()
        return ((a + b - r) / 2, (a + b + r) / 2)
    }
}

/// Everything a piece is compared with: the accepted map, and the other pieces of the same pass at given positions.
struct Surroundings {
    /// 2 cm samples of the accepted map; nil when there is no map yet.
    let map: SurfaceCloud?
    let mapViews: [DepthView]
    /// 2 cm samples and depth views of the pieces of this pass.
    let own: SurfaceCloud
    let ownViews: [DepthView]
    let ownViewOwners: [Int]
    let memory: DepthMemory
    /// Largest distance across a surface that still counts as the same surface.
    let tolerance: Double

    enum Verdict {
        case match, new, seenThrough
        case layered(Double)

        var isContradiction: Bool {
            switch self {
            case .match, .new: return false
            case .seenThrough, .layered: return true
            }
        }
    }

    /// The frames that could have seen a region, and the pieces that may be used there (nil: only the map).
    struct Vantage {
        let mapViews: [DepthView]
        let ownViews: [DepthView]
        let allowed: [Bool]?
    }

    func vantage(for piece: ScanPiece, at x: Motion, allowed: [Bool]?) -> Vantage {
        let center = x.point(piece.bounds.center), radius = piece.bounds.radius
        func reaches(_ v: DepthView) -> Bool { v.mayReach(center, radius: radius, sight: memory.sight) }
        var ownInView: [DepthView] = []
        if let allowed {
            for (i, v) in ownViews.enumerated() where allowed[ownViewOwners[i]] && reaches(v) { ownInView.append(v) }
        }
        return Vantage(mapViews: mapViews.filter(reaches), ownViews: ownInView, allowed: allowed)
    }

    /// Compares one sample with the accepted map first, then with the other pieces.
    func verdict(at p: Vec3, facing n: Vec3, from v: Vantage) -> Verdict {
        if let map {
            let r = verdict(map.contact(at: p, facing: n, tolerance: tolerance), v.mapViews, p, n)
            if case .new = r {} else { return r }
        }
        guard let allowed = v.allowed else { return .new }
        return verdict(own.contact(at: p, facing: n, tolerance: tolerance, allowed: allowed), v.ownViews, p, n)
    }

    private func verdict(_ c: Contact, _ views: [DepthView], _ p: Vec3, _ n: Vec3) -> Verdict {
        switch c {
        case .match: return .match
        case .layer(let gap): return .layered(gap)
        case .occupied: return .new
        case .clear: return memory.lookedThrough(views, p, n) ? .seenThrough : .new
        }
    }

    /// Judges a piece at position `x`. `views`: the piece's own depth views. `limit`: known surfaces tested against them.
    func judge(_ piece: ScanPiece, views: [DepthView], at x: Motion, allowed: [Bool]?, limit: Int) -> Evidence {
        var e = Evidence()
        let v = vantage(for: piece, at: x, allowed: allowed)
        for s in piece.evidenceSamples {
            let group = Facing.group(s.normal, axis: piece.axis)
            switch verdict(at: x.point(s.position), facing: x.direction(s.normal), from: v) {
            case .match:
                e.matches[group] += 1
            case .new:
                break
            case .layered(let gap):
                e.layered += 1
                e.gaps.append(gap)
                e.spots.append(Evidence.Spot(position: s.position, group: group))
            case .seenThrough:
                e.seenThrough += 1
                e.spots.append(Evidence.Spot(position: s.position, group: group))
            }
        }

        // The other way round: known surfaces inside this piece's space that it did not see but looked through.
        let center = x.point(piece.bounds.center), radius = piece.bounds.radius
        var ball = Bounds()
        ball.add(center)
        ball = ball.grown(by: Vec3(radius, radius, radius))
        var known: [SurfaceSample] = []
        func collect(_ s: SurfaceSample) {
            let p = x.inversePoint(s.position)
            if piece.bounds.contains(p) { known.append(SurfaceSample(p, normal: x.inverseDirection(s.normal))) }
        }
        if let map { for i in map.indices(in: ball) { collect(map.samples[i]) } }
        if let allowed { for i in own.indices(in: ball) where allowed[own.owner(of: i)] { collect(own.samples[i]) } }
        let step = max(1, known.count / limit)
        for i in stride(from: 0, to: known.count, by: step) {
            let p = known[i].position, n = known[i].normal
            if piece.surface.isOccupied(p, within: 0.06) || !memory.lookedThrough(views, p, n) { continue }
            e.missingSpots.append(Evidence.Spot(position: p, group: Facing.group(n, axis: piece.axis)))
        }
        e.missingWeight = Double(step * piece.evidenceSamples.count) / Double(max(1, piece.surface.samples.count))
        return e
    }

    /// Samples of a piece that lie on allowed surfaces, per facing group.
    func support(for piece: ScanPiece, at x: Motion, allowed: [Bool], leavingOut skip: Set<Int64> = []) -> [Int] {
        var matches = [Int](repeating: 0, count: Facing.count)
        let v = vantage(for: piece, at: x, allowed: allowed)
        for s in piece.evidenceSamples {
            if !skip.isEmpty && skip.contains(PieceSolver.objectCell(s.position)) { continue }
            if case .match = verdict(at: x.point(s.position), facing: x.direction(s.normal), from: v) {
                matches[Facing.group(s.normal, axis: piece.axis)] += 1
            }
        }
        return matches
    }
}
