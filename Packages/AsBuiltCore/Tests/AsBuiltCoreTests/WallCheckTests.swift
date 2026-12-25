import XCTest
@testable import AsBuiltCore

/// The wall check on invented, furnished rooms. The expected results come from the reference in
/// `06 Field Check/wall-check-sim`. Nothing here was recorded by a phone.
final class WallCheckTests: XCTestCase {
    private struct File: Decodable { let rooms: [Room] }

    private struct Room: Decodable {
        let seed: Int
        let count: Int
        let elements: [BoxElement]
        let expected: [Expected]
        let points: String
    }

    private struct Expected: Decodable {
        let room: String
        let state: String
        let doubt: String?
        let offset: Double?
        let slope: Double?
        let length: Double?
        let height: Double?
        let trueLength: Double
    }

    private func rooms() throws -> [Room] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "wall-check-rooms", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).rooms
    }

    /// Per point: x y z in millimetres (Int16), then the facing direction x y z in 1/127 (Int8). Y up.
    private func surface(_ room: Room) throws -> ScannedSurface {
        let b = [UInt8](try XCTUnwrap(Data(base64Encoded: room.points)))
        XCTAssertEqual(b.count, room.count * 9)
        var s = ScannedSurface()
        for i in 0..<(b.count / 9) {
            let o = 9 * i
            func metres(_ k: Int) -> Double { Double(Int16(bitPattern: readU16(b, o + 2 * k))) / 1000 }
            func part(_ k: Int) -> Double { Double(Int8(bitPattern: b[o + 6 + k])) / 127 }
            s.append(Vec3(metres(0), metres(1), metres(2)), normal: Vec3(part(0), part(1), part(2)))
        }
        return s
    }

    private func name(_ doubt: WallFinding.Doubt?) -> String? {
        guard let doubt else { return nil }
        switch doubt {
        case .standsInFront: return "standsInFront"
        case .twoSurfaces: return "twoSurfaces"
        case .partFurtherBack: return "partFurtherBack"
        case .partFurtherForward: return "partFurtherForward"
        case .ceilingGoesOn: return "ceilingGoesOn"
        case .endsBelowCeiling: return "endsBelowCeiling"
        case .topNotScanned: return "topNotScanned"
        }
    }

    private func assertNear(_ got: Double?, _ want: Double?, _ accuracy: Double, _ label: String) {
        guard let got, let want else {
            XCTAssertTrue(got == nil && want == nil, "\(label): \(String(describing: got)) instead of \(String(describing: want))")
            return
        }
        XCTAssertEqual(got, want, accuracy: accuracy, label)
    }

    func testFindsTheSameAsTheReference() throws {
        let all = try rooms()
        XCTAssertGreaterThanOrEqual(all.count, 4)
        for room in all {
            let findings = WallCheck.findings(room.elements, surface: try surface(room))
            XCTAssertEqual(findings.count, room.elements.count)
            for (i, want) in room.expected.enumerated() {
                let label = "room \(room.seed), wall \(i + 1) (\(want.room))"
                let got = try XCTUnwrap(findings[i], label)
                XCTAssertEqual(got.state.rawValue, want.state, label)
                XCTAssertEqual(name(got.doubt), want.doubt, label)
                assertNear(got.offset, want.offset, 0.001, label + " offset")
                if let slope = want.slope { XCTAssertEqual(got.slope, slope, accuracy: 0.001, label + " slope") }
                assertNear(got.scannedLength, want.length, 0.002, label + " length")
                assertNear(got.scannedHeight, want.height, 0.01, label + " height")
                for part in got.unseen {
                    XCTAssertGreaterThanOrEqual(part.lowerBound, 0, label)
                    XCTAssertLessThanOrEqual(part.upperBound, room.elements[i].length + 1e-9, label)
                }
                if got.state == .hidden { XCTAssertEqual(got.unseen, [0...room.elements[i].length], label) }
            }
            for (e, finding) in zip(room.elements, findings) where e.kind != .wall { XCTAssertNil(finding, e.name) }
        }
    }

    /// The user takes over the scanned position of every wall that the app offers to move: those that differ, and those
    /// to check that lie elsewhere in the scan. Here wall 4 was drawn along the front of a wardrobe, 59 cm into the room.
    func testMovingWallsToTheScannedFaceClosesTheRoom() throws {
        let room = try XCTUnwrap(try rooms().first(where: { r in r.expected.filter { $0.state == "differs" }.count >= 2 }))
        let points = try surface(room)
        let walls = room.expected.count
        var layout = room.elements
        var moved = 0
        for i in 0..<walls {
            let finding = try XCTUnwrap(WallCheck.findings(layout, surface: points)[i])
            guard finding.offset != nil, finding.distance > WallCheck.tolerance else { continue }
            layout = WallCheck.moved(layout, wall: i, to: finding)
            moved += 1
            let now = try XCTUnwrap(WallCheck.findings(layout, surface: points)[i])
            XCTAssertLessThanOrEqual(now.distance, WallCheck.tolerance, "wall \(i + 1) after the correction")
            if finding.state == .differs { XCTAssertEqual(now.state, .matches, "wall \(i + 1) after the correction") }
            XCTAssertEqual(layout[i].confidence?.contains(WallCheck.movedNote), true)
        }
        XCTAssertEqual(moved, 3)
        XCTAssertEqual(layout.count, room.elements.count)
        let faces = (0..<walls).map { DrawnFace(layout[$0], among: layout) }
        for (i, face) in faces.enumerated() {
            for corner in [face.start, face.end] {
                let others = faces.indices.filter { $0 != i }.flatMap { [faces[$0].start, faces[$0].end] }
                let gap = others.map { hypot($0.x - corner.x, $0.y - corner.y) }.min() ?? 1
                XCTAssertLessThan(gap, 0.001, "open corner at wall \(i + 1)")
            }
            XCTAssertEqual(face.length, room.expected[i].trueLength, accuracy: 0.03, "wall \(i + 1)")
        }
        for k in walls..<layout.count {
            let before = PlanTools.hostWall(of: room.elements[k], among: room.elements)
            let after = PlanTools.hostWall(of: layout[k], among: layout)
            XCTAssertEqual(before?.index, after?.index, "\(layout[k].name) must stay in its wall")
            XCTAssertEqual(before?.across ?? 0, after?.across ?? 1, accuracy: 0.001)
            XCTAssertEqual(layout[k].length, room.elements[k].length)
        }
    }

    func testWithoutScannedSurfaceNothingIsClaimed() {
        let wall = BoxElement(kind: .wall, name: "W", center: Vec3(0, 0, 1.25), xAxis: Vec3(1, 0, 0), length: 4, height: 2.5, thickness: 0.1)
        XCTAssertEqual(WallCheck.findings([wall], surface: ScannedSurface()), [nil])
        // Far away from everything that was scanned.
        var elsewhere = ScannedSurface()
        elsewhere.append(Vec3(50, 0, 50), normal: Vec3(0, 1, 0))
        let finding = WallCheck.findings([wall], surface: elsewhere)[0]
        XCTAssertEqual(finding?.state, .notSeen)
        XCTAssertNil(finding?.offset)
        XCTAssertEqual(finding?.unseen, [0...4])
        XCTAssertEqual(WallCheck.moved([wall], wall: 0, to: WallFinding(state: .hidden)), [wall], "nothing to move to")
    }

    func testScannedHeightReplacesFootAndTop() {
        let wall = BoxElement(kind: .wall, name: "W", center: Vec3(1, 2, -0.1), xAxis: Vec3(1, 0, 0), length: 4, height: 2.6, thickness: 0.1)
        var finding = WallFinding(state: .matches)
        XCTAssertEqual(WallCheck.withScannedHeight(wall, finding), wall, "unknown height changes nothing")
        finding.floor = -1.42
        finding.ceiling = 1.33
        let higher = WallCheck.withScannedHeight(wall, finding)
        XCTAssertEqual(higher.height, 2.75, accuracy: 1e-9)
        XCTAssertEqual(higher.center.z - higher.height / 2, -1.42, accuracy: 1e-9)
        XCTAssertEqual(higher.center.x, 1)
    }

    // MARK: Scanned surface

    /// A 4 x 2.5 x 3 m room, Y up. All faces look inwards, or outwards when `inverted`.
    private func roomMesh(inverted: Bool) -> Mesh {
        let corners: [[Float]] = [[0, -1.4, 0], [4, -1.4, 0], [4, -1.4, 3], [0, -1.4, 3], [0, 1.1, 0], [4, 1.1, 0], [4, 1.1, 3], [0, 1.1, 3]]
        // Counter-clockwise when seen from inside.
        let faces: [[UInt32]] = [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [2, 3, 7, 6], [1, 2, 6, 5], [3, 0, 4, 7]]
        var mesh = Mesh(positions: corners.flatMap { $0 })
        for f in faces {
            let quad: [UInt32] = inverted ? f.reversed() : f
            mesh.indices += [quad[0], quad[1], quad[2], quad[0], quad[2], quad[3]]
        }
        return mesh
    }

    func testMeshFacesIntoTheRoomWhicheverWayItsTrianglesAreWound() {
        for inverted in [false, true] {
            let s = ScannedSurface(mesh: roomMesh(inverted: inverted), spacing: 0.1)
            XCTAssertEqual(Double(s.count), 59 / 0.01, accuracy: 10) // 59 m² of floor, ceiling and walls
            let middle = Vec3(2, -0.15, 1.5)
            for i in 0..<s.count { XCTAssertGreaterThan((middle - s.point(i)).dot(s.normal(i)), 0) }
        }
    }

    /// An old scan without a record of its surface: a partition with the phone on both sides of it, one after the other.
    func testSurfaceOfAFinishedCloudFacesThePhone() {
        var cloud = PointCloud()
        for i in 0..<100 {
            for j in 0..<100 {
                for z in [-0.06, 0.06] { cloud.append(Vec3(0.02 * Double(i) + 0.01, 0.02 * Double(j) + 0.01, z), r: 1, g: 2, b: 3) }
            }
        }
        let path = (0..<40).map { (k: Int) -> Vec3 in Vec3(0.05 * Double(k), 1.4, k < 20 ? -1.5 : 1.5) }
        let s = ScannedSurface(cloud: cloud, path: path)
        XCTAssertGreaterThan(s.count, 6000)
        let right = (0..<s.count).filter { s.normal($0).z * s.point($0).z > 0 }.count
        XCTAssertGreaterThan(Double(right), 0.5 * Double(s.count))
        XCTAssertTrue(ScannedSurface(cloud: cloud, path: []).isEmpty, "without a path the side is not known")
        XCTAssertTrue(ScannedSurface(cloud: PointCloud(), path: path).isEmpty)
    }

    func testSurfaceFileRoundTrip() throws {
        let s = ScannedSurface(mesh: roomMesh(inverted: false), spacing: 0.2)
        let data = s.encode()
        let back = try ScannedSurface.decode(data)
        XCTAssertEqual(back.positions, s.positions)
        XCTAssertEqual(back.normals, s.normals)
        XCTAssertThrowsError(try ScannedSurface.decode(data.dropLast(4)))
        XCTAssertThrowsError(try ScannedSurface.decode(MeshIO.encode(roomMesh(inverted: false))))
    }

    /// Both sides of a 10 cm wall are scanned, one from each room. Every point faces the phone that saw it.
    func testRecorderKeepsBothSidesOfAWallApart() {
        let recorder = SurfaceRecorder()
        func plane(_ z: Float) -> [Float] {
            var out: [Float] = []
            for i in 0..<60 { for j in 0..<60 { out += [Float(i) * 0.02 + 0.01, Float(j) * 0.02 + 0.01, z] } }
            return out
        }
        recorder.add(points: plane(-2.0), camera: Vec3(0.6, 0.6, 0))
        recorder.add(points: plane(-2.1), camera: Vec3(0.6, 0.6, -4))
        let s = recorder.surface()
        XCTAssertGreaterThan(s.count, 1000)
        for i in 0..<s.count {
            let isFront = s.point(i).z > -2.05
            XCTAssertEqual(s.normal(i).z, isFront ? 1 : -1, accuracy: 0.01)
        }
    }
}
