import Foundation
import AsBuiltCore

/// Something a scan pass held back and the user decides on: a part of a newer scan (`PassAlignment`) or an area of a
/// scan made before build 7 (`RepeatPassCheck`).
struct HeldItem: Identifiable, Sendable {
    enum Kind: Sendable {
        case part(PassAlignment.Part)
        case area(RepeatPassCheck.Region)
    }

    let pass: Int
    /// Key of its decisions in held-review.json.
    let region: [Int]
    let kind: Kind
    let pointCount: Int
    /// Points for display, thinned: as recorded, and at the proposed correction.
    let recorded: PointCloud
    let corrected: PointCloud?

    var id: String { "\(pass)|\(region)" }

    /// The correction is certain within the limits of the check.
    var isCertain: Bool {
        if case .part(let p) = kind { return p.kind == .shifted }
        return false
    }

    /// Distance between the recorded and the proposed position (metres).
    var shift: Double? {
        switch kind {
        case .part(let p): return p.shift
        case .area(let r): return r.shift?.length
        }
    }
}

/// Files behind the review screen.
///
/// The first decision copies fused.ply to fused-original.ply once. After that fused.ply is always rebuilt from that
/// original plus what the user added. The original, passN.ply and review-passN.ply are never changed. Every decision
/// and undo is appended to held-review.json.
enum HeldReview {
    struct PassCloud: Identifiable, Sendable {
        let number: Int
        let cloud: PointCloud
        var id: Int { number }
    }

    struct Content: Sendable {
        var items: [HeldItem] = []
        /// The merged part of each pass, thinned for display.
        var passes: [PassCloud] = []
        var ledger = HeldAreaLedger()
    }

    /// What a pass held back, in the format of the build that recorded it.
    private enum Held {
        case parts(PassAlignment)
        case areas(RepeatPassCheck.Report)
    }

    static func hasItems(in dir: URL, reviews: [PassReview]) -> Bool {
        reviews.contains { r in
            (r.heldAreas ?? 0) > 0 && (r.included || FileManager.default.fileExists(atPath: alignmentFile(r, dir).path))
        }
    }

    static func load(_ dir: URL) throws -> Content {
        let reviews = readReviews(dir)
        var out = Content()
        out.ledger = JSONIO.read(HeldAreaLedger.self, from: file("held-review.json", dir)) ?? HeldAreaLedger()
        let share = max(50_000, 600_000 / max(1, reviews.count))
        for (i, review) in reviews.filter({ $0.included }).enumerated() { // passN.ply counts merged passes only
            if let points = try? readCloud("pass\(i + 1).ply", dir, maxPoints: share) {
                out.passes.append(PassCloud(number: review.number, cloud: points))
            }
        }
        for review in reviews {
            guard let held = readHeld(review, dir) else { continue }
            let points = try readCloud("review-pass\(review.number).ply", dir)
            switch held {
            case .parts(let alignment):
                out.items += alignment.parts.map { item($0, pass: review.number, held: points) }
            case .areas(let report):
                out.items += report.heldRegions.map { item($0, of: report, pass: review.number, held: points) }
            }
        }
        return out
    }

    /// Rebuilds fused.ply for these decisions and saves them. Returns the number of points of the model.
    static func apply(_ ledger: HeldAreaLedger, in dir: URL) throws -> Int {
        let fused = file("fused.ply", dir), original = file("fused-original.ply", dir), record = file("scan.json", dir)
        if !FileManager.default.fileExists(atPath: original.path) {
            try FileManager.default.copyItem(at: fused, to: original)
        }
        var areas: [Int: PointCloud] = [:]
        var areaSize = 0.6
        var parts: [(alignment: PassAlignment, review: PointCloud)] = []
        for review in readReviews(dir) {
            guard let held = readHeld(review, dir) else { continue }
            let points = try readCloud("review-pass\(review.number).ply", dir)
            switch held {
            case .parts(let alignment):
                parts.append((alignment: alignment, review: points))
            case .areas(let report):
                areas[review.number] = points
                areaSize = report.regionSize
            }
        }
        let voxelSize = JSONIO.read(ScanRecord.self, from: record)?.voxelSize ?? 0.01
        var model = try readCloud("fused-original.ply", dir)
        model = HeldAreaMerge.reviewedCloud(original: model, held: areas, regionSize: areaSize, ledger: ledger)
        model = ReviewedModel.cloud(original: model, held: parts, ledger: ledger, voxelSize: voxelSize)
        try PLY.pointCloud(model).write(to: fused, options: .atomic)
        try JSONIO.write(ledger, to: file("held-review.json", dir))
        // Read again: the scan may have been renamed while the cloud was rebuilt.
        if var scan = JSONIO.read(ScanRecord.self, from: record) {
            scan.pointCount = model.count
            try JSONIO.write(scan, to: record)
        }
        return model.count
    }

