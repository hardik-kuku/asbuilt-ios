import Foundation
import XCTest
@testable import AsBuiltCore

final class ScheduleTests: XCTestCase {
    private var tables: [ScheduleTable] {
        var list = FixtureExportTests.room
        var pipe = BoxElement(kind: .pipe, name: "=1+1, \"Riser\" पाइप ø", center: Vec3(1, 1, 0), xAxis: Vec3(1, 0, 0), length: 3, height: 0.1, thickness: 0.1,
                              section: .round, pitch: 90)
        pipe.details = ElementDetails(mark: "P1", material: "Copper <A&B>")
        pipe.review = .confirmed
        var out = pipe
        out.name = "LEFT OUT"
        out.review = .leftOut
        list += [pipe, out]
        return Schedule.tables(elements: list, rooms: RoomFinder.rooms(in: list))
    }

    private func cell(_ table: String, _ row: String, _ column: String) throws -> ScheduleTable.Cell {
        let t = try XCTUnwrap(tables.first { $0.title == table }), c = try XCTUnwrap(t.columns.firstIndex(of: column), column)
        return try XCTUnwrap(t.rows.first { $0.contains(.text(row)) }, row)[c]
    }

    func testValuesAndWhatIsNotKnown() throws {
        guard case .number(let area, _) = try cell("Rooms", "Room 1", "Area (m²)") else { return XCTFail("no area") }
        XCTAssertEqual(area, 6.2 * 4.8, accuracy: 1e-6)
        XCTAssertEqual(try cell("Walls", "Wall 1", "Length (mm)"), .number(6200, decimals: 0))
        XCTAssertEqual(try cell("Walls", "Wall 1", "Thickness (mm)"), .empty, "assumed, not measured")
        XCTAssertEqual(try cell("Doors", "Door 1", "Width (mm)"), .number(900, decimals: 0))
        XCTAssertEqual(try cell("Windows", "Window 1", "Sill above floor (mm)"), .number(1000, decimals: 0))
        XCTAssertEqual(try cell("Windows", "Window 1", "In wall"), .text("Wall 2"))
        XCTAssertEqual(try cell("Beams", "Beam 1", "Width (mm)"), .number(300, decimals: 0))
        XCTAssertEqual(try cell("Slabs", "Slab 1", "Thickness (mm)"), .number(150, decimals: 0))
        XCTAssertEqual(try cell("Pipes, ducts and trays", "P1", "Diameter (mm)"), .number(100, decimals: 0))
        XCTAssertEqual(try cell("Pipes, ducts and trays", "P1", "Slope (%)"), .text("vertical"))
        XCTAssertEqual(try cell("Pipes, ducts and trays", "P1", "Checked"), .text("confirmed by a person"))
        XCTAssertFalse(tables.contains { $0.rows.contains { $0.contains(.text("LEFT OUT")) } })
        for t in tables { for r in t.rows { XCTAssertEqual(r.count, t.columns.count, t.title) } }
        XCTAssertTrue(Schedule.tables(elements: []).isEmpty)
    }

    func testCSVIsSafeForExcel() throws {
        let t = try XCTUnwrap(tables.first { $0.title.hasPrefix("Pipes") })
        let s = String(decoding: t.csv(), as: UTF8.self)
        XCTAssertTrue(s.hasPrefix("\u{FEFF}Mark,Name,Type"))
        XCTAssertTrue(s.contains("\"'=1+1, \"\"Riser\"\" पाइप ø\""), s)
    }

    func testSheetNamesAndColumns() {
        XCTAssertEqual(Workbook.letters(0), "A")
        XCTAssertEqual(Workbook.letters(27), "AB")
        XCTAssertEqual(Workbook.letters(701), "ZZ")
        let names = Workbook.sheetNames(["A/B", "a b", "", String(repeating: "x", count: 50)])
        XCTAssertEqual(Set(names.map { $0.lowercased() }).count, 4)
        XCTAssertTrue(names.allSatisfy { $0.count <= 31 && !$0.contains("/") })
    }

    func testWorkbookFile() throws {
        let dir = ProcessInfo.processInfo.environment["ASBUILT_EXPORT_FIXTURE_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let url = (dir ?? FileManager.default.temporaryDirectory).appendingPathComponent(dir == nil ? "\(UUID().uuidString).xlsx" : "room.xlsx")
        try? FileManager.default.removeItem(at: url)
        try Workbook.write(tables, title: "Test & <room>", to: url)
        XCTAssertTrue(try ZipReader(url: url).entries.contains { $0.path == "xl/workbook.xml" })
        if let dir { for t in tables { try t.csv().write(to: dir.appendingPathComponent("room_\(t.title).csv")) } } else { try FileManager.default.removeItem(at: url) }
        XCTAssertThrowsError(try Workbook.write([], title: "", to: url))
    }
}
