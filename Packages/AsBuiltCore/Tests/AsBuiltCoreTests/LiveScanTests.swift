import Foundation
import XCTest
@testable import AsBuiltCore

/// A scan that was cut off must come back with everything except the last piece.
final class LiveScanTests: XCTestCase {
    private var folder = URL(fileURLWithPath: NSTemporaryDirectory())

    override func setUpWithError() throws {
        folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("LiveScanTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private let settings = LiveScan.Settings(voxelSize: 0.01, maxDepth: 3)

    /// A patch of wall, every point seen three times.
    private func piece(from x: Double) -> WeightedCloud {
        let grid = VoxelGrid(voxelSize: 0.01)
        for _ in 0..<3 {
            for i in 0..<40 {
                for j in 0..<40 {
                    grid.add(Float(x + 0.02 * Double(i) + 0.005), Float(0.02 * Double(j) + 0.005), 2.005, 200, 100, UInt8(i))
                }
            }
        }
        grid.add(Float(x + 9), 9, 9, 1, 2, 3) // seen once: noise
        return grid.compact()
    }

    private func isSame(_ a: PointCloud, _ b: PointCloud) -> Bool {
        func keys(_ c: PointCloud) -> [Int64] { (0..<c.count).map { PointHash.key(c.point($0), cell: 0.01) }.sorted() }
        return keys(a) == keys(b)
    }

    func testPieceFileRoundTrip() throws {
        let p = piece(from: 0)
        let data = p.encode()
        let back = try WeightedCloud.decode(data)
        XCTAssertEqual(back.points.positions, p.points.positions)
        XCTAssertEqual(back.points.colors, p.points.colors)
        XCTAssertEqual(back.counts, p.counts)
    }

    func testDamagedPiecesGiveAnError() throws {
        let data = piece(from: 0).encode()
        XCTAssertThrowsError(try WeightedCloud.decode(data.dropLast()))
        XCTAssertThrowsError(try WeightedCloud.decode(Data()))
        XCTAssertThrowsError(try WeightedCloud.decode(Data(repeating: 7, count: 500)))
        XCTAssertEqual(try WeightedCloud.decode(WeightedCloud().encode()).points.count, 0)
        // A slice of a larger file does not start at index 0.
        let slice = (Data([1, 2, 3]) + data).dropFirst(3)
        XCTAssertEqual(try WeightedCloud.decode(slice).counts, try WeightedCloud.decode(data).counts)
    }

    func testFirstPassComesBack() throws {
        let live = LiveScan(scan: folder)
        XCTAssertFalse(live.exists)
        XCTAssertNil(try live.rescue())
        try live.begin(settings)
        XCTAssertNil(try live.rescue(), "nothing was recorded yet")
        let whole = VoxelGrid(voxelSize: 0.01)
        for k in 0..<3 {
            let p = piece(from: Double(k))
            whole.merge(p)
            try live.save(p, pass: 1, number: k)
        }
        // The app was closed while the next piece was written: it is damaged, the others still count.
        try Data(repeating: 1, count: 100).write(to: folder.appendingPathComponent("live/piece-1-3.bin"))
        let rescued = try XCTUnwrap(live.rescue())
        XCTAssertEqual(rescued.settings, settings)
        XCTAssertEqual(rescued.passes, 1)
        XCTAssertNil(rescued.unchecked)
        XCTAssertEqual(rescued.cloud.count, 4800, "without the point that was seen once")
        XCTAssertTrue(isSame(rescued.cloud, whole.pointCloud(minObservations: 2)))
        live.remove()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("live").path))
    }

    /// The second pass was open: it was never compared with the first one, so it must not be merged silently.
    func testOpenRepeatPassIsHeldForReview() throws {
        let live = LiveScan(scan: folder)
        try live.begin(settings)
        let first = piece(from: 0).points
        try PLY.pointCloud(first).write(to: folder.appendingPathComponent("pass1.ply"))
        let review = PassReview(number: 1, overlap: nil, included: true, message: "Baseline saved")
        try JSONEncoder().encode([review]).write(to: folder.appendingPathComponent("pass-review.json"))
        try live.save(piece(from: 0), pass: 1, number: 0) // not removed in time
        try live.save(piece(from: 0.1), pass: 2, number: 0)
        try live.save(piece(from: 1.1), pass: 2, number: 1)

        let rescued = try XCTUnwrap(live.rescue())
        XCTAssertEqual(rescued.passes, 1)
        XCTAssertEqual(rescued.cloud.count, first.count, "the first pass only")
        let held = try XCTUnwrap(rescued.unchecked)
        XCTAssertEqual(held.points.count, 3200)
        XCTAssertEqual(held.review.number, 2)
        XCTAssertTrue(held.review.needsReview)
        XCTAssertFalse(held.review.included)
        XCTAssertEqual(held.alignment.pass, 2)
        XCTAssertEqual(held.alignment.parts.first?.pointCount, 3200)
        XCTAssertFalse(held.alignment.isFullyAccepted)
        // The review screen shows and adds it like any other held part.
        XCTAssertEqual(ReviewedModel.points(of: held.alignment.parts[0], in: held.points, corrected: false).count, 3200)

        live.removePieces(ofPass: 2)
        XCTAssertNil(try live.rescue()?.unchecked)
    }

    func testWalkSkipsStandingStill() throws {
        var walk = ScanWalk()
        for i in 0..<50 { walk.add(camera: Vec3(0.06 * Double(i), 1.4, -2)) }
        walk.add(camera: Vec3(.nan, 0, 0))
        XCTAssertEqual(walk.points.count, 13)
        XCTAssertEqual(walk.points[0], Vec3(0, 2, 1.4), "Z up")
        XCTAssertEqual(try JSONDecoder().decode(ScanWalk.self, from: JSONEncoder().encode(walk)), walk)
    }
}