    /// A line for the report: what a pass held back and what became of it.
    static func summary(of review: PassReview, in dir: URL, ledger: HeldAreaLedger) -> String? {
        let regions: [[Int]]
        switch readHeld(review, dir) {
        case .parts(let alignment): regions = alignment.parts.map { [$0.id] }
        case .areas(let report): regions = report.heldRegions.map { $0.index }
        case nil: return nil
        }
        var aligned = 0, added = 0, kept = 0, undecided = 0
        for region in regions {
            switch ledger.decision(pass: review.number, region: region) {
            case .alignAndAdd: aligned += 1
            case .addToModel: added += 1
            case .keepOut: kept += 1
            case nil: undecided += 1
            }
        }
        return "  Held: \(regions.count) · aligned and merged: \(aligned) · added as recorded: \(added) · kept out: \(kept) · still undecided: \(undecided)"
    }

    // MARK: Items

    private static func item(_ part: PassAlignment.Part, pass: Int, held: PointCloud) -> HeldItem {
        let hasCorrection = part.slices.contains { $0.correction != nil }
        return HeldItem(pass: pass, region: [part.id], kind: .part(part), pointCount: part.pointCount,
                        recorded: display(ReviewedModel.points(of: part, in: held, corrected: false)),
                        corrected: hasCorrection ? display(ReviewedModel.points(of: part, in: held, corrected: true)) : nil)
    }

    private static func item(_ area: RepeatPassCheck.Region, of report: RepeatPassCheck.Report, pass: Int, held: PointCloud) -> HeldItem {
        let points = HeldAreaMerge.points(of: held, region: area.index, regionSize: report.regionSize)
        return HeldItem(pass: pass, region: area.index, kind: .area(area), pointCount: points.count,
                        recorded: display(points), corrected: nil)
    }

    /// Thinned and white, so that the 3D view can tint it.
    private static func display(_ cloud: PointCloud) -> PointCloud {
        let xyz = cloud.subsampled(maxPoints: 60_000).positions
        return PointCloud(positions: xyz, colors: [UInt8](repeating: 255, count: xyz.count))
    }

    // MARK: Files

    private static func file(_ name: String, _ dir: URL) -> URL { dir.appendingPathComponent(name) }

    private static func alignmentFile(_ review: PassReview, _ dir: URL) -> URL {
        file("alignment-pass\(review.number).json", dir)
    }

    private static func readReviews(_ dir: URL) -> [PassReview] {
        JSONIO.read([PassReview].self, from: file("pass-review.json", dir)) ?? []
    }

    private static func readCloud(_ name: String, _ dir: URL, maxPoints: Int? = nil) throws -> PointCloud {
        try PLY.readPointCloud(Data(contentsOf: file(name, dir), options: .mappedIfSafe), maxPoints: maxPoints)
    }

    private static func readHeld(_ review: PassReview, _ dir: URL) -> Held? {
        guard (review.heldAreas ?? 0) > 0 else { return nil }
        if let alignment = JSONIO.read(PassAlignment.self, from: alignmentFile(review, dir)) { return .parts(alignment) }
        // Before build 7 a pass that was rejected as a whole had no areas to decide on.
        let url = file("repeat-check-pass\(review.number).json", dir)
        guard review.included, let report = JSONIO.read(RepeatPassCheck.Report.self, from: url) else { return nil }
        return .areas(report)
    }
}
