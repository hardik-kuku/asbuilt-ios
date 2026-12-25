import Foundation
import XCTest
@testable import AsBuiltCore

/// The building blocks of the repeat-pass alignment, one by one.
final class RegistrationTests: XCTestCase {
    func testKeyIndexNumbersKeysInOrder() {
        var random = SimRandom(seed: 3)
        var index = KeyIndex()
        var reference: [Int64: Int] = [:]
        for _ in 0..<5000 {
            let key = PointHash.key(Int64(random.uniform() * 40) - 20, Int64(random.uniform() * 40) - 20, 7)
            let expected = reference[key] ?? reference.count
            reference[key] = expected
            XCTAssertEqual(index.insert(key), expected)
        }
        XCTAssertEqual(index.count, reference.count)
        XCTAssertEqual(index.find(PointHash.key(500, 0, 0)), -1)
        for (key, value) in reference { XCTAssertEqual(index.find(key), value) }
    }

    func testPointHashFindsWhatASlowSearchFinds() {
        var random = SimRandom(seed: 4)
        let points = (0..<2000).map { _ in Vec3(random.uniform() * 2 - 1, random.uniform(), random.uniform() * 2 - 1) }
        let hash = PointHash(points, cell: 0.1)
        for q in [Vec3(0, 0.5, 0), Vec3(-0.95, 0, 0.95), Vec3(3, 3, 3)] {
            let slow = points.indices.filter { (points[$0] - q).length <= 0.17 }
            XCTAssertEqual(hash.indices(near: q, within: 0.17).sorted(), slow)
            XCTAssertEqual(hash.nearest(to: q, within: 0.17), slow.min { (points[$0] - q).length < (points[$1] - q).length })
        }
    }

    func testClustersSplitWhereTheGapIsWiderThanTheReach() {
        var row = (0..<10).map { Vec3(Double($0) * 0.1, 0, 0) }
        row += (14..<19).map { Vec3(Double($0) * 0.1, 0, 0) }
        XCTAssertEqual(PointHash.clusters(row, reach: 0.15).map(\.count).sorted(), [5, 10])
        XCTAssertEqual(PointHash.clusters(row, reach: 0.6).count, 1)
        XCTAssertTrue(PointHash.clusters([], reach: 0.1).isEmpty)
    }

    func testFlattestDirectionAgreesWithTheGeneralSolver() throws {
        var random = SimRandom(seed: 5)
        for _ in 0..<200 {
            let spread = [0.001 + 0.05 * random.uniform(), 0.5 + random.uniform(), 0.7 + random.uniform()]
            let n = Vec3(random.normal(), random.normal(), random.normal()).normalized
            let u = n.cross(abs(n.x) < 0.8 ? Vec3(1, 0, 0) : Vec3(0, 1, 0)).normalized, v = n.cross(u)
            func entry(_ a: (Vec3) -> Double, _ b: (Vec3) -> Double) -> Double {
                spread[0] * a(n) * b(n) + spread[1] * a(u) * b(u) + spread[2] * a(v) * b(v)
            }
            let xx = entry({ $0.x }, { $0.x }), xy = entry({ $0.x }, { $0.y }), xz = entry({ $0.x }, { $0.z })
            let yy = entry({ $0.y }, { $0.y }), yz = entry({ $0.y }, { $0.z }), zz = entry({ $0.z }, { $0.z })
            let fast = try XCTUnwrap(SurfaceNormal.flattest(xx: xx, xy: xy, xz: xz, yy: yy, yz: yz, zz: zz))
            let slow = symmetricEigen3([[xx, xy, xz], [xy, yy, yz], [xz, yz, zz]])
            XCTAssertEqual(fast.smallest, slow.values[0], accuracy: 1e-7)
            XCTAssertEqual(fast.second, slow.values[1], accuracy: 1e-7)
            XCTAssertEqual(abs(fast.direction.dot(slow.vectors[0])), 1, accuracy: 1e-6)
        }
        XCTAssertNil(SurfaceNormal.flattest(xx: 0, xy: 0, xz: 0, yy: 0, yz: 0, zz: 0))
    }

