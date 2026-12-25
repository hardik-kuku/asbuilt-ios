import Foundation
import XCTest
@testable import AsBuiltCore

final class SurfaceCoverageTests: XCTestCase {
    /// A 1 m x 1 m wall patch at z = -2 (in front of a camera at the origin looking down -Z).
    private func wall(x0: Double = -0.5, z: Double = -2) -> [Vec3] {
        var out: [Vec3] = []
        for i in 0..<50 { for j in 0..<50 { out.append(Vec3(x0 + Double(i) * 0.02, 1 + Double(j) * 0.02, z)) } }
        return out
    }

    func testUnobservedSpaceIsUnknownNotMissing() {
        let c = SurfaceCoverage()
        XCTAssertEqual(c.summary().observed, 0)
        XCTAssertNil(c.nextTarget(camera: .zero))
    }

    func testSingleFrameIsWeak() {
        let c = SurfaceCoverage()
        c.addFrame(camera: Vec3(0, 1.5, 0), points: wall())
        let s = c.summary()
        XCTAssertGreaterThan(s.weak, 0)
        XCTAssertEqual(s.good, 0)
        XCTAssertEqual(c.nextTarget(camera: Vec3(0, 1.5, 0))?.reason, .fewObservations)
    }

    func testManyFramesFromOneSpotAreLimitedNotGood() {
        // Standing still and recording longer must not turn coverage green.
        let c = SurfaceCoverage()
        for _ in 0..<30 { c.addFrame(camera: Vec3(0, 1.5, 0), points: wall()) }
        let s = c.summary()
        XCTAssertEqual(s.good, 0, "time or frame count alone must not produce good coverage")
        XCTAssertGreaterThan(s.limited, 0)
        XCTAssertEqual(c.nextTarget(camera: Vec3(0, 1.5, 0))?.reason, .oneDirection)
    }

    func testViewsFromSeveralAnglesBecomeGood() {
        let c = SurfaceCoverage()
        for cam in [Vec3(-1.5, 1.5, 0), Vec3(0, 1.5, 0), Vec3(1.5, 1.5, 0)] {
            for _ in 0..<3 { c.addFrame(camera: cam, points: wall()) }
        }
        let s = c.summary()
        XCTAssertGreaterThan(s.good, s.limited + s.weak)
    }

    func testDistantObservationIsLimitedTooFar() {
        let c = SurfaceCoverage()
        for cam in [Vec3(-2, 1.5, 4), Vec3(2, 1.5, 4)] {
            for _ in 0..<3 { c.addFrame(camera: cam, points: wall()) }
        }
        XCTAssertEqual(c.summary().good, 0)
        XCTAssertEqual(c.nextTarget(camera: Vec3(0, 1.5, 4), maxDistance: 8)?.reason, .tooFar)
    }

    func testIsolatedNoiseIsNotATarget() {
        let c = SurfaceCoverage()
        c.addFrame(camera: .zero, points: [Vec3(0, 0, -1)])
        XCTAssertNil(c.nextTarget(camera: .zero))
    }

    func testInstructionPointsTowardTheTarget() {
        let t = SurfaceCoverage.Target(center: Vec3(-2, 1.5, 0), status: .weak, reason: .fewObservations, clusterSize: 9)
        let cam = Vec3(0, 1.5, 0)
        let fwd = Vec3(0, 0, -1), right = Vec3(1, 0, 0), up = Vec3(0, 1, 0)
        XCTAssertTrue(CoverageGuide.instruction(for: t, camera: cam, forward: fwd, right: right, up: up).contains("left"))
        let ahead = SurfaceCoverage.Target(center: Vec3(0, 1.5, -2), status: .limited, reason: .oneDirection, clusterSize: 9)
        let s = CoverageGuide.instruction(for: ahead, camera: cam, forward: fwd, right: right, up: up)
        XCTAssertTrue(s.contains("ahead") && s.contains("another angle"), s)
        let above = SurfaceCoverage.Target(center: Vec3(0, 4, -0.5), status: .weak, reason: .fewObservations, clusterSize: 9)
        XCTAssertTrue(CoverageGuide.instruction(for: above, camera: cam, forward: fwd, right: right, up: up).contains("above"))
        let behind = SurfaceCoverage.Target(center: Vec3(0, 1.5, 3), status: .weak, reason: .fewObservations, clusterSize: 9)
        XCTAssertTrue(CoverageGuide.instruction(for: behind, camera: cam, forward: fwd, right: right, up: up).contains("behind"))
    }

    func testSnapshotIsBounded() {
        let c = SurfaceCoverage()
        c.addFrame(camera: .zero, points: wall())
        XCTAssertLessThanOrEqual(c.snapshot(limit: 10).count, 11)
        XCTAssertEqual(c.snapshot().count, c.count)
    }
}
