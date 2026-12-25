import XCTest
@testable import AsBuiltCore

final class GeometryTests: XCTestCase {
    func testEigenOfKnownMatrix() {
        let r = symmetricEigen3([[2, 1, 0], [1, 2, 0], [0, 0, 5]])
        XCTAssertEqual(r.values[0], 1, accuracy: 1e-12)
        XCTAssertEqual(r.values[1], 3, accuracy: 1e-12)
        XCTAssertEqual(r.values[2], 5, accuracy: 1e-12)
        let v = r.vectors[0] // (1, -1, 0)/sqrt(2) up to sign
        XCTAssertEqual(abs(v.x), 1 / 2.0.squareRoot(), accuracy: 1e-9)
        XCTAssertEqual(v.x * v.y, -0.5, accuracy: 1e-9)
        XCTAssertEqual(v.z, 0, accuracy: 1e-12)
    }

    func testAxisConversionRoundTrip() {
        let p = Vec3(1.5, 2.0, -3.25)
        XCTAssertEqual(p.zUp, Vec3(1.5, 3.25, 2.0))
        XCTAssertEqual(p.zUp.yUp, p)
    }

    func testPlaneFitIgnoresOutliers() throws {
        var pts: [Vec3] = []
        for i in -10...10 {
            for j in -10...10 {
                pts.append(Vec3(Double(i) * 0.01, Double(j) * 0.01, 1.25))
            }
        }
        pts.append(Vec3(0, 0, 1.40)) // stray point 15 cm off the wall
        let plane = try XCTUnwrap(PlaneFitter.robustFit(pts))
        XCTAssertEqual(abs(plane.normal.z), 1, accuracy: 1e-9)
        XCTAssertEqual(plane.centroid.z, 1.25, accuracy: 1e-9)
        XCTAssertEqual(plane.count, 441)
    }
}

final class MeasurementTests: XCTestCase {
    /// Two walls `gap` metres apart (wall B optionally rotated) with +-1 mm noise.
    private func twoWalls(gap: Double, tiltDeg: Double = 0) -> PointCloud {
        var pc = PointCloud()
        let t = tiltDeg * Double.pi / 180
        var k = 0
        for iy in -10...10 {
            for iz in -10...10 {
                let y = Double(iy) * 0.01, z = Double(iz) * 0.01
                let noise = Double((k % 5) - 2) * 0.0005
                k += 1
                pc.append(Vec3(noise, y, z), r: 255, g: 255, b: 255)
                pc.append(Vec3(gap + y * sin(t) + noise, y * cos(t), z), r: 255, g: 255, b: 255)
            }
        }
        return pc
    }

    func testPlaneToPlaneMatchesLaserMeter() {
        let cloud = twoWalls(gap: 3.2)
        let a = Measurer.pick(at: Vec3(0, 0, 0), in: cloud, radius: 0.075)
        let b = Measurer.pick(at: Vec3(3.2, 0, 0), in: cloud, radius: 0.075)
        XCTAssertTrue(Measurer.isUsable(a.plane))
        XCTAssertTrue(Measurer.isUsable(b.plane))
        let d = Measurer.distance(a, b)
        XCTAssertEqual(d.method, .planeToPlane)
        XCTAssertEqual(d.value, 3.2, accuracy: 0.0005)
    }

    func testNonParallelFallsBackToPointToPoint() {
        let cloud = twoWalls(gap: 3.0, tiltDeg: 30)
        let a = Measurer.pick(at: Vec3(0, 0, 0), in: cloud, radius: 0.075)
        let b = Measurer.pick(at: Vec3(3.0, 0, 0), in: cloud, radius: 0.075)
        let d = Measurer.distance(a, b)
        XCTAssertEqual(d.method, .pointToPoint)
        XCTAssertEqual(d.value, 3.0, accuracy: 1e-9)
    }

