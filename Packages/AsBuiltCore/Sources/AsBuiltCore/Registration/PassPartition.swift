import Foundation

/// Splits the recorded points of a pass into what joins the model and what is kept for review.
/// Every point stays where it was recorded.
public struct PassPartition {
    /// Fitting points.
    public let accepted: VoxelGrid
    /// Held points, part after part. Saved as review-passN.ply.
    public let review: PointCloud
    /// The parts, with their points in `review`.
    public let parts: [PassAlignment.Part]

    /// `points`: the recorded points of each piece, in the order the pieces were given to the aligner.
    public init(_ result: PassAligner.Result, points: [WeightedCloud], voxelSize: Double) {
        let pieces = result.alignment.pieces
        precondition(points.count == pieces.count, "one point cloud per piece")
        accepted = VoxelGrid(voxelSize: voxelSize)
        var held: [Int: PointCloud] = [:]
        var places: [Int: [(piece: Int, points: PointCloud)]] = [:]
        for (k, piece) in pieces.enumerated() {
            let numbers = result.changedPlaces(piece: k)
            func isPlain(_ p: Vec3) -> Bool { numbers.isEmpty || result.changedPlace(of: p, piece: k) == nil }
            if piece.state.isHeld {
                held[k] = points[k].cloud(minObservations: 2, where: isPlain)
            } else {
                accepted.merge(points[k], where: isPlain)
            }
            for number in numbers {
                let cloud = points[k].cloud(minObservations: 2) { result.changedPlace(of: $0, piece: k) == number }
                if !cloud.isEmpty { places[number, default: []].append((piece: k, points: cloud)) }
            }
        }

        var builder = PartBuilder(pieces: pieces)
        for group in PassPartition.heldGroups(pieces) {
            builder.add(group.map { (piece: $0, points: held[$0] ?? PointCloud()) },
                        kind: pieces[group[0]].state == .shifted ? .shifted : .uncertain)
        }
        for number in places.keys.sorted() { builder.add(places[number] ?? [], kind: .changed) }
        review = builder.review
        parts = builder.parts
    }

    /// Held pieces that follow each other with unbroken tracking and the same finding are decided on together.
    private static func heldGroups(_ pieces: [PassAlignment.Piece]) -> [[Int]] {
        var groups: [[Int]] = []
        for (k, p) in pieces.enumerated() where p.state.isHeld {
            if let last = groups.last?.last, last == k - 1, pieces[last].state == p.state, pieces[last].run == p.run {
                groups[groups.count - 1].append(k)
            } else {
                groups.append([k])
            }
        }
        return groups
    }

    private struct PartBuilder {
        let pieces: [PassAlignment.Piece]
        var review = PointCloud()
        var parts: [PassAlignment.Part] = []

        init(pieces: [PassAlignment.Piece]) { self.pieces = pieces }

        mutating func add(_ list: [(piece: Int, points: PointCloud)], kind: PassAlignment.Part.Kind) {
            var slices: [PassAlignment.Part.Slice] = []
            var box = Bounds()
            for (k, cloud) in list where !cloud.isEmpty {
                slices.append(PassAlignment.Part.Slice(first: review.count, count: cloud.count, correction: pieces[k].correction))
                for i in 0..<cloud.count { box.add(cloud.point(i)) }
                review.positions.append(contentsOf: cloud.positions)
                review.colors.append(contentsOf: cloud.colors)
            }
            guard !slices.isEmpty else { return }
            let isWhole = kind != .changed
            let shifts = list.compactMap { pieces[$0.piece].shift }
            parts.append(PassAlignment.Part(id: parts.count + 1, kind: kind, slices: slices, low: box.low, high: box.high,
                                            shift: shifts.max(),
                                            start: isWhole ? pieces[list[0].piece].start : nil,
                                            end: isWhole ? pieces[list[list.count - 1].piece].end : nil))
        }
    }
}

/// Builds the model after the user's decisions. The original cloud and the held points are never changed.
public enum ReviewedModel {
    /// The original cloud plus the held parts the user added, as recorded or at the proposed correction.
    /// Where the original already has a point, it stays: an aligned repeat scan does not draw a surface twice.
    public static func cloud(original: PointCloud, held: [(alignment: PassAlignment, review: PointCloud)],
                             ledger: HeldAreaLedger, voxelSize: Double) -> PointCloud {
        var added = PointCloud()
        for h in held {
            for part in h.alignment.parts {
                let decision = ledger.decision(pass: h.alignment.pass, region: [part.id])
                guard decision == .addToModel || decision == .alignAndAdd else { continue }
                let p = points(of: part, in: h.review, corrected: decision == .alignAndAdd)
                added.positions.append(contentsOf: p.positions)
                added.colors.append(contentsOf: p.colors)
            }
        }
        guard !added.isEmpty, voxelSize > 0, let box = added.bounds() else { return original }

        let near = Bounds([box.min, box.max]).grown(by: Vec3(voxelSize, voxelSize, voxelSize))
        var taken = KeyIndex()
        for i in 0..<original.count {
            let p = original.point(i)
            if near.contains(p) { _ = taken.insert(PointHash.key(p, cell: voxelSize)) }
        }
        var out = original
        for i in 0..<added.count {
            let before = taken.count
            _ = taken.insert(PointHash.key(added.point(i), cell: voxelSize))
            guard taken.count > before else { continue }
            out.positions.append(contentsOf: added.positions[(3 * i)..<(3 * i + 3)])
            out.colors.append(contentsOf: added.colors[(3 * i)..<(3 * i + 3)])
        }
        return out
    }

    /// Points of one part, as recorded or at the proposed correction. A slice without a correction stays as recorded.
    public static func points(of part: PassAlignment.Part, in review: PointCloud, corrected: Bool) -> PointCloud {
        var out = PointCloud()
        for s in part.slices where s.first >= 0 && s.count > 0 && s.first + s.count <= review.count {
            let xyz = Array(review.positions[(3 * s.first)..<(3 * (s.first + s.count))])
            out.positions.append(contentsOf: corrected ? s.correction?.apply(to: xyz) ?? xyz : xyz)
            out.colors.append(contentsOf: review.colors[(3 * s.first)..<(3 * (s.first + s.count))])
        }
        return out
    }
}
