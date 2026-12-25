import Foundation

/// Aligns the pieces of one pass with the accepted map and with each other, then decides about each piece.
///
/// The phone's own positions are only questioned when surfaces contradict them. A correction is offered
/// only when it is certain: walls in two directions fix it, no large surface speaks against it, and no
/// other position fits as well. Everything that does not fit is held, never merged.
struct PassMatcher {
    struct Piece {
        let scan: ScanPiece
        /// Pieces with the same number were recorded with unbroken tracking.
        let run: Int
        /// The run began after tracking was lost or jumped.
        let afterBreak: Bool
        let views: [DepthView]
    }

    /// The accepted map near this pass.
    struct Map {
        let samples: [SurfaceSample]
        let fine: SurfaceCloud
        let coarse: SurfaceCloud
        let views: [DepthView]

        /// Nil when there is too little to compare with.
        init?(samples: [SurfaceSample], views: [DepthView]) {
            let thinned = SampleAverager(samples, cell: PieceGrid.coarseCell).samples()
            guard thinned.count > 200 else { return nil }
            self.samples = samples
            self.views = views
            fine = SurfaceCloud(samples)
            coarse = SurfaceCloud(thinned)
        }
    }

    struct Outcome {
        var state: PassAlignment.State
        /// Proposed position. Only meaningful for held pieces.
        var motion: Motion
        /// 4 cm samples that contradict earlier scans in an otherwise fitting piece (moved things, a local double).
        var changed: [Vec3] = []
    }

    /// Smallest shift that is reported (metres). Less is within the noise of phone LiDAR.
    static let smallestShift = 0.028
    /// This many matches in the weakest direction make a position certain.
    static let certain = 20.0

    let pieces: [Piece]
    let map: Map?
    let isFirstPass: Bool
    let memory: DepthMemory
    /// Off only in tests: without the search, a shifted pass must still never be merged.
    var searchesWidely = true

    private let solver: PieceSolver
    private let raw: [Motion]
    private(set) var tolerance = 0.025
    /// Typical distance across the surface between matching samples (metres).
    private(set) var noise = 0.0
    /// Other positions the search came up with. A correction is not certain while one of them fits as well.
    private var rivals: [Rival] = []
    /// 20 cm cells around moved objects, which must not pull on anything.
    private var movedObjects: Set<Int64> = []

    private struct Rival {
        let run: Int
        let x: [Motion]
        let score: Double
    }

    init(pieces: [Piece], map: Map?, isFirstPass: Bool, memory: DepthMemory) {
        self.pieces = pieces
        self.map = map
        self.isFirstPass = isFirstPass
        self.memory = memory
        raw = pieces.map { Motion(pivot: $0.scan.center) }
        let bodies = pieces.map {
            Body(samples: $0.scan.solverSamples, coarse: $0.scan.coarse, axis: $0.scan.axis, run: $0.run, joint: $0.scan.firstCamera)
        }
        solver = PieceSolver(bodies: bodies, map: map?.coarse)
    }

    mutating func match() -> [Outcome] {
        guard !pieces.isEmpty else { return [] }
        var x = raw
        solver.solve(&x)
        measureNoise(at: x)
        var evidence = judgeAll(at: x)
        if searchesWidely { searchWidely(&x, &evidence) }
        measureNoise(at: x)
        leaveOutMovedObjects(&x, &evidence)
        return decide(x, evidence)
    }

    // MARK: Alignment

    private mutating func measureNoise(at x: [Motion]) {
        noise = solver.noise(at: x)
        tolerance = max(0.025, min(0.04, 0.015 + 2 * noise))
    }