    func testForcedPointToPoint() {
        let cloud = twoWalls(gap: 3.2)
        let a = Measurer.pick(at: Vec3(0, 0, 0), in: cloud, radius: 0.075)
        let b = Measurer.pick(at: Vec3(3.2, 0, 0), in: cloud, radius: 0.075)
        XCTAssertEqual(Measurer.distance(a, b, allowPlanes: false).method, .pointToPoint)
    }

    func testRemeasureOnAnotherPass() throws {
        let pass = twoWalls(gap: 3.203)
        let v = try XCTUnwrap(Measurer.remeasure(Vec3(0, 0, 0), Vec3(3.2, 0, 0), in: pass,
                                                 method: .planeToPlane, radius: 0.075))
        XCTAssertEqual(v, 3.203, accuracy: 0.0006)
    }

    func testRayPicksFirstSurface() throws {
        var pc = PointCloud()
        for ix in -50...50 {
            for iy in -50...50 {
                pc.append(Vec3(Double(ix) * 0.01, Double(iy) * 0.01, -2.0), r: 1, g: 2, b: 3)
                pc.append(Vec3(Double(ix) * 0.01, Double(iy) * 0.01, -4.0), r: 1, g: 2, b: 3)
            }
        }
        let p = try XCTUnwrap(PointPicker.pick(in: pc, origin: .zero, direction: Vec3(0, 0, -1)))
        XCTAssertEqual(p.z, -2.0, accuracy: 0.001)
        XCTAssertEqual(p.x, 0, accuracy: 0.02)
        XCTAssertEqual(p.y, 0, accuracy: 0.02)
    }
}

final class AccuracyTests: XCTestCase {
    func testCleanChecksAreNotHeld() throws {
        let pairs = [2.0, 3.0, 4.0].map { CheckPair(name: "span", reference: $0, scan: $0 + 0.01, passValues: [$0 + 0.008, $0 + 0.012]) }
        let r = try XCTUnwrap(AccuracyAnalyzer.analyze(pairs, applyScale: false, referenceAccuracy: 0.0015))
        XCTAssertFalse(r.isHeld)
        XCTAssertNil(r.holds)
    }

    func testUnitMistakeIsHeldNotConverted() throws {
        var pairs = [2.0, 3.0, 4.0].map { CheckPair(name: "span", reference: $0, scan: $0 + 0.01) }
        pairs.append(CheckPair(name: "Door D01", reference: 0.0009, scan: 0.9))
        let r = try XCTUnwrap(AccuracyAnalyzer.analyze(pairs, applyScale: false, referenceAccuracy: 0.0015))
        XCTAssertTrue(r.isHeld)
        let reason = try XCTUnwrap(r.holds?.first)
        XCTAssertTrue(reason.hasPrefix("Door D01"))
        XCTAssertTrue(reason.contains("unit mistake (mm vs m)"))
        XCTAssertEqual(r.count, 4, "the check stays in the record; nothing is dropped or converted")
    }

    func testGrossDisagreementIsHeld() throws {
        let r = try XCTUnwrap(AccuracyAnalyzer.analyze([CheckPair(name: "Mark pair", reference: 1.0, scan: 1.3)],
                                                       applyScale: false, referenceAccuracy: 0.0015))
        XCTAssertTrue(r.isHeld)
        XCTAssertTrue(r.holds?.first?.contains("+30 %") == true)
    }

    func testPassDisagreementIsHeldNotAveraged() throws {
        let agree = CheckPair(name: "Room width", reference: 4.2, scan: 4.205, passValues: [4.203, 4.207])
        let disagree = CheckPair(name: "Corridor", reference: 8.0, scan: 8.0, passValues: [7.992, 8.009])
        let ok = try XCTUnwrap(AccuracyAnalyzer.analyze([agree], applyScale: false, referenceAccuracy: 0.0015))
        XCTAssertFalse(ok.isHeld)
        let held = try XCTUnwrap(AccuracyAnalyzer.analyze([agree, disagree], applyScale: false, referenceAccuracy: 0.0015))
        XCTAssertEqual(held.holds?.count, 1)
        XCTAssertTrue(held.holds?.first?.contains("Corridor: passes disagree by 17.0 mm (limit 10.0 mm)") == true)
        let strict = try XCTUnwrap(AccuracyAnalyzer.analyze([agree], applyScale: false, referenceAccuracy: 0.0015, repeatLimit: 0.003))
        XCTAssertTrue(strict.isHeld, "4 mm spread exceeds a 3 mm repeat limit")
    }

