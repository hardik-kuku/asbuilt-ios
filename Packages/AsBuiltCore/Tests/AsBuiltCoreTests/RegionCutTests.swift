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
        func wall(_ x: Double, _ l: Double, height: Double = 1.4) -> BoxElement {
            BoxElement(kind: .wall, name: "\(x)", center: Vec3(x, 0, height / 2), xAxis: Vec3(1, 0, 0), length: l, height: height, thickness: 0.1)
        }
        let got = BoxElement.inside([wall(2, 1), wall(2.5, 2), wall(8, 2), wall(3.5, 2)], box)
        XCTAssertEqual(got.map(\.name), ["2.0", "2.5"])
        XCTAssertNil(got[0].confidence)
        XCTAssertEqual(got[1].confidence, "goes on beyond the scan area")
        XCTAssertEqual(got[1].length, 2, "a measured size is never changed")
        let high = BoxElement.inside([wall(2, 1, height: 2)], box)
        XCTAssertEqual(high.first?.confidence, "goes on beyond the scan area", "also upwards")
        XCTAssertEqual(high.first?.height, 2)
    }

    /// One room of a larger floor: its own floor and the walls along it stay, also when most of them lies elsewhere.
    func testLongWallsAndFloorsOfTheAreaStay() {
        func element(_ name: String, _ kind: BoxElement.Kind, from a: Vec3, to b: Vec3, turned: Bool = false) -> BoxElement {
            let s = b - a, x = turned ? Vec3(0, 1, 0) : Vec3(1, 0, 0)
            return BoxElement(kind: kind, name: name, center: (a + b) / 2, xAxis: x, length: turned ? s.y : s.x, height: s.z, thickness: turned ? s.x : s.y)
        }
        let own = [element("floor in the corner", .slab, from: Vec3(0, 0, -0.2), to: Vec3(20, 20, 0)),
                   element("floor across", .slab, from: Vec3(1, -4, -0.2), to: Vec3(4, 16, 0)),
                   element("long wall", .wall, from: Vec3(0, 1.1, 0), to: Vec3(20, 1.3, 3)),
                   element("long wall across", .wall, from: Vec3(3.7, -9, 0), to: Vec3(3.9, 9, 3), turned: true),
                   element("pipe", .pipe, from: Vec3(-20, 2, 2.5), to: Vec3(20, 2.1, 2.6)),
                   element("flat wall", .wall, from: Vec3(1.5, 2, 0), to: Vec3(3, 2, 3))]
        let next = [element("next floor", .slab, from: Vec3(0, 3.7, -0.2), to: Vec3(5, 14, 0)),
                    element("end of a wall", .wall, from: Vec3(3.2, 2, 0), to: Vec3(12, 2.2, 3)),
                    element("floor above", .slab, from: Vec3(0, 0, 2.95), to: Vec3(20, 20, 6))]
        let away = element("away", .wall, from: Vec3(5, 2, 0), to: Vec3(9, 2.2, 3))
        var region = ScanRegion(outline: [PlanPoint(1, 1), PlanPoint(4, 1), PlanPoint(4, 4), PlanPoint(1, 4)], lowest: -0.5, highest: 3.2)
        for angle in [0.0, 0.5, 2.0] {
            func turn(_ x: Double, _ y: Double) -> PlanPoint { PlanPoint(x * cos(angle) - y * sin(angle), x * sin(angle) + y * cos(angle)) }
            func turned(_ e: BoxElement) -> BoxElement {
                var out = e
                let c = turn(e.center.x, e.center.y), x = turn(e.xAxis.x, e.xAxis.y)
                out.center = Vec3(c.x, c.y, e.center.z)
                out.xAxis = Vec3(x.x, x.y, 0)
                return out
            }
            region.outline = [turn(1, 1), turn(4, 1), turn(4, 4), turn(1, 4)]
            let all = (own + next + [away]).map(turned), kept = BoxElement.inside(all, region)
            XCTAssertEqual(kept.map(\.name), own.map(\.name), "\(angle)")
            XCTAssertEqual(kept.map(\.length), own.map(\.length), "a measured size is never changed")
            XCTAssertEqual(kept.filter { $0.confidence == nil }.map(\.name), ["flat wall"], "\(angle)")
            XCTAssertEqual(BoxElement.crossing(all, region).map(\.name), next.map(\.name), "\(angle)")
        }
        XCTAssertTrue(BoxElement.crossing(own, nil).isEmpty)
        let nothing = ScanRegion(lowest: 1, highest: 0)
        XCTAssertTrue(BoxElement.inside(own, nothing).isEmpty && BoxElement.crossing(own, nothing).isEmpty)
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