    private func surroundings(at x: [Motion]) -> Surroundings {
        var samples: [SurfaceSample] = []
        var owners: [Int32] = []
        var views: [DepthView] = []
        var viewOwners: [Int] = []
        for (k, p) in pieces.enumerated() {
            samples.append(contentsOf: p.scan.surface.samples.map { $0.moved(by: x[k]) })
            owners.append(contentsOf: repeatElement(Int32(k), count: p.scan.surface.samples.count))
            views.append(contentsOf: p.views.map { $0.moved(by: x[k]) })
            viewOwners.append(contentsOf: repeatElement(k, count: p.views.count))
        }
        return Surroundings(map: map?.fine, mapViews: map?.views ?? [], own: SurfaceCloud(samples, owners: owners),
                            ownViews: views, ownViewOwners: viewOwners, memory: memory, tolerance: tolerance)
    }

    /// Every piece against the map and all other pieces.
    private func judgeAll(at x: [Motion]) -> [Evidence] {
        let around = surroundings(at: x)
        return parallelMap(pieces.count) { k in
            around.judge(pieces[k].scan, views: pieces[k].views, at: x[k], allowed: solver.others(k), limit: 1500)
        }
    }

    /// Looks for a better position, up to 60 cm away, for every run that still contradicts something.
    private mutating func searchWidely(_ x: inout [Motion], _ evidence: inout [Evidence]) {
        for round in 0..<3 {
            let bad = pieces.indices.filter { k in
                let e = evidence[k]
                return e.judged >= 60 && (Double(e.contradicting) > max(20, 0.06 * Double(e.judged)) || e.isOneSided)
            }
            var improved = false
            for run in Set(bad.map { pieces[$0].run }).sorted() {
                var best = total(evidence)
                let quick = solver.quickScore(at: x)
                if round == 0 { rivals.append(Rival(run: run, x: x, score: best)) }
                let ranked = guesses(from: x, bad: bad.filter { pieces[$0].run == run }, run: run)
                    .map { (x: $0, score: solver.quickScore(at: $0)) }
                    .filter { $0.score > 0.8 * quick }
                    .sorted { $0.score > $1.score }
                var tried: [[Motion]] = []
                for guess in ranked where tried.count < 5 {
                    if tried.contains(where: { isSame($0, guess.x, within: 0.08) }) { continue }
                    tried.append(guess.x)
                    var y = guess.x
                    solver.solve(&y)
                    if rivals.contains(where: { $0.run == run && isSame($0.x, y, within: 0.03) }) { continue }
                    let e = judgeAll(at: y)
                    let score = total(e)
                    rivals.append(Rival(run: run, x: y, score: score))
                    if score > best + max(20, 0.01 * Double(evidence.reduce(0) { $0 + $1.judged })) {
                        x = y
                        evidence = e
                        best = score
                        improved = true
                    }
                }
            }
            if !improved { return }
            measureNoise(at: x)
            evidence = judgeAll(at: x)
        }
    }

    private func total(_ e: [Evidence]) -> Double { e.reduce(0) { $0 + $1.score } }

    /// Do two solutions put every piece in nearly the same place?
    private func isSame(_ a: [Motion], _ b: [Motion], within d: Double) -> Bool {
        pieces.indices.allSatisfy { a[$0].distance(to: b[$0], at: pieces[$0].scan.center) <= d }
    }