    func testCheckupSavedBeforeHoldsStillDecodes() throws {
        let r = try XCTUnwrap(AccuracyAnalyzer.analyze([CheckPair(name: "a", reference: 3, scan: 3.01)],
                                                       applyScale: false, referenceAccuracy: 0.0015))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(r)) as? [String: Any])
        json.removeValue(forKey: "holds")
        let old = try JSONDecoder().decode(AccuracyResult.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertFalse(old.isHeld)
    }

    func testLOABands() {
        XCTAssertEqual(LOAClass.classify(u95: 0.0009), .loa50)
        XCTAssertEqual(LOAClass.classify(u95: 0.003), .loa40)
        XCTAssertEqual(LOAClass.classify(u95: 0.010), .loa30)
        XCTAssertEqual(LOAClass.classify(u95: 0.030), .loa20)
        XCTAssertEqual(LOAClass.classify(u95: 0.080), .loa10)
    }

    func testRandomErrorGivesLOA20() throws {
        let scans = [3.01, 2.99, 3.01, 2.99, 3.00]
        let pairs = scans.enumerated().map { CheckPair(name: "check \($0.offset)", reference: 3.0, scan: $0.element) }
        let r = try XCTUnwrap(AccuracyAnalyzer.analyze(pairs, applyScale: false, referenceAccuracy: 0.0015))
        XCTAssertEqual(r.count, 5)
        XCTAssertEqual(r.bias, 0, accuracy: 1e-12)
        XCTAssertEqual(r.rmsRaw, (0.0004 / 5).squareRoot(), accuracy: 1e-12)
        XCTAssertEqual(r.u95, 2 * (0.0004 / 5).squareRoot(), accuracy: 1e-12)
        XCTAssertEqual(r.maxAbsRaw, 0.01, accuracy: 1e-12)
        XCTAssertEqual(r.loa, .loa20)
    }

    func testScaleErrorIsFoundAndCorrected() throws {
        let refs = [2.0, 3.0, 4.0, 5.0, 2.5]
        let pairs = refs.map { CheckPair(name: "ref", reference: $0, scan: $0 * 1.01) }

        let raw = try XCTUnwrap(AccuracyAnalyzer.analyze(pairs, applyScale: false, referenceAccuracy: 0.0015))
        XCTAssertEqual(raw.loa, .loa10)
        XCTAssertEqual(raw.scaleFactor ?? 0, 1 / 1.01, accuracy: 1e-12)
        XCTAssertFalse(raw.warnings.isEmpty)

        let fixed = try XCTUnwrap(AccuracyAnalyzer.analyze(pairs, applyScale: true, referenceAccuracy: 0.0015))
        XCTAssertTrue(fixed.scaleApplied)
        XCTAssertEqual(fixed.rmsLeaveOneOut ?? 1, 0, accuracy: 1e-9)
        XCTAssertEqual(fixed.u95, 0.0015, accuracy: 1e-12) // limited by the meter itself
        XCTAssertEqual(fixed.loa, .loa40)
        // The files are not corrected, so what is reported stays the raw error.
        XCTAssertEqual(fixed.reportedGrade, .loa10)
        XCTAssertEqual(try XCTUnwrap(fixed.reportedError), 2 * fixed.rmsRaw, accuracy: 1e-12)
    }

    func testNothingIsReportedOnHoldOrBelowThreeDistances() throws {
        func result(_ scans: [Double]) throws -> AccuracyResult {
            let pairs = scans.enumerated().map { CheckPair(name: "check", reference: Double($0.offset + 1), scan: $0.element) }
            return try XCTUnwrap(AccuracyAnalyzer.analyze(pairs, applyScale: false, referenceAccuracy: 0.0015))
        }
        let held = try result([1, 2, 4]), two = try result([1, 2]), three = try result([1, 2, 3])
        XCTAssertTrue(held.isHeld)
        XCTAssertNil(held.reportedError)
        XCTAssertNil(held.reportedGrade)
        XCTAssertNil(two.reportedGrade)
        XCTAssertEqual(three.reportedGrade, .loa40)
        XCTAssertNil(AccuracyAnalyzer.analyze([CheckPair(name: "x", reference: .infinity, scan: 1)], applyScale: false, referenceAccuracy: 0.0015))
    }

    func testRepeatabilityFromPasses() throws {
        let p = CheckPair(name: "length", reference: 3.0, scan: 3.0007, passValues: [3.000, 3.004, 2.998])
        let r = try XCTUnwrap(AccuracyAnalyzer.analyze([p], applyScale: true, referenceAccuracy: 0.0015))
        XCTAssertEqual(r.repeatability ?? 0, 0.0030551, accuracy: 1e-6)
        XCTAssertNil(r.scaleFactor)
        XCTAssertFalse(r.scaleApplied)
    }

    func testNoValidPairsGivesNil() {
        XCTAssertNil(AccuracyAnalyzer.analyze([], applyScale: false, referenceAccuracy: 0.0015))
    }
}