    func testPlacementTurnsAboutItsPivotAndBack() {
        let m = Motion(yaw: 0.3, shift: Vec3(0.2, -0.05, 0.1), pivot: Vec3(2, 0, 1))
        let p = Vec3(3.5, 1.2, -0.7)
        XCTAssertLessThan((m.inversePoint(m.point(p)) - p).length, 1e-12)
        XCTAssertLessThan((m.point(Vec3(2, 0, 1)) - Vec3(2.2, -0.05, 1.1)).length, 1e-12)
        let other = m.about(Vec3(-4, 0, 2))
        XCTAssertLessThan((other.point(p) - m.point(p)).length, 1e-12, "the same movement about another pivot")
        XCTAssertEqual(m.distance(to: other, at: p), 0, accuracy: 1e-12)
        // A turn keeps heights and distances.
        let q = Vec3(0, 2, 0)
        XCTAssertEqual((m.point(p) - m.point(q)).length, (p - q).length, accuracy: 1e-12)
        XCTAssertEqual(m.point(p).y, p.y - 0.05, accuracy: 1e-12)

        let moved = m.placement.apply(to: [3.5, 1.2, -0.7])
        XCTAssertEqual(Double(moved[0]), m.point(p).x, accuracy: 1e-5)
        XCTAssertEqual(Double(moved[2]), m.point(p).z, accuracy: 1e-5)
    }

    func testAveragerKeepsTheTwoSidesOfAThinWallApart() {
        var a = SampleAverager(cell: 0.04)
        for i in 0..<10 {
            a.add(SurfaceSample(Vec3(0.010, 0.02, 0.02 + 0.001 * Double(i)), normal: Vec3(-1, 0, 0)))
            a.add(SurfaceSample(Vec3(0.030, 0.02, 0.02), normal: Vec3(1, 0, 0)))
        }
        let s = a.samples().sorted { $0.x < $1.x }
        XCTAssertEqual(s.count, 2)
        XCTAssertEqual(Double(s[0].x), 0.010, accuracy: 1e-6)
        XCTAssertEqual(Double(s[0].z), 0.0245, accuracy: 1e-5)
        XCTAssertEqual(Double(s[1].x), 0.030, accuracy: 1e-6)
    }

    // MARK: Solver

    /// A corner of a room, one sample every 4 cm on the floor and two walls, recorded `shift` away from the truth.
    private func corner(recordedOff shift: Vec3) -> Body {
        var s: [SurfaceSample] = []
        for i in 0..<25 {
            for j in 0..<25 {
                let a = 0.04 * Double(i) + 0.02, b = 0.04 * Double(j) + 0.02
                s.append(SurfaceSample(Vec3(a, 0, b) + shift, normal: Vec3(0, 1, 0)))
                s.append(SurfaceSample(Vec3(0, a, b) + shift, normal: Vec3(1, 0, 0)))
                s.append(SurfaceSample(Vec3(a, b, 0) + shift, normal: Vec3(0, 0, 1)))
            }
        }
        return Body(samples: s, coarse: s, axis: Vec3(1, 0, 0))
    }

    /// After slow drift a fitting piece stays where it was recorded, here 3 cm off. A corrected piece has to meet it there.
    func testCorrectedPiecesMeetTheRecordedOnesWithoutAStep() {
        let solver = PieceSolver(bodies: [corner(recordedOff: Vec3(0.03, 0, 0)), corner(recordedOff: Vec3(0.005, 0, 0.02))], map: nil)
        let start = [Motion](repeating: Motion(pivot: Vec3(0.5, 0.3, 0.5)), count: 2)
        var x = start
        solver.solve(&x)
        XCTAssertLessThan(x[1].size, 0.001, "neighbours in time prove nothing about each other")
        x = start
        solver.solve(&x, fixed: [true, false])
        XCTAssertLessThan(x[0].size, 1e-4, "the recorded piece stays")
        XCTAssertEqual(x[1].shift.x, 0.025, accuracy: 0.002)
        XCTAssertEqual(x[1].shift.y, 0, accuracy: 0.001)
        XCTAssertEqual(x[1].shift.z, -0.02, accuracy: 0.002)
        XCTAssertEqual(x[1].yaw, 0, accuracy: 0.004)
    }

