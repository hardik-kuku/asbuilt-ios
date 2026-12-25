import Foundation
import XCTest
@testable import AsBuiltCore

/// The detector against its Python reference on the same points. `make_reference.py` writes the scans and the results; they are
/// far too large for the repository, so this runs only where ASBUILT_DETECTION_REFERENCE names their folder.
final class DetectionParityTests: XCTestCase {
    /// One `<name>.json`.
    private struct Reference: Decodable {
        struct Region: Decodable {
            let polygon: [[Double]]?
            let zmin: Double?, zmax: Double?
            let path: [[Double]]?
            let radius: Double?
        }
        struct AreaLimit: Decodable { let kept: Int, removed: Int }
        /// A flag under the name it has in `ElementDetector.Remark`.
        struct Remark: Decodable { let name: String, value: Double? }
        struct Element: Decodable {
            let kind: BoxElement.Kind
            let category: String?
            let center: [Double], xAxis: [Double]
            let length: Double, height: Double, thickness: Double
            let sidesSeen: Int?
            let seenShare: Double?
            let remarks: [Remark]

            var place: Vec3 { Vec3(center[0], center[1], center[2]) }
            var axis: Vec3 { Vec3(xAxis[0], xAxis[1], xAxis[2]) }
        }
        struct Result: Decodable {
            let floorZ: Double?, ceilingZ: Double?
            let buildingDirectionDeg: Double?
            let areaLimit: AreaLimit
            let elements: [Element]
        }
        let region: Region?
        let result: Result
    }

    /// Everything that is not the same in one scan, and the largest differences of all, tolerated or not.
    private struct Report {
        var differences: [String] = []
        var degrees = 0.0, place = 0.0, size = 0.0

        /// Both missing, or both there and close enough.
        mutating func check(_ what: String, _ got: Double?, _ want: Double?, within tolerance: Double) {
            if got == nil && want == nil { return }
            if let got, let want, abs(got - want) <= tolerance { return }
            func text(_ v: Double?) -> String { v.map { String(format: "%.4f", $0) } ?? "nothing" }
            differences.append("\(what) \(text(got)) instead of \(text(want))")
        }
    }

    private static let level = 0.005, place = 0.01, size = 0.005
    /// The reference rounds its direction to 0.01 degrees, heights in its flags to 1 cm and shares to 1 %.
    private static let degrees = 0.05 + 0.005, heightInRemark = 0.005 + 0.005, share = 0.02

