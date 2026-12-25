import Foundation
import XCTest
@testable import AsBuiltCore

/// Repeat scanning on simulated walks with known truth: one real beam must stay one beam, two real beams must stay
/// two, and what does not fit must be held, not merged. A simulation proves nothing about a real phone.
///
/// Run in release mode, a debug build is far too slow: swift test -c release -Xswiftc -enable-testing
/// ASBUILT_WIDE=1 runs every case. ASBUILT_CASES="corridor|4-minute" picks cases by name; ASBUILT_SEEDS, ASBUILT_NOISE
/// and ASBUILT_RANGE change the conditions.
final class PassAlignmentTests: XCTestCase {
    private func simulate(_ cases: [SimCase], searchesWidely: Bool = true) -> [SimScore] {
        let scores = parallelMap(cases.count) { SimRun.score(cases[$0], searchesWidely: searchesWidely) }
        for s in scores { print(s) }
        return scores
    }

    /// Nothing drawn twice, before and after the proposed corrections, and nothing good held back.
    private func assertClean(_ s: SimScore, _ line: UInt = #line) {
        XCTAssertLessThan(s.doubled, 0.25, "drawn twice: \(s)", line: line)
        XCTAssertLessThan(s.alignedDoubled, 1, "drawn twice after the corrections: \(s)", line: line)
        XCTAssertLessThan(s.goodHeld, 2, "held without a reason: \(s)", line: line)
        XCTAssertLessThan(s.worstCorrection, 0.045, "wrong correction: \(s)", line: line)
    }

    func testOneBeamScannedTwiceStaysOneBeam() {
        let s = simulate([.oneBeam(0), .oneBeam(8), .oneBeam(30)])
        s.forEach { assertClean($0) }
        XCTAssertGreaterThan(s[0].watchedInModel, 0.9 * s[0].watched, "a good second pass is used")
        for shifted in s[1...] {
            XCTAssertLessThan(shifted.watchedInModel, 0.05 * shifted.watched, "the shifted beam is kept apart")
            XCTAssertGreaterThan(shifted.count(.shifted), 4, "and a correction is offered: \(shifted)")
        }
    }

    func testTwoRealBeamsStayTwo() {
        let s = simulate([.twoBeams(0), .twoBeams(25)])
        s.forEach { assertClean($0) }
        XCTAssertGreaterThan(s[0].watchedInModel, 0.9 * s[0].watched, "the second beam is new, not a double")
        XCTAssertLessThan(s[1].watchedInModel, 0.05 * s[1].watched, "a shifted pass is kept apart")
    }

    func testHiddenSidesAndCloseNeighboursAreKept() {
        let s = simulate([.column(0), .twoColumns(0), .beamAndDuct(0), .hiddenColumn(0)])
        for score in s {
            assertClean(score)
            XCTAssertGreaterThan(score.watchedInModel, 0.9 * score.watched, "newly seen surface is kept: \(score)")
        }
    }

    func testAdjacentRoomsShareOneWall() {
        let s = simulate([.twoRooms(0), .separateZone()])
        for score in s {
            assertClean(score)
            XCTAssertGreaterThan(score.watchedInModel, 0.9 * score.watched, "the new room is added: \(score)")
        }
    }

    func testCorridorsNeverGetAWrongCorrection() {
        let s = simulate([.repeatingCorridor(0), .repeatingCorridor(45), .plainCorridor(25)])
        XCTAssertLessThan(s[0].doubled, 0.6)
        for score in s {
            XCTAssertLessThan(score.doubledFar, 0.25, "drawn twice: \(score)")
            XCTAssertLessThan(score.worstCorrection, 0.045, "half a repeat length off fits nearly as well: \(score)")
        }
    }

    func testDriftAndLostTrackingAreHeld() {
        let s = simulate([.trackingLost(30), .officeLoop(16), .growingDrift()])
        s[0...1].forEach { assertClean($0) }
        XCTAssertGreaterThan(s[0].merged, 100, "what came before the break is used")
        XCTAssertGreaterThan(s[1].held, 10, "the end of the loop does not meet its start")
        // Growing drift passes through the 3 to 4 cm that cannot be told from noise. What was recorded at that moment
        // may be merged (0 to 1.7 m² of 300 m² in the reference, by chance), but nothing that is farther off.
        XCTAssertLessThan(s[2].doubled, 2, "drawn twice: \(s[2])")
        XCTAssertLessThan(s[2].doubledFar, 0.05, "drawn twice: \(s[2])")
        XCTAssertLessThan(s[2].alignedDoubledFar, 0.05, "drawn twice after the corrections: \(s[2])")
        XCTAssertLessThan(s[2].goodHeld, 2, "held without a reason: \(s[2])")
        XCTAssertGreaterThan(s[2].count(.shifted), 3)
    }

    func testCurvedAndAngledSurfaces() {
        simulate([.curved(25), .angled(25)]).forEach { assertClean($0) }
    }

