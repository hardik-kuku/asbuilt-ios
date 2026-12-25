import Foundation
import XCTest
@testable import AsBuiltCore

/// The element model: shape in space, types, sizes and identity.
final class ElementTests: XCTestCase {
    private func pipe(length: Double = 3, height: Double = 0.1, thickness: Double = 0.1, pitch: Double? = nil) -> BoxElement {
        BoxElement(kind: .pipe, name: "Pipe 1", center: Vec3(1, 2, 1.5), xAxis: Vec3(0.6, 0.8, 0), length: length, height: height,
                   thickness: thickness, pitch: pitch)
    }

    private func assertNear(_ a: Vec3, _ b: Vec3, _ line: UInt = #line) {
        XCTAssertLessThan((a - b).length, 1e-9, "\(a) is not \(b)", line: line)
    }

    func testLevelElementsKeepTheirOldShape() {
        let beam = BoxElement(kind: .beam, name: "B", center: Vec3(2, 0, 2.8), xAxis: Vec3(1, 0, 0), length: 4, height: 0.4, thickness: 0.3)
        assertNear(beam.axis, beam.xAxis)
        assertNear(beam.up, Vec3(0, 0, 1))
        assertNear(beam.axisStart, beam.planStart)
        XCTAssertEqual(beam.top, 3.0, accuracy: 1e-12)
        XCTAssertEqual(beam.bottom, 2.6, accuracy: 1e-12)
        XCTAssertEqual(beam.slope, 0)
        XCTAssertEqual(beam.volume, 0.48, accuracy: 1e-12)
        let outline = beam.planOutline()
        XCTAssertEqual(outline.count, 4)
        XCTAssertEqual(outline.map(\.x).max() ?? 0, 4, accuracy: 1e-12)
        XCTAssertEqual(outline.map(\.y).max() ?? 0, 0.15, accuracy: 1e-12)
        XCTAssertEqual(beam.corners.count, 8)
        XCTAssertEqual(beam.corners.map(\.z).min() ?? 0, 2.6, accuracy: 1e-12)
    }

    func testRiserAndSlopingPipe() {
        let riser = pipe(pitch: 90)
        assertNear(riser.axisStart, Vec3(1, 2, 0))
        assertNear(riser.axisEnd, Vec3(1, 2, 3))
        XCTAssertEqual(riser.top, 3, accuracy: 1e-9)
        XCTAssertNil(riser.slope)
        XCTAssertTrue(riser.isRound)
        let circle = riser.planOutline()
        XCTAssertEqual(circle.count, 24)
        for p in circle { XCTAssertEqual(hypot(p.x - 1, p.y - 2), 0.05, accuracy: 1e-9) }

        let drain = pipe(length: 5, pitch: atan(0.02) * 180 / Double.pi)
        XCTAssertEqual(drain.slope ?? 0, 0.02, accuracy: 1e-12)
        XCTAssertEqual(drain.axisEnd.z - drain.axisStart.z, 5 * sin(atan(0.02)), accuracy: 1e-12)
        XCTAssertEqual(drain.up.dot(drain.axis), 0, accuracy: 1e-12)
        XCTAssertEqual(drain.volume, Double.pi / 4 * 0.01 * 5, accuracy: 1e-12)
    }

    /// Earlier versions had no slope: a riser was a pipe 0.1 m long and 3 m high.
    func testOldRiserIsTheSameBoxDescribedAsARun() {
        let typed = pipe(length: 0.1, height: 3)
        let riser = typed.asRiser
        XCTAssertEqual(riser.length, 3)
        XCTAssertEqual(riser.pitch, 90)
        XCTAssertTrue(riser.isRound)
        let before = Bounds(typed.corners), after = Bounds(riser.corners)
        assertNear(before.low, after.low)
        assertNear(before.high, after.high)
        XCTAssertEqual(pipe().asRiser, pipe(), "a level pipe stays as it is")
    }

    func testRoundColumn() {
        var e = BoxElement(kind: .column, name: "C", center: Vec3(0, 0, 1.5), xAxis: Vec3(1, 0, 0), length: 0.4, height: 3, thickness: 0.4)
        XCTAssertFalse(e.isRound, "older columns are rectangular")
        e.section = .round
        XCTAssertEqual(e.volume, Double.pi * 0.04 * 3, accuracy: 1e-12)
        XCTAssertEqual(e.planOutline().count, 24)
        XCTAssertEqual(ElementSize.fields(for: e).map(\.title), ["Height", "Diameter"])
        e[.diameter] = 0.5
        XCTAssertEqual(e.length, 0.5)
        XCTAssertEqual(e.thickness, 0.5)
        XCTAssertEqual(e.height, 3)
    }

    func testSizesHaveTheNamesPeopleUse() {
        func titles(_ kind: BoxElement.Kind) -> [String] {
            let e = BoxElement(kind: kind, name: "", center: .zero, xAxis: Vec3(1, 0, 0), length: 1, height: 2, thickness: 3)
            return ElementSize.fields(for: e).map { "\($0.title) \(e[$0.field])" }
        }
        XCTAssertEqual(titles(.slab), ["Length 1.0", "Width 3.0", "Thickness 2.0"])
        XCTAssertEqual(titles(.column), ["Height 2.0", "Width 1.0", "Depth 3.0"])
        XCTAssertEqual(titles(.beam), ["Length 1.0", "Width 3.0", "Depth 2.0"])
        for kind in BoxElement.Kind.allCases { XCTAssertGreaterThanOrEqual(titles(kind).count, 2) }
    }

