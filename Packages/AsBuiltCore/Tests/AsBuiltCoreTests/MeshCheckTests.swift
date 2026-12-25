import XCTest
@testable import AsBuiltCore

final class MeshCheckTests: XCTestCase {
    /// Box from the origin; faces turned outwards. Each face has its own four corners, as in a model with texture seams.
    private func box(_ x: Float, _ y: Float, _ z: Float, at o: SIMD3<Float> = .zero, without missing: Set<Int> = []) -> Mesh {
        let p: [SIMD3<Float>] = [[0, 0, 0], [x, 0, 0], [x, y, 0], [0, y, 0], [0, 0, z], [x, 0, z], [x, y, z], [0, y, z]]
        let faces = [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [2, 3, 7, 6], [1, 2, 6, 5], [3, 0, 4, 7]]
        var m = Mesh()
        for (i, f) in faces.enumerated() where !missing.contains(i) {
            let base = UInt32(m.vertexCount)
            for c in f { let q = p[c] + o; m.positions += [q.x, q.y, q.z] }
            m.indices += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
        return m
    }

    private func joined(_ a: Mesh, _ b: Mesh) -> Mesh {
        Mesh(positions: a.positions + b.positions, indices: a.indices + b.indices.map { $0 + UInt32(a.vertexCount) })
    }

    func testClosedBoxWithSeamsIsClosed() {
        let r = MeshCheck.check(box(0.4, 0.3, 0.2))
        XCTAssertTrue(r.isClosed)
        XCTAssertEqual(r.triangles, 12)
        XCTAssertEqual(r.parts, 1)
        XCTAssertEqual(r.holes, 0)
        XCTAssertEqual(r.size.x, 0.4, accuracy: 1e-6)
        XCTAssertEqual(r.size.y, 0.3, accuracy: 1e-6)
        XCTAssertEqual(r.size.z, 0.2, accuracy: 1e-6)
    }

    func testMissingUndersideIsOneHole() {
        let r = MeshCheck.check(box(0.4, 0.3, 0.2, without: [0]))
        XCTAssertFalse(r.isClosed)
        XCTAssertEqual(r.openEdges, 4)
        XCTAssertEqual(r.holes, 1)
        XCTAssertEqual(r.largestHole, 1.4, accuracy: 1e-6)
        XCTAssertEqual(r.turnedEdges, 0)
    }

    func testTwoHolesOnOppositeSidesAreCountedApart() {
        let r = MeshCheck.check(box(0.4, 0.3, 0.2, without: [0, 1]))
        XCTAssertEqual(r.holes, 2)
        XCTAssertEqual(r.openEdges, 8)
    }

    func testSeparatePiecesAreCounted() {
        let r = MeshCheck.check(joined(box(0.1, 0.1, 0.1), box(0.1, 0.1, 0.1, at: [0.5, 0, 0])))
        XCTAssertEqual(r.parts, 2)
        XCTAssertTrue(r.isClosed)
    }

    func testTurnedTriangleIsFound() {
        var m = box(0.4, 0.3, 0.2)
        m.indices.swapAt(0, 1)
        let r = MeshCheck.check(m)
        XCTAssertEqual(r.turnedEdges, 3)
        XCTAssertEqual(r.openEdges, 0)
        XCTAssertFalse(r.isClosed)
    }

    func testEdgeSharedByTwoBoxesIsFound() {
        // The second box touches the first along one edge only.
        let r = MeshCheck.check(joined(box(0.1, 0.1, 0.1), box(0.1, 0.1, 0.1, at: [0.1, 0.1, 0])))
        XCTAssertEqual(r.sharedEdges, 1)
        XCTAssertEqual(r.parts, 1)
        XCTAssertFalse(r.isClosed)
    }

    func testSummaryNamesSizeAndHoles() {
        let open = MeshCheck.check(box(0.4, 0.3, 0.2, without: [0])).summary
        XCTAssertTrue(open.contains("400 × 200 × 300 mm"), open) // the mesh is Y up: height is its second axis
        XCTAssertTrue(open.contains("1 hole, longest rim 1400 mm"), open)
        XCTAssertTrue(MeshCheck.check(box(0.4, 0.3, 0.2)).summary.contains("The surface is closed."))
        XCTAssertEqual(MeshCheck().summary, "The model is empty.")
    }

    func testEmptyTrianglesAndBadCornersAreLeftOut() {
        var m = box(0.4, 0.3, 0.2)
        m.indices += [0, 0, 1, 0, 1, 9999]
        m.positions += [.nan, 0, 0]
        m.indices += [0, 1, UInt32(m.vertexCount - 1)]
        let r = MeshCheck.check(m)
        XCTAssertEqual(r.emptyTriangles, 3)
        XCTAssertEqual(r.triangles, 12)
        XCTAssertTrue(r.isClosed)
        XCTAssertEqual(MeshCheck.check(Mesh()), MeshCheck())
    }
}