    /// Starting points for a run that may be far off: the whole run searched as one rigid thing, and its three
    /// best-structured bad pieces. Each piece hit is tried for the whole run and for "everything from here on".
    private func guesses(from x: [Motion], bad: [Int], run: Int) -> [[Motion]] {
        var out = wholeRunGuesses(from: x, run: run)
        let picked = bad.map { (k: $0, structure: structure(of: solver.bodies[$0])) }
            .sorted { $0.structure > $1.structure }.prefix(3).map { $0.k }
        for k in picked {
            let scan = pieces[k].scan
            let box = scan.bounds.grown(by: Vec3(0.9, 0.3, 0.9))
            var target = (map?.samples ?? []).filter { box.contains($0.position) }
            for j in pieces.indices where solver.isApart(j, k) {
                target.append(contentsOf: pieces[j].scan.surface.samples.lazy.map { $0.moved(by: x[j]) }
                    .filter { box.contains($0.position) })
            }
            guard target.count >= 200 else { continue }
            let coarse = SampleAverager(target, cell: PieceGrid.coarseCell).samples()
            let single = PieceSolver(bodies: [solver.bodies[k]], map: SurfaceCloud(coarse))
            let samples = Facing.balance(scan.coarse, walls: 60, flat: 50, axis: scan.axis)
            for hit in WideSearch.find(samples, in: coarse, around: scan.bounds, pivot: scan.center, keep: 4) {
                var y = [hit]
                single.solve(&y, iterations: 15)
                var whole = x, fromHere = x
                for j in pieces.indices where pieces[j].run == run {
                    whole[j] = y[0].about(pieces[j].scan.center)
                    if j >= k { fromHere[j] = whole[j] }
                }
                out.append(whole)
                out.append(fromHere)
            }
        }
        return out
    }

    /// The whole run against everything that is not part of it: far less ambiguous than a single piece.
    private func wholeRunGuesses(from x: [Motion], run: Int) -> [[Motion]] {
        var samples: [SurfaceSample] = []
        var target = map?.samples ?? []
        for (k, p) in pieces.enumerated() {
            if p.run == run {
                samples.append(contentsOf: p.scan.coarse.map { $0.moved(by: x[k]) })
            } else {
                target.append(contentsOf: p.scan.surface.samples.map { $0.moved(by: x[k]) })
            }
        }
        guard !samples.isEmpty, target.count >= 200 else { return [] }
        let box = Bounds(samples.map(\.position))
        let center = samples.reduce(Vec3.zero) { $0 + $1.position } / Double(samples.count)
        let thinned = SampleAverager(samples, cell: 0.08).samples()
        let axis = Facing.mainAxis(thinned)
        let body = Body(samples: Facing.balance(Facing.spread(thinned, limit: 4, axis: axis), walls: 250, flat: 250, axis: axis),
                        coarse: thinned, axis: axis)
        let coarse = SampleAverager(target, cell: PieceGrid.coarseCell).samples()
        let single = PieceSolver(bodies: [body], map: SurfaceCloud(coarse))
        let hits = WideSearch.find(Facing.balance(thinned, walls: 110, flat: 90, axis: axis), in: coarse,
                                   around: box, pivot: center, keep: 6)
        return hits.map { hit in
            var y = [hit]
            single.solve(&y, iterations: 15)
            var out = x
            for (k, p) in pieces.enumerated() where p.run == run {
                let c = p.scan.center
                out[k] = Motion(yaw: x[k].yaw + y[0].yaw, shift: y[0].point(x[k].point(c)) - c, pivot: c)
            }
            return out
        }
    }

    /// Walls in two directions make a piece easy to place: the weaker direction counts.
    private func structure(of body: Body) -> Int {
        let side = Vec3(-body.axis.z, 0, body.axis.x)
        var along = 0, across = 0
        for s in body.samples {
            if abs(s.normal.dot(body.axis)) > 0.7 { along += 1 } else if abs(s.normal.dot(side)) > 0.7 { across += 1 }
        }
        return min(along, across)
    }

    /// A moved chair or a person can drag a piece along. When all disagreement at the phone's own position is one
    /// compact object, and everything else fixes that position well, the object is left out and the pass solved again.
    private mutating func leaveOutMovedObjects(_ x: inout [Motion], _ evidence: inout [Evidence]) {
        let around = surroundings(at: raw)
        for _ in 0..<4 {
            guard let cells = movedObjectCells(x, around, known: movedObjects) else { return }
            movedObjects.formUnion(cells)
            // The old solution was dragged by the object: it is not a rival of the new one.
            let old = x
            let others = rivals.filter { !isSame($0.x, old, within: 1e-9) }
            rivals = others
            x = raw
            solver.solve(&x, leavingOut: movedObjects)
            evidence = judgeAll(at: x)
        }
    }

