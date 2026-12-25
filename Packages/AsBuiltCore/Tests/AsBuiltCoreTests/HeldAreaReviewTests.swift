import Foundation
import XCTest
@testable import AsBuiltCore

final class HeldAreaReviewTests: XCTestCase {
    private let beamArea = [3, 4, 1]

    func testAreasStayHeldUntilDecided() {
        let ledger = HeldAreaLedger()
        XCTAssertNil(ledger.decision(pass: 2, region: beamArea))
        XCTAssertTrue(ledger.addedAreas().isEmpty)
    }

    func testDecisionUndoAndRedecisionKeepFullHistory() {
        var ledger = HeldAreaLedger()
        ledger.decide(pass: 2, region: beamArea, .addToModel)
        XCTAssertEqual(ledger.decision(pass: 2, region: beamArea), .addToModel)
        ledger.decide(pass: 2, region: beamArea, .keepOut)
        XCTAssertEqual(ledger.decision(pass: 2, region: beamArea), .keepOut)
        XCTAssertTrue(ledger.undo(pass: 2, region: beamArea))
        XCTAssertEqual(ledger.decision(pass: 2, region: beamArea), .addToModel, "undo returns to the previous decision")
        XCTAssertTrue(ledger.undo(pass: 2, region: beamArea))
        XCTAssertNil(ledger.decision(pass: 2, region: beamArea), "fully undone area is held again")
        XCTAssertFalse(ledger.undo(pass: 2, region: beamArea))
        XCTAssertEqual(ledger.history.count, 4, "every decision and undo is recorded")
        // Other passes and areas are independent.
        XCTAssertNil(ledger.decision(pass: 3, region: beamArea))
    }

    func testLedgerRoundTripsThroughJSON() throws {
        var ledger = HeldAreaLedger()
        ledger.decide(pass: 2, region: beamArea, .keepOut, note: "same beam, 8 cm drift", date: Date(timeIntervalSince1970: 0))
        let data = try JSONEncoder().encode(ledger)
        XCTAssertEqual(try JSONDecoder().decode(HeldAreaLedger.self, from: data), ledger)
    }

    func testReviewedCloudAddsOnlyAcceptedAreasAndLeavesOriginalUntouched() {
        var original = PointCloud()
        original.append(Vec3(0.1, 0.1, 0.1), r: 1, g: 1, b: 1)
        var held = PointCloud()
        held.append(Vec3(2.0, 2.7, 0.7), r: 9, g: 9, b: 9) // area [3, 4, 1] at 0.6 m
        held.append(Vec3(0.1, 2.7, 0.7), r: 8, g: 8, b: 8) // area [0, 4, 1]

        var ledger = HeldAreaLedger()
        let none = HeldAreaMerge.reviewedCloud(original: original, held: [2: held], regionSize: 0.6, ledger: ledger)
        XCTAssertEqual(none.count, 1)

        ledger.decide(pass: 2, region: beamArea, .addToModel)
        ledger.decide(pass: 2, region: [0, 4, 1], .keepOut)
        let reviewed = HeldAreaMerge.reviewedCloud(original: original, held: [2: held], regionSize: 0.6, ledger: ledger)
        XCTAssertEqual(reviewed.count, 2)
        XCTAssertEqual(reviewed.point(1).x, 2.0, accuracy: 1e-6)
        XCTAssertEqual(reviewed.colors[3], 9)
        XCTAssertEqual(original.count, 1)

        ledger.undo(pass: 2, region: beamArea)
        XCTAssertEqual(HeldAreaMerge.reviewedCloud(original: original, held: [2: held], regionSize: 0.6, ledger: ledger).count, 1)
    }

    func testRepeatReportRoundTripsAndKeepsHeldTest() throws {
        let region = RepeatPassCheck.Region(index: beamArea, center: Vec3(2.1, 2.7, 0.9), samples: 120,
                                            matchedFraction: 0.25, kind: .possibleDuplicate, shift: Vec3(-0.08, 0.04, 0))
        let report = RepeatPassCheck.Report(regionSize: 0.6, regions: [region])
        let back = try JSONDecoder().decode(RepeatPassCheck.Report.self, from: JSONEncoder().encode(report))
        XCTAssertEqual(back.regions, report.regions)
        XCTAssertTrue(back.heldTest()(Vec3(2.0, 2.7, 0.7)))
        XCTAssertFalse(back.heldTest()(Vec3(0.1, 0.1, 0.1)))
    }

    func testPointsOfOneArea() {
        var cloud = PointCloud()
        cloud.append(Vec3(2.0, 2.7, 0.7), r: 0, g: 0, b: 0)
        cloud.append(Vec3(5.0, 2.7, 0.7), r: 0, g: 0, b: 0)
        XCTAssertEqual(HeldAreaMerge.points(of: cloud, region: beamArea, regionSize: 0.6).count, 1)
    }
}
