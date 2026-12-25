import UIKit
import AsBuiltCore

struct ReportData: Codable {
    var app = "Enhcept AsBuilt"
    var generated = Date()
    var project: String
    var scan: ScanRecord
    var meter: MeterInfo?
    var meterSelfTestPassed: Bool
    var references: [ReferenceItem]
    var checkup: ReportedCheckup?
    /// Status, figure and grade in one place. `fieldVerified` and `statement` repeat it for older readers.
    var accuracy: AccuracyReport
    var fieldVerified: Bool
    var statement: String
    /// Repeat-pass review: what was held and what the user decided (optional for older readers).
    var repeatPassReview: [String]? = nil
    /// Walls compared with the LiDAR surface (optional for older readers).
    var wallCheck: [String]? = nil
    /// Says when the corrected elements could not be read (optional for older readers).
    var layoutWarning: String? = nil
    /// Says that the operator limited the scan to a part of it (optional for older readers).
    var scanArea: String? = nil
}

/// Reports measurement checks and their limits separately from model completeness.
enum ReportBuilder {
    static func accuracy(_ c: ReportContext) -> AccuracyReport { AccuracyReport(c.checkup, c.references) }

    static func data(_ c: ReportContext) -> ReportData {
        let accuracy = Self.accuracy(c)
        return ReportData(project: c.projectName, scan: c.scan, meter: c.references.meter,
                   meterSelfTestPassed: c.references.selfTestPassed, references: c.references.measuredItems,
                   checkup: c.checkup.map { ReportedCheckup($0, c.references) },
                   accuracy: accuracy, fieldVerified: accuracy.fieldVerified, statement: accuracy.statement,
                   repeatPassReview: repeatPassLines(c),
                   wallCheck: c.scanDir.flatMap { WallReview.load($0) }.map { walls in WallReview.lines(walls).map { $0.text } },
                   layoutWarning: c.scanDir.flatMap(ElementEdits.warning), scanArea: areaLine(c))
    }

    static func areaLine(_ c: ReportContext) -> String? {
        guard let dir = c.scanDir, ScanArea.region(in: dir) != nil else { return nil }
        if ScanArea.isUnreadable(in: dir) { return ScanArea.unreadable }
        return "The operator marked a part of this scan as the area that matters. "
            + (ScanArea.limitsFiles ? "What lies outside it is not in the files; the original scan is kept complete." : "The exported files still contain the whole scan.")
            + (edgeLine(in: dir).map { " " + $0 } ?? "")
    }

    /// Names the elements that lie partly in the scan area and are still not in the files. Nil when there are none.
    static func edgeLine(in dir: URL) -> String? {
        let all = BoxElement.withIDs(BoxElement.layout(in: dir) ?? []).filter { !$0.isLeftOut && !$0.isWaiting }
        let names = BoxElement.crossing(all, ScanArea.region(in: dir)).map(\.name)
        guard !names.isEmpty else { return nil }
        let shown = names.prefix(8).joined(separator: ", ") + (names.count > 8 ? " and \(names.count - 8) more" : "")
        return "Only a small part of these elements lies in the area, so they are left out: \(shown)."
    }

    /// Plain lines describing each repeat pass, held areas and the user's decisions.
    static func repeatPassLines(_ c: ReportContext) -> [String]? {
        guard let dir = c.scanDir,
              let reviews = JSONIO.read([DenseIntegrator.PassReview].self, from: dir.appendingPathComponent("pass-review.json")),
              !reviews.isEmpty else { return nil }
        let ledger = JSONIO.read(HeldAreaLedger.self, from: dir.appendingPathComponent("held-review.json")) ?? HeldAreaLedger()
        var lines: [String] = []
        for r in reviews {
            lines.append("Pass \(r.number): \(r.message)")
            if let line = HeldReview.summary(of: r, in: dir, ledger: ledger) { lines.append(line) }
        }
        if reviews.contains(where: { $0.needsReview }) {
            lines.append("The capture mesh contains every pass and is exported only as unreviewed. Held point clouds are kept in review-pass files.")
        }
        return lines
    }

    static func pdf(_ c: ReportContext) -> Data { ReportPDF(c).render() }
}