    /// 20 cm cells around compact moved objects, or nil when there are none.
    private func movedObjectCells(_ x: [Motion], _ around: Surroundings, known: Set<Int64>) -> Set<Int64>? {
        let still = pieces.indices.map { offset(of: $0, by: x[$0]) < PassMatcher.smallestShift }
        var found: Set<Int64> = []
        var first = 0
        while first < pieces.count {
            if still[first] { first += 1; continue }
            var last = first
            while last + 1 < pieces.count && pieces[last + 1].run == pieces[first].run && !still[last + 1] { last += 1 }
            defer { first = last + 1 }

            var points: [Vec3] = []
            for k in first...last {
                let allowed = zip(solver.others(k), still).map { $0 && $1 }
                let v = around.vantage(for: pieces[k].scan, at: raw[k], allowed: allowed)
                for s in pieces[k].scan.evidenceSamples {
                    let p = s.position, n = s.normal
                    if known.contains(PieceSolver.objectCell(p)) || abs((x[k].point(p) - p).dot(n)) < 0.012 { continue }
                    if around.verdict(at: p, facing: n, from: v).isContradiction { points.append(p) }
                }
            }
            guard points.count >= 6, !isSpreadOut(points) else { continue }
            var cells: Set<Int64> = []
            for p in points {
                for a in -1...1 { for b in -1...1 { for c in -1...1 {
                    cells.insert(PieceSolver.objectCell(p + Vec3(Double(a), Double(b), Double(c)) * 0.2))
                } } }
            }
            let without = known.union(cells)
            var matches = [Int](repeating: 0, count: Facing.count)
            for k in max(0, first - 2)...min(pieces.count - 1, last + 2) where pieces[k].run == pieces[first].run {
                let allowed = zip(solver.others(k), still).map { $0 && $1 }
                let m = around.support(for: pieces[k].scan, at: raw[k], allowed: allowed, leavingOut: without)
                for g in matches.indices { matches[g] += m[g] }
            }
            if Evidence.hold(matches) >= 2 * PassMatcher.certain { found.formUnion(cells) }
        }
        return found.isEmpty ? nil : found
    }

    /// Do these points cover more than one object?
    private func isSpreadOut(_ points: [Vec3]) -> Bool {
        var centers: [Vec3] = []
        for group in PointHash.clusters(points, reach: 0.35) where group.count >= max(4, points.count / 12) {
            let box = Bounds(group.map { points[$0] })
            if box.footprint >= 1.3 || box.size.y >= 2.0 { return true }
            centers.append(group.reduce(Vec3.zero) { $0 + points[$1] } / Double(group.count))
        }
        for (i, a) in centers.enumerated() {
            for b in centers[..<i] where (a - b).length >= 1.2 { return true }
        }
        return false
    }

    /// How far a motion carries a piece across its own surfaces: mean per facing group, largest group.
    private func offset(of k: Int, by x: Motion) -> Double {
        var mean = GroupMean()
        for s in pieces[k].scan.coarse {
            let n = s.normal
            if abs(n.y) > 0.4 && abs(n.y) < 0.7 { continue }
            let p = s.position
            mean.add(abs((x.point(p) - p).dot(n)), Facing.group(n, axis: pieces[k].scan.axis))
        }
        return mean.largest
    }

    // MARK: Decisions

    /// What one piece says about its own position, judged where the phone put it.
    private enum Finding: Int, Comparable {
        case unknown, inPlace, displaced, refuted
        static func < (a: Finding, b: Finding) -> Bool { a.rawValue < b.rawValue }
    }

