import Foundation
import XCTest
@testable import AsBuiltCore

final class FoundElementsTests: XCTestCase {
    private func found(_ kind: BoxElement.Kind, _ center: Vec3, along: Vec3 = Vec3(1, 0, 0), _ length: Double, _ height: Double, _ thickness: Double,
                       round: Bool = false, remarks: [ElementDetector.Remark] = []) -> ElementDetector.Element {
        ElementDetector.Element(kind: kind, isRound: round, center: center, xAxis: along, length: length, height: height, thickness: thickness,
                                facesSeen: nil, seenShare: nil, pointCount: 500, remarks: remarks)
    }
    private func element(_ kind: BoxElement.Kind, _ name: String, _ center: Vec3, along: Vec3 = Vec3(1, 0, 0), _ length: Double, _ height: Double,
                         _ thickness: Double, origin: BoxElement.Origin?) -> BoxElement {
        BoxElement(kind: kind, name: name, center: center, xAxis: along, length: length, height: height, thickness: thickness, origin: origin)
    }

    func testNewElementsAreAddedAndWait() {
        let wall = element(.wall, "Wall 1", Vec3(2, 0, 1.4), 4, 2.8, 0.1, origin: .roomScan)
        let list = BoxElement.adding([found(.beam, Vec3(2, 1.5, 2.6), 4, 0.45, 0.23, remarks: [.oneSideSeen]),
                                      found(.beam, Vec3(2, 3.5, 2.6), 4, 0.45, 0.23),
                                      found(.column, Vec3(4, 3, 1.4), 0.3, 2.8, 0.3, round: true)], to: [wall])
        XCTAssertEqual(list.count, 4)
        XCTAssertEqual(list[0].length, 4)
        XCTAssertFalse(list[0].isWaiting)
        XCTAssertTrue(list.dropFirst().allSatisfy { $0.isWaiting })
        XCTAssertEqual(Set(list.map(\.name)).count, 4)
        XCTAssertEqual(list[1].thickness, 0.23)
        XCTAssertEqual(list[1].confidence, ElementDetector.Remark.oneSideSeen.text)
        XCTAssertTrue(list[3].isRound)
    }

    func testTheSameElementIsNotAddedTwice() {
        let list = [element(.wall, "Wall 1", Vec3(2, 0, 1.4), 4, 2.8, 0, origin: .roomScan),
                    element(.beam, "B1", Vec3(2, 1.5, 2.6), 4, 0.45, 0.23, origin: .manual)]
        let again = [found(.wall, Vec3(2.1, 0.06, 1.4), along: Vec3(-1, 0, 0), 3.6, 2.7, 0.15), // from the other end, 6 cm beside
                     found(.beam, Vec3(1, 1.52, 2.58), 2, 0.4, 0.25),                          // half of the beam
                     found(.duct, Vec3(2, 1.5, 2.6), 4, 0.45, 0.23)]                           // taken for a duct
        XCTAssertEqual(BoxElement.adding(again, to: list).map(\.name), ["Wall 1", "B1"])
        // A second run over its own result adds nothing.
        let first = BoxElement.adding(again + [found(.column, Vec3(9, 9, 1.4), 0.3, 2.8, 0.3)], to: [])
        XCTAssertEqual(BoxElement.adding(again + [found(.column, Vec3(9, 9, 1.4), 0.3, 2.8, 0.3)], to: first), first)
    }

    func testAnElementLeftOutDoesNotComeBack() {
        var out = element(.column, "Column 1", Vec3(0, 0, 1.4), 0.3, 2.8, 0.3, origin: .detected)
        out.review = .leftOut
        let list = BoxElement.adding([found(.column, Vec3(0.03, 0, 1.4), 0.32, 2.8, 0.3)], to: [out])
        XCTAssertEqual(list.count, 1)
        XCTAssertTrue(list[0].isLeftOut)
    }

    func testNeighboursStaySeparate() {
        let list = [element(.wall, "Wall 1", Vec3(2, 0, 1.4), 4, 2.8, 0.1, origin: .roomScan),
                    element(.beam, "B1", Vec3(2, 1.5, 2.6), 4, 0.45, 0.23, origin: .manual)]
        let new = [found(.column, Vec3(2, 0.2, 1.4), 0.3, 2.8, 0.3),                             // against the wall
                   found(.beam, Vec3(2, 2.0, 2.6), 4, 0.45, 0.23),                               // parallel, 50 cm beside
                   found(.beam, Vec3(2, 3, 2.6), along: Vec3(0, 1, 0), 3, 0.45, 0.23),          // crossing
                   found(.wall, Vec3(4, 2, 1.4), along: Vec3(0, 1, 0), 4, 2.8, 0.1)]            // round the corner
        XCTAssertEqual(BoxElement.adding(new, to: list).count, 6)
    }

    func testBrokenSizesAreNotAdded() {
        XCTAssertTrue(BoxElement.adding([found(.beam, Vec3(0, 0, Double.nan), 4, 0.4, 0.2), found(.beam, Vec3(0, 0, 2), 0, 0.4, 0.2)], to: []).isEmpty)
    }
}
