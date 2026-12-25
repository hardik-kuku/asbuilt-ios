import XCTest
@testable import AsBuiltCore

final class CloudLayersTests: XCTestCase {
    /// 6 x 4 x 2.8 m room turned by `degrees`, with a beam under the ceiling and a column.
    private func room(degrees: Double, ceiling: Bool = true) -> PointCloud {
        var c = PointCloud()
        let a = degrees * Double.pi / 180
        func put(_ x: Double, _ y: Double, _ z: Double) {
            c.append(Vec3(x * cos(a) - z * sin(a), y - 1.4, x * sin(a) + z * cos(a)), r: 200, g: 200, b: 200)
        }
        for i in 0...120 {
            for j in 0...80 {
                let x = Double(i) * 0.05, z = Double(j) * 0.05
                put(x, 0, z)
                if ceiling { put(x, 2.8, z) }
            }
            for k in 1..<56 { put(Double(i) * 0.05, Double(k) * 0.05, 0); put(Double(i) * 0.05, Double(k) * 0.05, 4) }
            for k in 0...6 { put(Double(i) * 0.05, 2.3 + Double(k) * 0.05, 2) }
        }
        for j in 0...80 { for k in 1..<56 { put(0, Double(k) * 0.05, Double(j) * 0.05); put(6, Double(k) * 0.05, Double(j) * 0.05) } }
        return c
    }

    func testFindsFloorCeilingWallsAndBeam() throws {
        let cloud = room(degrees: 0)
        let l = try XCTUnwrap(CloudLayers(cloud))
        XCTAssertEqual(l.floorY, -1.4, accuracy: 0.03)
        XCTAssertEqual(try XCTUnwrap(l.ceilingY), 1.4, accuracy: 0.03)
        XCTAssertEqual(l.layer(x: 3, y: -1.4, z: 1), .floor)
        XCTAssertEqual(l.layer(x: 3, y: 1.4, z: 1), .ceiling)
        XCTAssertEqual(l.layer(x: 3, y: 0, z: 0), .upright)
        XCTAssertEqual(l.layer(x: 3, y: 1.0, z: 2), .other)
    }

    func testNoCeilingIsReportedAsMissing() throws {
        XCTAssertNil(try XCTUnwrap(CloudLayers(room(degrees: 0, ceiling: false))).ceilingY)
    }

    func testMainDirectionFollowsATurnedRoom() throws {
        for d in [0.0, 20, 65] {
            XCTAssertEqual(try XCTUnwrap(CloudLayers(room(degrees: d))).yaw * 180 / Double.pi, d, accuracy: 1.5)
        }
    }

    func testVisibilityFollowsCutAndHiddenLayers() throws {
        let l = try XCTUnwrap(CloudLayers(room(degrees: 0)))
        XCTAssertTrue(l.floorFound)
        XCTAssertTrue(l.isVisible(x: 3, y: 1.4, z: 1, hidden: [], cutY: nil))
        XCTAssertFalse(l.isVisible(x: 3, y: 1.4, z: 1, hidden: [], cutY: 0))
        XCTAssertFalse(l.isVisible(x: 3, y: 1.4, z: 1, hidden: [.ceiling], cutY: nil))
        XCTAssertTrue(l.isVisible(x: 3, y: 0, z: 0, hidden: [.ceiling], cutY: 0.5))
    }

    func testPickIgnoresHiddenCeiling() throws {
        let cloud = room(degrees: 0)
        let l = try XCTUnwrap(CloudLayers(cloud))
        let from = Vec3(3, 5, 1), down = Vec3(0, -1, 0)
        XCTAssertEqual(try XCTUnwrap(PointPicker.pick(in: cloud, origin: from, direction: down)).y, 1.4, accuracy: 0.01)
        let hit = PointPicker.pick(in: cloud, origin: from, direction: down) { l.isVisible(x: $0, y: $1, z: $2, hidden: [.ceiling], cutY: nil) }
        XCTAssertEqual(try XCTUnwrap(hit).y, -1.4, accuracy: 0.01)
    }

    func testTinyCloudHasNoLayers() {
        XCTAssertNil(CloudLayers(PointCloud(positions: [0, 0, 0])))
    }
}
