import Foundation

/// Checks each scan pass against everything accepted before it, so one real beam stays one beam.
///
/// Feed it the pieces of a pass in order, then close the pass. Fitting pieces join the accepted map exactly
/// where the phone put them. Pieces that do not fit are held, with a proposed correction where one is certain.
/// The recorded points are never moved or removed here.
///
/// Not thread-safe: use from one queue. Closing a pass can take several seconds.
public final class PassAligner {
    /// Result of closing a pass. `alignment.pieces` matches the order in which the pieces were added.
    public struct Result {
        public let alignment: PassAlignment
        /// For each piece: 4 cm cells that belong to a changed place, with the number of that place.
        fileprivate let changedCells: [[Int64: Int]]

        /// The whole pass fits: every point may join the model.
        public var isAllAccepted: Bool {
            changedCells.allSatisfy(\.isEmpty) && !alignment.pieces.contains { $0.state.isHeld }
        }

        /// The changed place a point of a piece belongs to, or nil.
        public func changedPlace(of point: Vec3, piece: Int) -> Int? {
            let cells = changedCells[piece]
            return cells.isEmpty ? nil : cells[PointHash.key(point, cell: PieceGrid.coarseCell)]
        }

        /// Numbers of all changed places that touch a piece.
        public func changedPlaces(piece: Int) -> [Int] { Set(changedCells[piece].values).sorted() }
    }

    private var memory: DepthMemory
    private var accepted = SampleAverager(cell: PieceGrid.fineCell)
    private var acceptedViews: [DepthView] = []
    /// The pieces of the pass that is being recorded.
    private var current: [PassMatcher.Piece] = []
    /// The pieces of the pass closed last, for `accept`.
    private var closed: [PassMatcher.Piece] = []
    private var closedPasses = 0
    private var run = 0
    private var isAfterBreak = false
    /// Off only in tests: without the search, a shifted pass must still never be merged.
    var searchesWidely = true

    /// `range`: farthest depth that is used (metres).
    public init(range: Double) {
        memory = DepthMemory(sight: range + 0.5)
    }

    /// Tracking was interrupted, or the reported position jumped: what follows may be off.
    public func trackingBroke() {
        run += 1
        isAfterBreak = true
    }

    public func add(_ piece: ScanPiece) {
        let views = piece.glances.compactMap { memory.store($0) }
        current.append(PassMatcher.Piece(scan: piece, run: run, afterBreak: isAfterBreak, views: views))
    }

    public func closePass() -> Result {
        let pieces = current
        current = []
        closed = pieces
        closedPasses += 1
        run += 1

        let judged = pieces.indices.filter { pieces[$0].scan.isJudged }
        var outcomes: [PassMatcher.Outcome] = []
        var noise = 0.0, tolerance = 0.0
        if !judged.isEmpty {
            let box = judged.reduce(into: Bounds()) { box, k in
                box.add(pieces[k].scan.bounds.low)
                box.add(pieces[k].scan.bounds.high)
            }
            let near = box.grown(by: Vec3(0.8, 0.8, 0.8))
            let map = PassMatcher.Map(samples: accepted.samples(in: near), views: acceptedViews.filter {
                $0.mayReach(near.center, radius: near.radius, sight: memory.sight)
            })
            var matcher = PassMatcher(pieces: judged.map { pieces[$0] }, map: map, isFirstPass: closedPasses == 1, memory: memory)
            matcher.searchesWidely = searchesWidely
            outcomes = matcher.match()
            noise = matcher.noise
            tolerance = matcher.tolerance
        }
        let all = pieces.indices.map { k in
            outcome(of: k, in: pieces, judged: judged, outcomes: outcomes)
        }
        for (piece, o) in zip(pieces, all) where !o.state.isHeld { extend(with: piece, leavingOut: o.changed) }
        // When the end of this pass did not fit, the phone may still be off in the next one. An empty pass changes nothing.
        if let last = all.last { isAfterBreak = last.state.isHeld }
        return result(pieces, all, noise: noise, tolerance: tolerance)
    }

    /// The user accepted a correction for held pieces of the pass closed last: later passes are compared with them too.
    public func accept(_ corrections: [Int: Placement]) {
        for (k, placement) in corrections.sorted(by: { $0.key < $1.key }) where closed.indices.contains(k) {
            extend(with: closed[k], movedBy: Motion(placement))
        }
    }

    /// Everything accepted so far, as surface points that know which side they were seen from.
    public var acceptedSurface: ScannedSurface {
        var out = ScannedSurface()
        for s in accepted.samples() { out.append(s.position, normal: s.normal) }
        return out
    }

    /// A piece with too little surface to judge follows the nearest judged piece recorded with unbroken tracking.
    private func outcome(of k: Int, in pieces: [PassMatcher.Piece], judged: [Int],
                         outcomes: [PassMatcher.Outcome]) -> PassMatcher.Outcome {
        if let i = judged.firstIndex(of: k) { return outcomes[i] }
        let center = pieces[k].scan.center
        let sameRun = judged.indices.filter { pieces[judged[$0]].run == pieces[k].run }
        guard let i = sameRun.min(by: { abs(judged[$0] - k) < abs(judged[$1] - k) }) else {
            // Nothing to go by: trust unbroken tracking, but keep out what follows a break.
            return PassMatcher.Outcome(state: pieces[k].afterBreak ? .uncertain : .start, motion: Motion(pivot: center))
        }
        let o = outcomes[i]
        return PassMatcher.Outcome(state: o.state.isHeld ? o.state : .linked, motion: o.motion.about(center))
    }

    private func extend(with piece: PassMatcher.Piece, leavingOut changed: [Vec3] = [], movedBy m: Motion? = nil) {
        let skip = Set(changed.map { PointHash.key($0, cell: PieceGrid.coarseCell) })
        for s in piece.scan.surface.samples {
            if !skip.isEmpty && skip.contains(PointHash.key(s.position, cell: PieceGrid.coarseCell)) { continue }
            accepted.add(m.map { s.moved(by: $0) } ?? s)
        }
        acceptedViews.append(contentsOf: m.map { m in piece.views.map { $0.moved(by: m) } } ?? piece.views)
    }

    private func result(_ pieces: [PassMatcher.Piece], _ outcomes: [PassMatcher.Outcome],
                        noise: Double, tolerance: Double) -> Result {
        // Changed samples of all pieces that lie together form one place.
        var points: [Vec3] = []
        var cells: [(piece: Int, key: Int64)] = []
        for (k, o) in outcomes.enumerated() {
            for p in o.changed {
                points.append(o.motion.point(p))
                cells.append((k, PointHash.key(p, cell: PieceGrid.coarseCell)))
            }
        }
        var changedCells = [[Int64: Int]](repeating: [:], count: pieces.count)
        for (number, group) in PointHash.clusters(points, reach: 0.35).enumerated() {
            for i in group { changedCells[cells[i].piece][cells[i].key] = number }
        }

        let zero = pieces.first?.scan.start ?? 0
        let list = zip(pieces, outcomes).map { p, o in
            PassAlignment.Piece(start: p.scan.start - zero, end: p.scan.end - zero, run: p.run, state: o.state,
                                correction: o.state.isHeld ? o.motion.placement : nil,
                                shift: o.state.isHeld ? (o.motion.point(p.scan.center) - p.scan.center).length : nil)
        }
        return Result(alignment: PassAlignment(pass: closedPasses, noise: noise, tolerance: tolerance, pieces: list),
                      changedCells: changedCells)
    }
}