    func testMovedThingsAreNotDrift() {
        let s = simulate([.movedBox(80), .person(), .movedBox(80, drift: 25)])
        for score in s[0...1] {
            assertClean(score)
            XCTAssertEqual(score.count(.shifted), 0, "a moved thing is not a shifted pass: \(score)")
        }
        assertClean(s[2])
        XCTAssertGreaterThan(s[2].count(.shifted), 4)
    }

    /// Without the wide search no correction is found for a large shift, but the pass must still not be merged.
    func testShiftedPassIsHeldEvenWhenNoCorrectionIsFound() {
        let s = simulate([.oneBeam(30)], searchesWidely: false)[0]
        XCTAssertLessThan(s.doubled, 0.25, "\(s)")
        XCTAssertLessThan(s.watchedInModel, 0.05 * s.watched)
    }

    /// The recorded points: nothing lost, nothing moved without permission, and aligned when the user accepts.
    func testHeldPartsKeepEveryPointAndAlignOnRequest() throws {
        var kept = SimRun.Kept()
        let score = SimRun.score(.oneBeam(25), kept: &kept, keepsClouds: true)
        assertClean(score)
        let first = PassPartition(kept.results[0], points: kept.clouds[0], voxelSize: 0.01)
        XCTAssertTrue(first.parts.isEmpty)
        XCTAssertTrue(first.review.isEmpty)

        let second = PassPartition(kept.results[1], points: kept.clouds[1], voxelSize: 0.01)
        let recorded = kept.clouds[1].reduce(0) { sum, c in sum + c.counts.filter { $0 >= 2 }.count }
        let inPieces = second.accepted.pointCloud(minObservations: 1).count + second.review.count
        XCTAssertGreaterThanOrEqual(inPieces, recorded * 9 / 10)
        let whole = try XCTUnwrap(second.parts.max { $0.pointCount < $1.pointCount })
        XCTAssertEqual(whole.kind, .shifted)
        XCTAssertEqual(try XCTUnwrap(whole.shift), 0.25, accuracy: 0.05)
        XCTAssertEqual(second.parts.reduce(0) { $0 + $1.pointCount }, second.review.count)

        var alignment = kept.results[1].alignment
        alignment.parts = second.parts
        XCTAssertFalse(alignment.isFullyAccepted)
        XCTAssertTrue(alignment.message.contains("shifted"), alignment.message)
        let saved = try JSONDecoder().decode(PassAlignment.self, from: JSONEncoder().encode(alignment))
        XCTAssertEqual(saved.parts.map(\.id), alignment.parts.map(\.id))
        XCTAssertEqual(saved.pieces.count, alignment.pieces.count)

        let original = first.accepted.pointCloud(minObservations: 2)
        func model(_ decision: HeldAreaLedger.Decision?) -> PointCloud {
            var ledger = HeldAreaLedger()
            if let decision { ledger.decide(pass: 2, region: [whole.id], decision) }
            return ReviewedModel.cloud(original: original, held: [(saved, second.review)], ledger: ledger, voxelSize: 0.01)
        }
        /// Points beside the true beam (x 2.35...2.65), 10 to 30 cm out: there is only air.
        func strayBeam(_ c: PointCloud) -> Int {
            let left = Bounds([Vec3(2.05, 2.55, 1), Vec3(2.25, 2.85, 5)])
            let right = Bounds([Vec3(2.75, 2.55, 1), Vec3(2.95, 2.85, 5)])
            return (0..<c.count).filter { left.contains(c.point($0)) || right.contains(c.point($0)) }.count
        }
        XCTAssertEqual(model(nil).positions, original.positions, "undecided parts stay out")
        XCTAssertEqual(model(.keepOut).positions, original.positions)
        XCTAssertLessThan(strayBeam(original), 200)
        XCTAssertGreaterThan(strayBeam(model(.addToModel)), 3000, "added as recorded: the beam is there twice")
        let aligned = model(.alignAndAdd)
        XCTAssertLessThan(strayBeam(aligned), 600, "aligned: one beam")
        XCTAssertEqual(Array(aligned.positions.prefix(original.positions.count)), original.positions, "earlier points stay")
    }

    /// Every case of the PC simulator, for comparing the two versions by hand.
    func testEverything() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["ASBUILT_WIDE"] != nil else { throw XCTSkip("set ASBUILT_WIDE=1") }
        let seeds = environment["ASBUILT_SEEDS"].flatMap { Int($0) } ?? 1
        let noise = environment["ASBUILT_NOISE"].flatMap { Double($0) } ?? 1
        let range = environment["ASBUILT_RANGE"].flatMap { Double($0) } ?? 3
        let names = environment["ASBUILT_CASES"]?.split(separator: "|") ?? []
        let cases = SimCase.everything().filter { c in names.isEmpty || names.contains { c.name.contains($0) } }
        let scores = parallelMap(cases.count * seeds) {
            SimRun.score(cases[$0 % cases.count], range: range, noise: noise, seed: $0 / cases.count)
        }
        for s in scores { print(s) }
        let flagged = scores.filter(\.isFlagged).count
        print("flagged \(flagged) of \(scores.count), worst correction \(scores.map(\.worstCorrection).max() ?? 0) m")
        XCTAssertLessThan(flagged, scores.count / 5)
    }
}