    private func decide(_ x: [Motion], _ solved: [Evidence]) -> [Outcome] {
        let n = pieces.count
        let around = surroundings(at: raw)
        let moving = solver.cloud(at: x)
        let shares = solved.filter { $0.judged >= 100 }.map(\.contradictingShare).sorted()
        let usualShare = shares.isEmpty ? 0 : shares[shares.count / 2]
        let runs = runRanges()
        var findings = [Finding](repeating: .unknown, count: n)
        var isStart = [Bool](repeating: false, count: n)
        if isFirstPass { isStart[0] = true }
        /// Pieces that certainly belong to the model. Only these count as proof for later ones.
        var model = [Bool](repeating: false, count: n)

        for _ in 0..<2 {
            model = [Bool](repeating: false, count: n)
            var again = false
            for run in runs {
                var last = Finding.unknown
                for k in run {
                    let allowed = (0..<n).map { $0 < k && model[$0] && solver.isApart($0, k) }
                    if isStart[k] {
                        findings[k] = .inPlace
                    } else {
                        let e = around.judge(pieces[k].scan, views: pieces[k].views, at: raw[k], allowed: allowed, limit: 2000)
                        let moved = relativeOffset(of: k, at: x, moving: moving, allowed: allowed)
                        findings[k] = finding(for: k, at: x[k], phone: e, solved: solved[k], moved: moved, usualShare: usualShare)
                    }
                    if findings[k] != .unknown { last = findings[k] }
                    model[k] = findings[k] <= .inPlace && last == .inPlace
                }
                // A run that meets nothing known, with unbroken tracking, starts its own zone.
                if last == .unknown, let first = run.first, !pieces[first].afterBreak, !isStart[first] {
                    isStart[first] = true
                    again = true
                }
            }
            if !again { break }
        }

        var out: [Outcome] = []
        for run in runs {
            func nearest(_ k: Int, _ step: Int) -> Finding {
                var j = k + step
                while run.contains(j) {
                    if findings[j] != .unknown { return findings[j] }
                    j += step
                }
                return .unknown
            }
            // Unbroken tracking, confirmed before and after: only something in the room changed.
            for k in run where findings[k] == .refuted && nearest(k, -1) == .inPlace && nearest(k, 1) == .inPlace {
                findings[k] = .inPlace
            }
            if run.contains(where: { findings[$0] == .displaced }) && !hasCertainCorrection(x, findings, model, run) {
                for k in run where findings[k] == .displaced { findings[k] = .refuted }
            }
            for k in run {
                var f = findings[k]
                if f == .unknown {
                    let before = nearest(k, -1), after = nearest(k, 1)
                    let worst = max(before, after)
                    let mildest = before == .unknown ? after : (after == .unknown ? before : min(before, after))
                    if worst == .unknown {
                        f = pieces[k].afterBreak ? .refuted : .inPlace
                    } else if mildest == .inPlace {
                        f = .inPlace
                    } else if worst == .refuted {
                        f = .refuted
                    } else {
                        f = x[k].size < PassMatcher.smallestShift ? .inPlace : .displaced
                    }
                }
                let state: PassAlignment.State
                switch f {
                case .refuted: state = .uncertain
                case .displaced: state = .shifted
                default: state = isStart[k] ? .start : (findings[k] == .unknown ? .linked : .confirmed)
                }
                out.append(Outcome(state: state, motion: state.isHeld ? x[k] : raw[k]))
            }
        }

        let settled = settle(x, out.map(\.state))
        for k in 0..<n where out[k].state == .shifted { out[k].motion = settled[k] }

        // Small places that changed inside pieces that fit.
        let outcomes = out
        let placed = surroundings(at: outcomes.map(\.motion))
        let changed = parallelMap(n) { (k: Int) -> [Vec3] in
            guard outcomes[k].state != .uncertain else { return [] }
            let earlier: [Bool]? = map != nil ? nil : (0..<n).map { j in
                j < k && !outcomes[j].state.isHeld && solver.isApart(j, k)
            }
            return changedSamples(of: pieces[k].scan, at: outcomes[k].motion, in: placed, allowed: earlier)
        }
        for k in 0..<n { out[k].changed = changed[k] }
        return out
    }

