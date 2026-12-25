import Foundation
import XCTest
@testable import AsBuiltCore

final class RegionCutTests: XCTestCase {
    /// 2 x 2 m in plan at x 1...3, y -1...1, up to 1.5 m.
    private let box = ScanRegion(outline: [PlanPoint(1, -1), PlanPoint(3, -1), PlanPoint(3, 1), PlanPoint(1, 1)], highest: 1.5)

    func testCloudElementsAndNoRegion() {
        var cloud = PointCloud()
        for p in [Vec3(2, 0, 1), Vec3(0.9, 0, 1), Vec3(2, 0, 1.6), Vec3(2, 0.99, 0)] { cloud.append(p.yUp, r: 1, g: 2, b: 3) }
        XCTAssertEqual(cloud.inside(box).count, 2)
        XCTAssertEqual(cloud.inside(nil).count, 4)
        XCTAssertEqual(cloud.inside(ScanRegion()).count, 4)
        func wall(_ x: Double, _ l: Double) -> BoxElement {
            BoxElement(kind: .wall, name: "\(x)", center: Vec3(x, 0, 1), xAxis: Vec3(1, 0, 0), length: l, height: 2, thickness: 0.1)
        }
        let got = BoxElement.inside([wall(2, 1), wall(2.5, 2), wall(8, 2), wall(3.5, 2)], box)
        XCTAssertEqual(got.map(\.name), ["2.0", "2.5"])
        XCTAssertNil(got[0].confidence)
        XCTAssertEqual(got[1].confidence, "goes on beyond the scan area")
        XCTAssertEqual(got[1].length, 2, "a measured size is never changed")
    }

    /// A floor of 10 x 10 m made of two triangles, larger than the area in every direction.
    func testMeshIsCutExactly() {
        var floor = Mesh(positions: [Vec3(-5, -5, 0), Vec3(5, -5, 0), Vec3(5, 5, 0), Vec3(-5, 5, 0)].flatMap { p in [Float(p.yUp.x), Float(p.yUp.y), Float(p.yUp.z)] },
                         indices: [0, 1, 2, 0, 2, 3], faceClasses: [2, 2])
        for outline in [box.outline, Array(box.outline.reversed())] {
            var region = box
            region.outline = outline
            let cut = floor.inside(region)
            XCTAssertEqual(cut.surfaceArea, 4, accuracy: 1e-5)
            XCTAssertEqual(cut.faceClasses.count, cut.triangleCount)
            for i in 0..<cut.vertexCount { XCTAssertEqual(cut.vertex(i).zUp.x, 2, accuracy: 1.00001) }
            XCTAssertGreaterThan(cut.vertexNormals()[1], 0.9, "faces keep their side")
        }
        XCTAssertTrue(floor.inside(ScanRegion(highest: -1)).isEmpty)
        XCTAssertEqual(floor.inside(ScanRegion(lowest: -1)).surfaceArea, 100, accuracy: 1e-3)
        XCTAssertEqual(floor.inside(ScanRegion(lowest: -1)).vertexCount, 4)
        floor.indices += [9, 9, 9]
        XCTAssertEqual(floor.inside(box).surfaceArea, 4, accuracy: 1e-5, "broken triangles are skipped")
        // An L-shaped area is not cut, only sorted by the middle of each triangle.
        let l = ScanRegion(outline: [PlanPoint(-9, -9), PlanPoint(9, -9), PlanPoint(9, 9), PlanPoint(8, 9), PlanPoint(8, -8), PlanPoint(-9, -8)])
        XCTAssertTrue(floor.inside(l).isEmpty)
    }
}