    // MARK: Depth frames

    /// A phone at the origin that looks along -z, 16 x 12 blocks.
    private func glance(depth: Float, confidence: UInt8 = 2) -> DepthGlance {
        DepthGlance(depth: [Float](repeating: depth, count: 64 * 48), confidence: [UInt8](repeating: confidence, count: 64 * 48),
                    width: 64, height: 48, fx: 50, fy: 50, cx: 32, cy: 24,
                    camera: .zero, right: Vec3(1, 0, 0), up: Vec3(0, 1, 0), forward: Vec3(0, 0, -1))
    }

    func testGlanceKeepsTheNearestDepthOfEachBlock() {
        var depth = [Float](repeating: 2, count: 64 * 48)
        var confidence = [UInt8](repeating: 2, count: 64 * 48)
        depth[64 * 5 + 9] = 0.8 // one near pixel in block (2, 1)
        confidence[64 * 5 + 9] = 0 // even with low confidence something is there
        for y in 0..<4 { for x in 0..<4 { confidence[64 * y + x] = 0 } } // block (0, 0) is unreliable
        let g = DepthGlance(depth: depth, confidence: confidence, width: 64, height: 48, fx: 50, fy: 50, cx: 32, cy: 24,
                            camera: .zero, right: Vec3(1, 0, 0), up: Vec3(0, 1, 0), forward: Vec3(0, 0, -1))
        XCTAssertEqual(g.width, 16)
        XCTAssertEqual(g.height, 12)
        XCTAssertEqual(g.depth[0], 0)
        XCTAssertEqual(g.depth[1], 2000)
        XCTAssertEqual(g.depth[16 + 2], 800)
    }

    func testLookedThroughNeedsSeveralFramesAndAClearView() {
        let toPhone = Vec3(0, 0, 1)
        func seen(_ depths: [Float], _ p: Vec3, _ n: Vec3) -> Bool {
            var memory = DepthMemory(sight: 3.5)
            let views = depths.compactMap { memory.store(glance(depth: $0)) }
            XCTAssertEqual(views.count, depths.count)
            return memory.lookedThrough(views, p, n)
        }
        XCTAssertTrue(seen([2, 2, 2], Vec3(0, 0, -1), toPhone), "three frames saw the wall behind it")
        XCTAssertFalse(seen([2, 2], Vec3(0, 0, -1), toPhone), "two frames are not enough")
        XCTAssertFalse(seen([2, 2, 2], Vec3(0, 0, -2), toPhone), "the surface itself was seen")
        XCTAssertFalse(seen([2, 2, 2], Vec3(0, 0, -3), toPhone), "it is hidden behind the wall")
        XCTAssertFalse(seen([2, 2, 2], Vec3(0, 0, -1), -toPhone), "it faces away from the phone")
        XCTAssertFalse(seen([2, 2, 2], Vec3(0, 0, 1), toPhone), "it is behind the phone")
        XCTAssertFalse(seen([2, 2, 2, 1, 1], Vec3(0, 0, -1), toPhone), "other frames saw it")
    }

    func testFramesOfAnotherSizeAreRefused() {
        var memory = DepthMemory(sight: 3.5)
        XCTAssertNotNil(memory.store(glance(depth: 2)))
        let small = DepthGlance(depth: [Float](repeating: 1, count: 32 * 32), confidence: [UInt8](repeating: 2, count: 32 * 32),
                                width: 32, height: 32, fx: 25, fy: 25, cx: 16, cy: 16,
                                camera: .zero, right: Vec3(1, 0, 0), up: Vec3(0, 1, 0), forward: Vec3(0, 0, -1))
        XCTAssertNil(memory.store(small))
    }

    // MARK: Pieces