    /// The solution may move fitting pieces by up to 3 cm, but those join the model where they were recorded. After slow
    /// drift the corrected pieces would then lie beside them. So they are fitted once more to the model as it will be:
    /// fitting pieces stay, only corrected ones move.
    private func settle(_ x: [Motion], _ states: [PassAlignment.State]) -> [Motion] {
        let used = pieces.indices.filter { states[$0] != .uncertain }
        let fixed = used.map { !states[$0].isHeld }
        guard fixed.contains(false), fixed.contains(true) else { return x }
        var bodies: [Body] = []
        for (i, k) in used.enumerated() {
            var body = solver.bodies[k]
            // An uncertain piece in between breaks the chain of the phone's tracking.
            let follows = i > 0 && used[i - 1] == k - 1 && pieces[k - 1].run == pieces[k].run
            body.run = follows ? bodies[i - 1].run : i
            bodies.append(body)
        }
        var y = used.map { states[$0].isHeld ? x[$0] : raw[$0] }
        PieceSolver(bodies: bodies, map: map?.coarse).solve(&y, iterations: 12, leavingOut: movedObjects, fixed: fixed)
        var out = x
        for (i, k) in used.enumerated() { out[k] = y[i] }
        return out
    }

    private func finding(for k: Int, at x: Motion, phone: Evidence, solved: Evidence, moved: Double, usualShare: Double) -> Finding {
        let count = pieces[k].scan.evidenceSamples.count
        let needed = max(60, count / 30)
        guard phone.judged >= needed else { return .unknown }
        let against = Double(phone.contradicting), left = Double(solved.contradicting)
        let harmless = max(10, Double(count) / 150, 2 * usualShare * Double(phone.judged))
        let isCertain = phone.hold >= PassMatcher.certain
        if against > harmless || phone.isOneSided {
            let resolves = solved.matched >= needed && left <= max(harmless, 0.35 * against) && left <= 0.6 * against
            let isBetter = resolves || solved.score > phone.score + 0.5 * against
            if isBetter && (offset(of: k, by: x) >= tolerance + 0.003 || moved >= PassMatcher.smallestShift) { return .displaced }
            if phone.refutation(by: phone.largeContradictions()) >= PassMatcher.certain { return .refuted }
            return isCertain ? .inPlace : .unknown
        }
        if moved >= PassMatcher.smallestShift && left <= against && Double(solved.matched) >= 0.95 * Double(phone.matched) {
            return .displaced
        }
        return isCertain && (moved < PassMatcher.smallestShift || x.size < PassMatcher.smallestShift) ? .inPlace : .unknown
    }

    /// How far the solution moves a piece relative to the accepted surfaces it overlaps, across those surfaces.
    private func relativeOffset(of k: Int, at x: [Motion], moving: SurfaceCloud, allowed: [Bool]) -> Double {
        var mean = GroupMean()
        for s in pieces[k].scan.evidenceSamples {
            let q = s.position
            let p = x[k].point(q), n = x[k].direction(s.normal)
            let reference: Vec3
            if map?.coarse.nearest(to: p, facing: n, within: 0.05) != nil {
                reference = q
            } else if let i = moving.nearest(to: p, facing: n, within: 0.05, allowed: allowed) {
                reference = x[moving.owner(of: i)].point(q)
            } else {
                continue
            }
            mean.add((p - reference).dot(n), Facing.group(s.normal, axis: pieces[k].scan.axis))
        }
        return mean.largest
    }