    func testTypesAreCompleteAndUnique() {
        XCTAssertEqual(Set(ElementType.all.map(\.key)).count, ElementType.all.count)
        XCTAssertEqual(Set(ElementType.all.map(\.title)).count, ElementType.all.count)
        for kind in BoxElement.Kind.allCases { XCTAssertEqual(ElementType.plain(kind).key, kind.rawValue) }
        for t in ElementType.all {
            XCTAssertTrue(t.ifc.hasPrefix("IFC") && t.ifc == t.ifc.uppercased(), t.key)
            XCTAssertTrue(t.layer.contains("-"), t.key)
        }
        // Names that RoomPlan gives furniture and fixtures.
        for name in ["storage", "refrigerator", "stove", "bed", "sink", "washerDryer", "toilet", "bathtub", "oven", "dishwasher",
                     "table", "sofa", "chair", "fireplace", "television", "stairs"] {
            let e = BoxElement(kind: .object, name: name, center: .zero, xAxis: Vec3(1, 0, 0), length: 1, height: 1, thickness: 1, category: name)
            XCTAssertEqual(ElementType.of(e).key, name)
        }
    }

    func testChangingTheType() throws {
        let types = Dictionary(uniqueKeysWithValues: ElementType.all.map { ($0.key, $0) })
        let duct = BoxElement(kind: .object, name: "X", center: .zero, xAxis: Vec3(1, 0, 0), length: 4, height: 0.3, thickness: 0.3, category: "unclassified shape")
            .changed(to: try XCTUnwrap(types["roundDuct"]))
        XCTAssertEqual(duct.kind, .duct)
        XCTAssertEqual(duct.category, "roundDuct")
        XCTAssertTrue(duct.isRound)
        let beam = duct.changed(to: try XCTUnwrap(types["beam"]))
        XCTAssertNil(beam.category, "plain types stay readable for older versions")
        XCTAssertEqual(ElementType.of(beam).title, "Beam")
        var sloping = duct
        sloping.pitch = 5
        XCTAssertEqual(sloping.changed(to: try XCTUnwrap(types["conduit"])).pitch, 5)
        XCTAssertNil(sloping.changed(to: try XCTUnwrap(types["column"])).pitch)
        XCTAssertEqual(ElementType.of(BoxElement(kind: .object, name: "", center: .zero, xAxis: .zero, length: 1, height: 1, thickness: 1,
                                                 category: "something new")).key, "object")
    }

    func testIDsStayTheSameAndAreUnique() {
        let twice = [pipe(), pipe(), pipe(length: 4)]
        let a = BoxElement.withIDs(twice), b = BoxElement.withIDs(twice)
        XCTAssertEqual(a.map(\.id), b.map(\.id), "worked out from the content")
        XCTAssertEqual(Set(a.compactMap(\.id)).count, 3)
        XCTAssertEqual(BoxElement.withIDs(a), a)
        var renamed = a
        renamed[0].name = "Riser"
        XCTAssertEqual(BoxElement.withIDs(renamed)[0].id, a[0].id, "an ID does not change with the name")
    }

    func testNewFieldsRoundTripAndUnusableSizesAreFound() throws {
        var e = pipe(pitch: 12)
        e.id = UUID()
        e.origin = .detected
        e.review = .leftOut
        e.details = ElementDetails(mark: "P1", level: "Ground floor", material: "Copper", system: "Chilled water", condition: "Good", note: "x", photos: ["a.jpg"])
        XCTAssertEqual(try JSONDecoder().decode(BoxElement.self, from: JSONEncoder().encode(e)), e)
        XCTAssertTrue(e.isLeftOut)
        XCTAssertFalse(e.details?.isEmpty ?? true)
        XCTAssertTrue(ElementDetails(note: "").isEmpty)
        XCTAssertTrue(e.isValid)
        for bad in [Double.nan, .infinity, 0, -1] {
            var broken = e
            broken.length = bad
            XCTAssertFalse(broken.isValid)
        }
    }

    // MARK: Rooms

    /// An L of 6 x 4 m with a 2 x 2 m corner missing, far from the origin and listed clockwise.
    func testRoomSizes() throws {
        let corners = [(0.0, 0.0), (0, 4), (4, 4), (4, 2), (6, 2), (6, 0)].map { PlanPoint($0.0 + 50_000, $0.1 - 20_000) }
        var room = RoomSpace(name: "Office", outline: corners, floor: -1.4, ceiling: 1.6)
        XCTAssertEqual(room.area, 20, accuracy: 1e-6)
        XCTAssertGreaterThan(PlanPolygon.signedArea(room.outline), 0, "stored counter-clockwise")
        XCTAssertEqual(room.perimeter, 20, accuracy: 1e-6)
        XCTAssertEqual(room.height ?? 0, 3, accuracy: 1e-12)
        XCTAssertEqual(room.volume ?? 0, 60, accuracy: 1e-5)
        XCTAssertTrue(PlanPolygon.contains(room.outline, room.labelPoint.x, room.labelPoint.y))
        XCTAssertFalse(PlanPolygon.contains(room.outline, 50_005, -19_997), "the missing corner")
        XCTAssertEqual(try JSONDecoder().decode(RoomSpace.self, from: JSONEncoder().encode(room)), room)
        room.ceiling = nil
        XCTAssertNil(room.volume, "a height that was not scanned gives no volume")
        XCTAssertEqual(RoomSpace(name: "", outline: [], floor: 0).area, 0)
        XCTAssertEqual(RoomSpace(name: "", outline: [PlanPoint(1, 1)], floor: 0).labelPoint, PlanPoint(1, 1))
    }
}