    func testPieceBuilderClosesInTimeAndFindsDirections() {
        var b = PieceBuilder()
        XCTAssertFalse(b.isFull(at: 100), "an empty piece is never full")
        var wall: [Float] = []
        for i in 0..<60 { for j in 0..<60 { wall += [Float(i) * 0.01 - 0.3, Float(j) * 0.01 - 0.3, -2] } }
        for k in 0..<4 { b.add(points: wall, glance: glance(depth: 2), time: 10 + Double(k)) }
        XCTAssertFalse(b.isFull(at: 14))
        XCTAssertTrue(b.isFull(at: 22.5), "12 seconds are over")
        let piece = b.finish()
        XCTAssertTrue(piece.isJudged)
        XCTAssertEqual(piece.start, 10)
        XCTAssertEqual(piece.end, 13)
        XCTAssertEqual(piece.glances.count, 1, "every third frame")
        for s in piece.surface.samples { XCTAssertGreaterThan(s.nz, 0.99, "surfaces face the phone") }
        for k in 4..<PieceBuilder.frameLimit { b.add(points: [], glance: glance(depth: 2), time: 10 + Double(k) * 0.1) }
        XCTAssertTrue(b.isFull(at: 14.8), "48 frames")
    }

    func testEmptyPassesAndPiecesDoNoHarm() {
        let aligner = PassAligner(range: 3)
        XCTAssertTrue(aligner.closePass().alignment.pieces.isEmpty)
        var b = PieceBuilder()
        b.add(points: [], glance: glance(depth: 2), time: 0)
        aligner.add(b.finish())
        aligner.trackingBroke()
        aligner.add(b.finish())
        let pieces = aligner.closePass().alignment.pieces
        XCTAssertEqual(pieces.map(\.state), [.start, .uncertain], "after a break nothing vouches for the position")
    }

    // MARK: Points

    func testCompactedGridMergesLikeTheOriginal() {
        var random = SimRandom(seed: 6)
        let a = VoxelGrid(voxelSize: 0.01), b = VoxelGrid(voxelSize: 0.01)
        for i in 0..<4000 {
            let p = Vec3(random.uniform() * 0.2 - 0.1, random.uniform() * 0.2, 0.005)
            (i % 2 == 0 ? a : b).add(Float(p.x), Float(p.y), Float(p.z), 10, 200, 30)
        }
        let direct = VoxelGrid(voxelSize: 0.01), compact = VoxelGrid(voxelSize: 0.01)
        direct.merge(a)
        direct.merge(b)
        compact.merge(a.compact())
        compact.merge(b.compact())
        XCTAssertEqual(compact.observations, 4000)
        XCTAssertEqual(compact.count, direct.count)
        let hash = PointHash(points(direct.pointCloud()), cell: 0.01)
        for p in points(compact.pointCloud()) { XCTAssertNotNil(hash.nearest(to: p, within: 1e-5)) }

        let half = VoxelGrid(voxelSize: 0.01)
        half.merge(a.compact(), where: { $0.x > 0 })
        XCTAssertTrue(points(half.pointCloud()).allSatisfy { $0.x > 0 })
        XCTAssertLessThan(half.count, a.count)
    }

    private func points(_ c: PointCloud) -> [Vec3] { (0..<c.count).map { c.point($0) } }

    // MARK: Position jumps

    func testWalkingIsNoJump() {
        var d = PoseJumpDetector()
        for k in 0..<600 {
            let t = Double(k) / 60
            let p = Vec3(1.2 * t + 0.03 * sin(9 * t), 1.5 + 0.02 * sin(12 * t), 0.05 * cos(5 * t))
            let yaw = 1.5 * sin(1.6 * t)
            XCTAssertNil(d.add(time: t, position: p, forward: Vec3(sin(yaw), 0, cos(yaw))))
        }
    }