    /// Is the correction of one unbroken run certain? It must fit, and nothing else the search found may fit too.
    private func hasCertainCorrection(_ x: [Motion], _ findings: [Finding], _ model: [Bool], _ run: Range<Int>) -> Bool {
        guard fits(x, findings, model, run) else { return false }
        let number = pieces[run.lowerBound].run
        for r in rivals.filter({ $0.run == number }).sorted(by: { $0.score > $1.score }).prefix(6) {
            let isSame = run.allSatisfy { k in
                let c = pieces[k].scan.center
                return (r.x[k].point(c) - x[k].point(c)).length < 0.08
            }
            if !isSame && fits(r.x, findings, model, run) { return false }
        }
        return true
    }

    /// Fixed by accepted walls in two directions, and no large surface left that speaks against it?
    private func fits(_ x: [Motion], _ findings: [Finding], _ model: [Bool], _ run: Range<Int>) -> Bool {
        let around = surroundings(at: x)
        var matches = [Int](repeating: 0, count: Facing.count)
        var large = 0.0
        var judged = 0
        var own: [Vec3] = [], missing: [Vec3] = []
        for k in run where findings[k] != .inPlace {
            let e = around.judge(pieces[k].scan, views: pieces[k].views, at: x[k], allowed: solver.others(k), limit: 2000)
            let against = e.largeContradictions()
            if e.refutation(by: against) >= PassMatcher.certain { return false }
            large += against.reduce(0, +)
            judged += e.judged
            own.append(contentsOf: e.spots.map { x[k].point($0.position) })
            missing.append(contentsOf: e.missingSpots.map { x[k].point($0.position) })
            let allowed = pieces.indices.map { model[$0] && solver.isApart($0, k) }
            let m = around.support(for: pieces[k].scan, at: x[k], allowed: allowed)
            for g in matches.indices { matches[g] += m[g] }
        }
        guard Evidence.hold(matches) >= 2 * PassMatcher.certain, large <= 0.01 * Double(judged) else { return false }
        // A few moved things are normal; many small differences are not.
        func things(_ p: [Vec3]) -> Int { PointHash.clusters(p, reach: 0.35).filter { $0.count >= 8 }.count }
        return max(things(own), things(missing)) <= 4
    }

    /// 4 cm samples in patches that contradict earlier scans although the piece as a whole fits.
    private func changedSamples(of scan: ScanPiece, at x: Motion, in around: Surroundings, allowed: [Bool]?) -> [Vec3] {
        let v = around.vantage(for: scan, at: x, allowed: allowed)
        let verdicts = scan.coarse.map { around.verdict(at: x.point($0.position), facing: x.direction($0.normal), from: v) }
        guard verdicts.filter(\.isContradiction).count >= 8 else { return [] }
        let hash = PointHash(scan.coarse.map(\.position), cell: 0.10)
        var kept: [Vec3] = []
        for (i, s) in scan.coarse.enumerated() {
            if case .match = verdicts[i] { continue }
            var against = 0, rest = 0
            hash.forEach(near: s.position, within: 0.10) { j, _ in
                guard scan.coarse[j].normal.dot(s.normal) >= 0.5 else { return }
                if verdicts[j].isContradiction { against += 1 } else { rest += 1 }
            }
            if against >= 4 && against > rest { kept.append(s.position) }
        }
        return PointHash.clusters(kept, reach: 0.10).filter { $0.count >= 8 }.flatMap { $0.map { kept[$0] } }
    }

    private func runRanges() -> [Range<Int>] {
        var out: [Range<Int>] = []
        var first = 0
        for k in 1...pieces.count where k == pieces.count || pieces[k].run != pieces[first].run {
            out.append(first..<k)
            first = k
        }
        return out
    }
}

/// Mean per facing group; the largest one counts. Groups with few samples are ignored.
private struct GroupMean {
    private var sum = [Double](repeating: 0, count: Facing.count)
    private var count = [Double](repeating: 0, count: Facing.count)

    mutating func add(_ v: Double, _ group: Int) {
        sum[group] += v
        count[group] += 1
    }

    var largest: Double {
        zip(sum, count).filter { $0.1 >= 25 }.map { abs($0.0 / $0.1) }.max() ?? 0
    }
}