    func testSameResultsAsTheReference() throws {
        guard let folder = ProcessInfo.processInfo.environment["ASBUILT_DETECTION_REFERENCE"], !folder.isEmpty else {
            throw XCTSkip("set ASBUILT_DETECTION_REFERENCE to a folder written by make_reference.py")
        }
        let directory = URL(fileURLWithPath: folder, isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder)
        let points = files.filter { $0.hasSuffix(".f32") }.map { String($0.dropLast(4)) }
        let results = files.filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }
        // With either file missing, the scan is reported as unreadable.
        let names = Set(points + results).sorted()
        XCTAssertFalse(names.isEmpty, "no scans in \(folder)")
        let reports: [Report] = parallelMap(names.count) { i in
            do {
                return try compare(directory.appendingPathComponent(names[i]))
            } catch {
                return Report(differences: ["cannot be read: \(error)"])
            }
        }
        for (name, report) in zip(names, reports) where !report.differences.isEmpty {
            XCTFail("\(name): \(report.differences.count) differences\n  " + report.differences.joined(separator: "\n  "))
        }
        let degrees = reports.map(\.degrees).max() ?? 0
        let place = 1000 * (reports.map(\.place).max() ?? 0), size = 1000 * (reports.map(\.size).max() ?? 0)
        let differing = reports.filter { !$0.differences.isEmpty }.count
        print("\(names.count) scans compared, \(differing) differ. Largest differences: direction "
            + String(format: "%.2f degrees, place %.1f mm, size %.1f mm", degrees, place, size))
    }

    private func compare(_ scan: URL) throws -> Report {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let reference = try decoder.decode(Reference.self, from: Data(contentsOf: scan.appendingPathExtension("json")))
        let bytes = [UInt8](try Data(contentsOf: scan.appendingPathExtension("f32")))
        // The file is Z up, the app's clouds are Y up.
        var positions: [Float] = []
        positions.reserveCapacity(bytes.count / 4)
        for i in 0..<(bytes.count / 12) {
            func value(_ k: Int) -> Float { Float(bitPattern: readU32(bytes, 12 * i + 4 * k)) }
            positions += [value(0), value(2), -value(1)]
        }
        let found = ElementDetector.find(in: PointCloud(positions: positions), region: reference.region.map(region))
        return compare(found, with: reference.result)
    }

    private func region(_ r: Reference.Region) -> ScanRegion {
        ScanRegion(outline: (r.polygon ?? []).map { PlanPoint($0[0], $0[1]) }, lowest: r.zmin, highest: r.zmax,
                   path: (r.path ?? []).map { Vec3($0[0], $0[1], $0[2]) }, reach: r.radius)
    }

    private func compare(_ got: ElementDetector.Result, with want: Reference.Result) -> Report {
        var report = Report()
        report.check("points inside the area limit", Double(got.kept), Double(want.areaLimit.kept), within: 2)
        report.check("points outside the area limit", Double(got.leftOut), Double(want.areaLimit.removed), within: 2)
        report.check("floor", got.floor, want.floorZ, within: DetectionParityTests.level)
        report.check("ceiling", got.ceiling, want.ceilingZ, within: DetectionParityTests.level)
        if let direction = want.buildingDirectionDeg {
            // Up to 90 degrees: 89.9 and -0.1 are the same.
            report.degrees = abs((got.direction - direction).remainder(dividingBy: 90))
            if !(report.degrees <= DetectionParityTests.degrees) {
                report.differences.append(String(format: "direction %.3f instead of %.2f degrees", got.direction, direction))
            }
        }
        for kind in BoxElement.Kind.allCases {
            let ours = got.elements.filter { $0.kind == kind }, theirs = want.elements.filter { $0.kind == kind }
            let name = kind.rawValue
            if ours.count != theirs.count { report.differences.append("\(name): \(ours.count) instead of \(theirs.count)") }
            let same = pairs(ours, theirs)
            for (i, j) in same { compare(ours[i], with: theirs[j], &report) }
            for (i, e) in ours.enumerated() where !same.contains(where: { $0.0 == i }) {
                report.differences.append("only here: \(name) \(text(e.center, e.length, e.height, e.thickness))")
            }
            for (j, e) in theirs.enumerated() where !same.contains(where: { $0.1 == j }) {
                report.differences.append("only in the reference: \(name) \(text(e.place, e.length, e.height, e.thickness))")
            }
        }
        return report
    }

    /// Which element of one list is which of the other: the closest ones first. Sizes count too, for shapes inside one another.
    private func pairs(_ ours: [ElementDetector.Element], _ theirs: [Reference.Element]) -> [(Int, Int)] {
        var candidates: [(cost: Double, ours: Int, theirs: Int)] = []
        for (i, a) in ours.enumerated() {
            for (j, b) in theirs.enumerated() {
                let place = (a.center - b.place).length
                let size = abs(a.length - b.length) + abs(a.height - b.height) + abs(a.thickness - b.thickness)
                if place <= 0.5 && size.isFinite { candidates.append((place + size, i, j)) }
            }
        }
        var out: [(Int, Int)] = []
        for c in candidates.sorted(by: { $0.cost < $1.cost }) where !out.contains(where: { $0.0 == c.ours || $0.1 == c.theirs }) {
            out.append((c.ours, c.theirs))
        }
        return out
    }

    private func compare(_ got: ElementDetector.Element, with want: Reference.Element, _ report: inout Report) {
        let name = "\(got.kind.rawValue) \(text(want.place, want.length, want.height, want.thickness)):"
        // A nearly square shape may come out turned by 90 degrees with its sides exchanged: that is the same box.
        let isTurned = abs(got.xAxis.dot(want.axis)) < 0.7
        if isTurned && got.kind != .column && got.kind != .object { report.differences.append("\(name) runs the other way") }
        let length = isTurned ? got.thickness : got.length, thickness = isTurned ? got.length : got.thickness

        let place = (got.center - want.place).length
        report.place = max(report.place, place)
        if !(place <= DetectionParityTests.place) {
            report.differences.append(name + String(format: " %.1f mm away", place * 1000))
        }
        for (what, a, b) in [("length", length, want.length), ("height", got.height, want.height),
                             ("thickness", thickness, want.thickness)] {
            report.size = max(report.size, abs(a - b))
            report.check("\(name) \(what)", a, b, within: DetectionParityTests.size)
        }
        if got.isRound != (want.category == "round") { report.differences.append("\(name) \(got.isRound ? "" : "not ")round") }
        report.check("\(name) faces seen", got.facesSeen.map(Double.init), want.sidesSeen.map(Double.init), within: 0)
        report.check("\(name) share seen", got.seenShare, want.seenShare, within: DetectionParityTests.share)

        let ours = got.remarks.map(named)
        if ours.map(\.name) != want.remarks.map(\.name) {
            report.differences.append("\(name) remarks \(ours.map(\.name)) instead of \(want.remarks.map(\.name))")
            return
        }
        for (a, b) in zip(ours, want.remarks) {
            let tolerance = a.name == "partlyScanned" ? DetectionParityTests.share : DetectionParityTests.heightInRemark
            report.check("\(name) \(a.name)", a.value, b.value, within: tolerance + 1e-9)
        }
    }

    private func named(_ remark: ElementDetector.Remark) -> (name: String, value: Double?) {
        switch remark {
        case .oneSideSeen: return ("oneSideSeen", nil)
        case .wideDrop: return ("wideDrop", nil)
        case .thicknessNotSeen: return ("thicknessNotSeen", nil)
        case .topNotSeen(let height): return ("topNotSeen", height)
        case .heightFromHighestPoint: return ("heightFromHighestPoint", nil)
        case .facesSeen(let count): return ("facesSeen", Double(count))
        case .attachedToWall: return ("attachedToWall", nil)
        case .partlyScanned(let share): return ("partlyScanned", share)
        case .notRecognised: return ("notRecognised", nil)
        case .overheadRun: return ("overheadRun", nil)
        }
    }

    private func text(_ center: Vec3, _ length: Double, _ height: Double, _ thickness: Double) -> String {
        String(format: "%.2f x %.2f x %.2f at %.2f, %.2f, %.2f", length, height, thickness, center.x, center.y, center.z)
    }
}
