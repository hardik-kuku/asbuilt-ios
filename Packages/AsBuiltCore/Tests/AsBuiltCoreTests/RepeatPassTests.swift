import Foundation
import XCTest
@testable import AsBuiltCore

/// Regression cases for repeat scanning: one real beam must not become two,
/// two real beams must stay two, and new areas must not be thrown away.
/// Scenes are synthetic (capture frame, Y up, metres) with +-3 mm noise.
final class RepeatPassTests: XCTestCase {
    private struct RNG {
        var state: UInt64
        mutating func unit() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }
        mutating func noise(_ s: Double = 0.003) -> Double { (unit() * 2 - 1) * s * 1.7 }
    }
    private var rng = RNG(state: 42)

    private let x = Vec3(1, 0, 0), y = Vec3(0, 1, 0), z = Vec3(0, 0, 1)

    private func rect(_ o: Vec3, _ u: Vec3, _ v: Vec3, _ lu: Double, _ lv: Double, step: Double = 0.01) -> [Vec3] {
        var out: [Vec3] = []
        for i in 0...Int(lu / step) {
            for j in 0...Int(lv / step) {
                let p = o + u * (Double(i) * step) + v * (Double(j) * step)
                out.append(Vec3(p.x + rng.noise(), p.y + rng.noise(), p.z + rng.noise()))
            }
        }
        return out
    }

    /// Ceiling at 3 m over x 0...x1, z 0...2.4, plus the wall at x = 0.
    private func room(x0: Double = 0, x1: Double = 3) -> [Vec3] {
        rect(Vec3(x0, 3, 0), x, z, x1 - x0, 2.4) + rect(Vec3(x0, 0, 0), y, z, 3, 2.4)
    }

    /// Beam along Z under the ceiling: bottom and both sides.
    private func beam(_ x0: Double, width w: Double = 0.3, depth d: Double = 0.4, shift s: Vec3 = .zero) -> [Vec3] {
        let b = Vec3(x0, 3 - d, 0) + s
        return rect(b, x, z, w, 2.4) + rect(b, y, z, d, 2.4) + rect(b + Vec3(w, 0, 0), y, z, d, 2.4)
    }

    private func duct(centerX: Double, radius r: Double = 0.15, centerY: Double = 2.5) -> [Vec3] {
        var out: [Vec3] = []
        let around = Int(2 * Double.pi * r / 0.01)
        for k in 0..<around {
            let a = Double(k) * 0.01 / r
            for j in 0...240 {
                out.append(Vec3(centerX + r * cos(a) + rng.noise(), centerY + r * sin(a) + rng.noise(),
                                Double(j) * 0.01 + rng.noise()))
            }
        }
        return out
    }

    private func held(_ r: RepeatPassCheck.Report) -> Int { r.heldRegions.count }

    func testOneBeamScannedTwiceWithLocalShiftIsHeldAsPossibleDuplicate() throws {
        // Beam x 1.95...2.25 lies inside one 0.6 m column of areas (x 1.8...2.4).
        let reference = room() + beam(1.95)
        let repeatPass = room() + beam(1.95, shift: Vec3(0.08, -0.04, 0))
        let r = RepeatPassCheck.compare(pass: repeatPass, reference: reference)
        XCTAssertGreaterThan(r.count(.possibleDuplicate), 0, "double beam must be flagged")
        // Only the beam's areas are held; the agreeing ceiling and wall elsewhere are not.
        for region in r.heldRegions {
            XCTAssertEqual(region.index[0], 3, "held area away from the beam: \(region)")
        }
        XCTAssertGreaterThan(r.count(.consistent), r.heldRegions.count)
        // The recovered offset is the drift, measured across the beam (not along its axis).
        let shift = try XCTUnwrap(r.heldRegions.first { $0.kind == .possibleDuplicate }?.shift)
        XCTAssertEqual(shift.x, -0.08, accuracy: 0.015)
        XCTAssertEqual(shift.y, 0.04, accuracy: 0.015)
        XCTAssertEqual(try XCTUnwrap(r.largestDuplicateShift), 0.089, accuracy: 0.02)
    }

    func testTwoRealBeamsSeenInBothPassesStayConsistent() {
        let scene = room() + beam(0.8) + beam(1.6)
        let again = room() + beam(0.8) + beam(1.6)
        let r = RepeatPassCheck.compare(pass: again, reference: scene)
        XCTAssertEqual(held(r), 0)
        XCTAssertEqual(r.count(.newSurface), 0)
    }

    func testSecondRealBeamFirstSeenInLaterPassIsNewNotDuplicate() {
        let r = RepeatPassCheck.compare(pass: room() + beam(0.6) + beam(1.8), reference: room() + beam(0.6))
        XCTAssertEqual(held(r), 0, "a real second beam 0.9 m away must not be held as a duplicate")
        XCTAssertGreaterThan(r.count(.newSurface), 0)
    }

    func testHiddenRealBeamTenCentimetresBesideAnotherStaysNew() {
        // Beam B is 10 cm beside beam A and was hidden in the first pass. Only one of its
        // faces has a parallel partner, so it is new geometry: two real beams stay two.
        let r = RepeatPassCheck.compare(pass: room() + beam(1.0) + beam(1.4), reference: room() + beam(1.0))
        XCTAssertEqual(held(r), 0)
        XCTAssertGreaterThan(r.count(.newSurface), 0)
    }

    func testSidewaysDriftWithOverlappingBottomIsStillFlagged() throws {
        // A purely horizontal 8 cm drift: the bottom faces still overlap, the sides do not.
        let r = RepeatPassCheck.compare(pass: room() + beam(1.95, shift: Vec3(0.08, 0, 0)),
                                        reference: room() + beam(1.95))
        XCTAssertGreaterThan(r.count(.possibleDuplicate), 0)
        XCTAssertEqual(try XCTUnwrap(r.largestDuplicateShift), 0.08, accuracy: 0.015)
    }

    func testSameSceneFromAnotherAngleIsConsistent() {
        let r = RepeatPassCheck.compare(pass: room() + beam(1.5), reference: room() + beam(1.5))
        XCTAssertEqual(held(r), 0)
        XCTAssertEqual(r.count(.newSurface), 0)
        XCTAssertGreaterThan(r.count(.consistent), 10)
    }

    func testNewRoomExtensionIsKeptAsNewSurface() {
        let reference = room(x0: 0, x1: 3)
        let extended = rect(Vec3(2.4, 3, 0), x, z, 3.6, 2.4) + rect(Vec3(6, 0, 0), y, z, 3, 2.4)
        let r = RepeatPassCheck.compare(pass: extended, reference: reference)
        XCTAssertEqual(held(r), 0)
        XCTAssertGreaterThan(r.count(.consistent), 0, "the shared ceiling strip anchors the pass")
        XCTAssertGreaterThan(r.count(.newSurface), r.count(.consistent))
    }

    func testColumnSeenFromOppositeSidesIsNewSurfaceNotDuplicate() {
        func face(_ o: Vec3, _ u: Vec3) -> [Vec3] { rect(o, u, y, 0.4, 3) }
        let front = face(Vec3(1.3, 0, 1.0), x), left = face(Vec3(1.3, 0, 1.0), z)
        let back = face(Vec3(1.3, 0, 1.4), x), right = face(Vec3(1.7, 0, 1.0), z)
        let r = RepeatPassCheck.compare(pass: room() + back + right, reference: room() + front + left)
        XCTAssertEqual(held(r), 0)
        XCTAssertGreaterThan(r.count(.newSurface), 0)
    }

    func testDuctFirstSeenBesideBeamIsNotADuplicate() {
        let r = RepeatPassCheck.compare(pass: room() + beam(0.6) + duct(centerX: 1.15), reference: room() + beam(0.6))
        XCTAssertEqual(held(r), 0)
    }

    func testTooFewSamplesAreNotJudged() {
        let r = RepeatPassCheck.compare(pass: [Vec3(0, 0, 0), Vec3(0.01, 0, 0)], reference: room())
        XCTAssertTrue(r.regions.isEmpty)
    }

    /// Held areas are partitioned out of the fused grid, never dropped: accepted + held = whole pass.
    func testHeldAreasArePartitionedNotDropped() {
        let reference = room() + beam(1.5)
        let repeatPoints = room() + beam(1.5, shift: Vec3(0.08, -0.04, 0))
        let report = RepeatPassCheck.compare(pass: repeatPoints, reference: reference)
        let isHeld = report.heldTest()

        let pass = VoxelGrid(voxelSize: 0.01)
        for p in repeatPoints {
            for _ in 0..<2 { pass.add(Float(p.x), Float(p.y), Float(p.z), 200, 200, 200) }
        }
        let fused = VoxelGrid(voxelSize: 0.01)
        fused.merge(pass, where: { !isHeld($0) })
        let heldCloud = pass.pointCloud(minObservations: 2, where: isHeld)
        let accepted = pass.pointCloud(minObservations: 2, where: { !isHeld($0) })
        XCTAssertGreaterThan(heldCloud.count, 0)
        XCTAssertEqual(accepted.count + heldCloud.count, pass.pointCloud(minObservations: 2).count)
        XCTAssertEqual(fused.count, accepted.count)
    }

    func testThinnedCentroidsRespectBox() {
        let g = VoxelGrid(voxelSize: 0.01)
        for p in rect(Vec3(0, 0, 0), x, z, 1, 1) {
            for _ in 0..<2 { g.add(Float(p.x), Float(p.y), Float(p.z), 1, 1, 1) }
        }
        let all = g.thinnedCentroids(spacing: 0.05)
        let half = g.thinnedCentroids(spacing: 0.05, within: (min: Vec3(-1, -1, -1), max: Vec3(0.5, 1, 2)))
        XCTAssertGreaterThan(all.count, 300)
        XCTAssertLessThan(half.count, all.count)
        XCTAssertTrue(half.allSatisfy { $0.x <= 0.5 })
    }
}