final class VoxelGridTests: XCTestCase {
    func testRepeatedSurfaceOverlapDetectsShiftedPass() throws {
        let reference = VoxelGrid(voxelSize: 0.01)
        let close = VoxelGrid(voxelSize: 0.01)
        let shifted = VoxelGrid(voxelSize: 0.01)
        for y in 0..<20 {
            for z in 0..<20 {
                for _ in 0..<2 {
                    let a = Float(y) * 0.02, b = Float(z) * 0.02
                    reference.add(0, a, b, 100, 100, 100)
                    close.add(0.012, a, b, 100, 100, 100)
                    shifted.add(0.15, a, b, 100, 100, 100)
                }
            }
        }
        XCTAssertGreaterThan(try XCTUnwrap(close.repeatOverlap(with: reference)), 0.95)
        XCTAssertEqual(try XCTUnwrap(shifted.repeatOverlap(with: reference)), 0)
        XCTAssertNil(reference.repeatOverlap(with: VoxelGrid(voxelSize: 0.01)))
    }
    func testAveragingAndNoiseFilter() {
        let g = VoxelGrid(voxelSize: 0.01)
        for k in 0..<4 {
            g.add(0.0012 + Float(k) * 0.001, 0.005, 0.005, 100, 100, 100)
        }
        g.add(0.5, 0.5, 0.5, 0, 0, 0) // a single stray point
        XCTAssertEqual(g.count, 2)
        let clean = g.pointCloud(minObservations: 2)
        XCTAssertEqual(clean.count, 1)
        XCTAssertEqual(Double(clean.positions[0]), 0.0027, accuracy: 1e-6)
    }

    func testMergingPassesAddsObservations() {
        let a = VoxelGrid(voxelSize: 0.01)
        let b = VoxelGrid(voxelSize: 0.01)
        a.add(0.001, 0.001, 0.001, 10, 10, 10)
        b.add(0.003, 0.001, 0.001, 30, 30, 30)
        XCTAssertEqual(a.pointCloud(minObservations: 2).count, 0)
        a.merge(b)
        let pc = a.pointCloud(minObservations: 2)
        XCTAssertEqual(pc.count, 1)
        XCTAssertEqual(Double(pc.positions[0]), 0.002, accuracy: 1e-6)
        XCTAssertEqual(pc.colors[0], 20)
    }

    func testIgnoresInvalidPoints() {
        let g = VoxelGrid(voxelSize: 0.01)
        g.add(Float.nan, 0, 0, 0, 0, 0)
        g.add(Float.infinity, 0, 0, 0, 0, 0)
        XCTAssertEqual(g.count, 0)
    }
}
