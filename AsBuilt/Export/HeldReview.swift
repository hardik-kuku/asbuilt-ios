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
/// and undo is appended to held-review.json. A save that was cut off is completed at the next start (`finish`).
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
        try finish(in: dir)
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
    ///
    /// The app can be closed between any two writes. So a note goes first, then the decisions, then the points, then the
    /// count in the scan record. While the note is there, `finish` completes the work from the decisions.
    static func apply(_ ledger: HeldAreaLedger, in dir: URL) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        try keepOriginal(in: dir)
        let model = try rebuilt(ledger, in: dir)
        let decisions = file("held-review.json", dir)
        let before = try? Data(contentsOf: decisions)
        try Data().write(to: note(dir))
        do {
            try JSONIO.write(ledger, to: decisions)
            try PLY.pointCloud(model).write(to: file("fused.ply", dir), options: .atomic)
        } catch {
            // The points are still the old ones, so the old decisions belong to them. If this fails too, the note stays.
            if let before { try before.write(to: decisions, options: .atomic) }
            else if FileManager.default.fileExists(atPath: decisions.path) { try FileManager.default.removeItem(at: decisions) }
            try? FileManager.default.removeItem(at: note(dir))
            throw error
        }
        // Decisions and points are saved. If only the count fails, the note stays and the next start puts it right.
        if (try? saveCount(model.count, in: dir)) != nil { try? FileManager.default.removeItem(at: note(dir)) }
        return model.count
    }

    /// Completes a decision that was cut off while it was saved. Returns the number of points, or nil when nothing was
    /// open. A scan without decisions is never touched.
    @discardableResult
    static func finish(in dir: URL) throws -> Int? {
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        let decisions = file("held-review.json", dir), noted = fm.fileExists(atPath: note(dir).path)
        guard fm.fileExists(atPath: decisions.path) else {
            // Cut off before the first decision was written: the points are still the recorded ones.
            if noted { try fm.removeItem(at: note(dir)) }
            return nil
        }
        guard fm.fileExists(atPath: file("fused-original.ply", dir).path) else { return nil }
        // Earlier builds wrote no note and wrote the points first. Then the count in the record is still the old one.
        guard noted || countDiffers(in: dir) else { return nil }
        guard let ledger = JSONIO.read(HeldAreaLedger.self, from: decisions) else { throw CocoaError(.fileReadCorruptFile) }
        let model = try rebuilt(ledger, in: dir)
        try PLY.pointCloud(model).write(to: file("fused.ply", dir), options: .atomic)
        try saveCount(model.count, in: dir)
        if noted { try fm.removeItem(at: note(dir)) }
        return model.count
    }

    /// The untouched original plus what the user added.
    private static func rebuilt(_ ledger: HeldAreaLedger, in dir: URL) throws -> PointCloud {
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
        let voxelSize = JSONIO.read(ScanRecord.self, from: file("scan.json", dir))?.voxelSize ?? 0.01
        var model = try readCloud("fused-original.ply", dir)
        model = HeldAreaMerge.reviewedCloud(original: model, held: areas, regionSize: areaSize, ledger: ledger)
        return ReviewedModel.cloud(original: model, held: parts, ledger: ledger, voxelSize: voxelSize)
    }

    /// Copies fused.ply once, before the first decision. The copy gets its name only when it is complete, because a
    /// file with that name is taken for the untouched original from then on.
    private static func keepOriginal(in dir: URL) throws {
        let fm = FileManager.default
        let original = file("fused-original.ply", dir), copy = file("fused-original.part", dir)
        guard !fm.fileExists(atPath: original.path) else { return }
        if fm.fileExists(atPath: copy.path) { try fm.removeItem(at: copy) }
        try fm.copyItem(at: file("fused.ply", dir), to: copy)
        try fm.moveItem(at: copy, to: original)
    }

    private static func saveCount(_ count: Int, in dir: URL) throws {
        // Read again: the scan may have been renamed while the cloud was rebuilt.
        guard var scan = JSONIO.read(ScanRecord.self, from: file("scan.json", dir)), scan.pointCount != count else { return }
        scan.pointCount = count
        try JSONIO.write(scan, to: file("scan.json", dir))
    }

    /// The header of fused.ply names another number of points than the scan record.
    private static func countDiffers(in dir: URL) -> Bool {
        guard let scan = JSONIO.read(ScanRecord.self, from: file("scan.json", dir)),
              let handle = try? FileHandle(forReadingFrom: file("fused.ply", dir)) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 1024) else { return false }
        let words = String(decoding: head, as: UTF8.self).split(whereSeparator: { $0 == " " || $0.isNewline })
        guard let i = words.firstIndex(of: "vertex"), i + 1 < words.count, let count = Int(words[i + 1]) else { return false }
        return count != scan.pointCount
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

    /// There while a decision is being saved.
    private static func note(_ dir: URL) -> URL { file("held-review.unfinished", dir) }

    /// The start of the app and the review screen may work on the same scan.
    private static let lock = NSLock()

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