    func testJumpsAreFoundAndGapsAreNot() throws {
        var d = PoseJumpDetector()
        let ahead = Vec3(0, 0, 1)
        func step(_ k: Int, x: Double, turn: Double = 0) -> PoseJumpDetector.Jump? {
            let a = turn * Double.pi / 180
            return d.add(time: Double(k) / 60, position: Vec3(x, 1.5, 0), forward: Vec3(sin(a), 0, cos(a)))
        }
        for k in 0..<30 { XCTAssertNil(step(k, x: 0.01 * Double(k))) }
        let jump = try XCTUnwrap(step(30, x: 0.35), "5 cm more than one step of walking")
        XCTAssertEqual(jump.distance, 0.05, accuracy: 0.002)
        XCTAssertNil(step(31, x: 0.36), "one jump is reported once")
        XCTAssertNotNil(step(32, x: 0.37, turn: 4), "a sudden turn")
        // Tracking was lost for a while: the movement in between is unknown.
        XCTAssertNil(d.add(time: 5, position: Vec3(2, 1.5, 0), forward: ahead))
        d.reset()
        XCTAssertNil(d.add(time: 5.02, position: Vec3(9, 1.5, 0), forward: ahead))
    }

    // MARK: Results

    private func part(_ id: Int, _ kind: PassAlignment.Part.Kind, shift: Double? = nil, start: Double? = nil, end: Double? = nil) -> PassAlignment.Part {
        PassAlignment.Part(id: id, kind: kind, slices: [.init(first: 0, count: 1, correction: nil)], low: .zero, high: .zero,
                           shift: shift, start: start, end: end)
    }

    func testMessagesArePlain() {
        func alignment(pass: Int, _ states: [PassAlignment.State], _ parts: [PassAlignment.Part] = []) -> PassAlignment {
            PassAlignment(pass: pass, noise: 0.004, tolerance: 0.025, pieces: states.enumerated().map {
                PassAlignment.Piece(start: Double($0.offset) * 8, end: Double($0.offset) * 8 + 8, run: 0, state: $0.element,
                                    correction: nil, shift: nil)
            }, parts: parts)
        }
        XCTAssertEqual(alignment(pass: 1, [.start, .linked]).message, "Baseline saved")
        XCTAssertTrue(alignment(pass: 2, [.confirmed]).message.hasPrefix("Fits the earlier scans"))
        XCTAssertTrue(alignment(pass: 2, [.start]).message.hasPrefix("New area added"))
        let held = alignment(pass: 2, [.shifted, .uncertain], [part(1, .shifted, shift: 0.123, start: 0, end: 8), part(2, .changed)])
        XCTAssertTrue(held.message.contains("8 s of this pass is shifted by up to 12 cm"), held.message)
        XCTAssertTrue(held.message.contains("1 place changed"), held.message)
        XCTAssertFalse(held.isFullyAccepted)
    }

    func testReviewedModelNeverDrawsAnAlignedSurfaceTwice() {
        let original = PointCloud(positions: [0.005, 0.005, 0.005, 0.015, 0.005, 0.005])
        // The same two points and one new one, recorded 10 cm further.
        let review = PointCloud(positions: [0.105, 0.005, 0.005, 0.115, 0.005, 0.005, 0.125, 0.005, 0.005])
        let correction = Placement(shift: Vec3(-0.1, 0, 0))
        let part = PassAlignment.Part(id: 4, kind: .shifted, slices: [.init(first: 0, count: 3, correction: correction)],
                                      low: .zero, high: .zero)
        let alignment = PassAlignment(pass: 2, noise: 0, tolerance: 0, pieces: [], parts: [part])
        var ledger = HeldAreaLedger()
        func model() -> PointCloud {
            ReviewedModel.cloud(original: original, held: [(alignment, review)], ledger: ledger, voxelSize: 0.01)
        }
        XCTAssertEqual(model().count, 2)
        ledger.decide(pass: 2, region: [4], .alignAndAdd)
        XCTAssertEqual(model().count, 3, "only the new point is added")
        XCTAssertEqual(Double(model().positions[6]), 0.025, accuracy: 1e-5)
        ledger.decide(pass: 2, region: [4], .addToModel)
        XCTAssertEqual(model().count, 5, "as recorded")
        ledger.undo(pass: 2, region: [4])
        ledger.undo(pass: 2, region: [4])
        XCTAssertEqual(model().count, 2)
    }
}
