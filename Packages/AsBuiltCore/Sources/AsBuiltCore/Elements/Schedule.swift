import Foundation

/// A list of elements or rooms with one value per cell. A size that was not measured is an empty cell; the notes say why.
public struct ScheduleTable: Sendable {
    public enum Cell: Hashable, Sendable {
        case text(String)
        /// A value with the number of decimals it is shown with.
        case number(Double, decimals: Int)
        case empty
    }

    public let title: String
    public let columns: [String]
    public let rows: [[Cell]]

    /// For Excel and other programs: RFC 4180, UTF-8 with byte order mark, decimal point.
    public func csv(separator: String = ",") -> Data {
        func quoted(_ s: String) -> String {
            // A text that begins like a formula would be run by Excel.
            let safe = s.first.map { "=+-@\t\r".contains($0) } == true ? "'" + s : s
            let special = safe.contains(separator) || safe.contains("\"") || safe.contains("\n") || safe.contains("\r")
            return special ? "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : safe
        }
        func value(_ c: Cell) -> String {
            switch c {
            case .text(let s): return quoted(s)
            case .number(let v, let decimals): return Self.format(v, decimals)
            case .empty: return ""
            }
        }
        let lines = [columns.map(quoted)] + rows.map { $0.map(value) }
        return Data(("\u{FEFF}" + lines.map { $0.joined(separator: separator) + "\r\n" }.joined()).utf8)
    }

    static func format(_ v: Double, _ decimals: Int) -> String {
        String(format: "%.\(max(0, decimals))f", locale: Locale(identifier: "en_US_POSIX"), v)
    }
}

/// Room, door, window and element lists.
public enum Schedule {
    public enum Units: Sendable { case metric, imperial }

    /// Only lists that have rows. Elements the user left out are not listed.
    public static func tables(elements all: [BoxElement], rooms: [RoomSpace] = [], units: Units = .metric) -> [ScheduleTable] {
        let elements = all.filter { !$0.isLeftOut && $0.isValid }.map(\.asRiser)
        let walls = elements.filter { $0.kind == .wall }
        let floor = rooms.map(\.floor).min() ?? walls.map(\.bottom).min()
        let u = Measures(units)
        var out: [ScheduleTable] = []

        if !rooms.isEmpty {
            out.append(ScheduleTable(title: "Rooms", columns: ["Room", "Area (\(u.area))", "Perimeter (\(u.level))", "Ceiling height (\(u.level))", "Volume (\(u.volume))", "Notes"],
                rows: rooms.map { r in
                    [.text(r.name), u.square(r.area), u.elevation(r.perimeter), u.elevation(r.height), u.cubic(r.volume),
                     .text([r.details?.note, r.confidence].compactMap { $0 }.joined(separator: "; "))]
                }))
        }
        let groups: [(String, [BoxElement.Kind])] = [
            ("Walls", [.wall]), ("Doors", [.door]), ("Windows", [.window]), ("Openings", [.opening]), ("Columns", [.column]), ("Beams", [.beam]),
            ("Slabs", [.slab]), ("Pipes, ducts and trays", [.duct, .pipe, .cableTray]), ("Equipment", [.equipment, .fireProtection]), ("Furniture and objects", [.object])
        ]
        for (title, kinds) in groups {
            let list = elements.filter { kinds.contains($0.kind) }
            if !list.isEmpty { out.append(table(title, list, walls: walls, floor: floor, u)) }
        }
        let names = Dictionary(grouping: elements) { ElementType.of($0).title }
        if !names.isEmpty {
            let rows = names.sorted { $0.key < $1.key }.map { (name, list) -> [ScheduleTable.Cell] in
                let runs = list.filter { $0.kind.isRun || $0.kind == .wall }
                return [.text(name), .number(Double(list.count), decimals: 0),
                        .number(Double(list.filter { $0.review == .confirmed }.count), decimals: 0),
                        runs.isEmpty ? .empty : u.elevation(runs.reduce(0.0) { $0 + $1.length })]
            }
            out.append(ScheduleTable(title: "Summary", columns: ["Type", "Count", "Confirmed by a person", "Total length (\(u.level))"], rows: rows))
        }
        return out
    }

    private static func table(_ title: String, _ list: [BoxElement], walls: [BoxElement], floor: Double?, _ u: Measures) -> ScheduleTable {
        let isFitting = ["Doors", "Windows", "Openings"].contains(title), isRun = list.allSatisfy { $0.kind.isRun }
        let hasRound = list.contains(where: \.isRound)
        let sample = list.first { !$0.isRound } ?? list[0]
        let sizes = ElementSize.fields(for: list.contains { !$0.isRound } ? sample : list[0]).filter { $0.field != .diameter }
        var columns = ["Mark", "Name", "Type"] + sizes.map { "\($0.title) (\(u.size))" }
        if hasRound { columns.append("Diameter (\(u.size))") }
        if isFitting { columns += ["Sill above floor (\(u.size))", "In wall"] }
        else if isRun { columns += ["Start above floor (\(u.level))", "End above floor (\(u.level))", "Slope (%)"] }
        else { columns += ["Bottom above floor (\(u.level))"] }
        columns += ["Level", "Material", "System", "Condition", "Checked", "Notes"]

        let rows = list.map { (e: BoxElement) -> [ScheduleTable.Cell] in
            var row: [ScheduleTable.Cell] = [text(e.details?.mark), .text(e.name), .text(ElementType.of(e).title)]
            for s in sizes {
                let isShown = ElementSize.fields(for: e).contains { $0.field == s.field }
                let isKnown = s.field != .thickness || !e.isThicknessAssumed
                row.append(isShown && isKnown && e[s.field] > 0 ? u.small(e[s.field]) : .empty)
            }
            if hasRound { row.append(e.isRound ? u.small(e[.diameter]) : .empty) }
            func above(_ z: Double) -> Double? { floor.map { z - $0 } }
            if isFitting {
                row.append(above(e.bottom).map(u.small) ?? .empty)
                row.append(text(PlanTools.hostWall(of: e, among: walls).map { walls[$0.index].name }))
            } else if isRun {
                row += [u.elevation(above(e.axisStart.z)), u.elevation(above(e.axisEnd.z)), e.slope.map { .number($0 * 100, decimals: 1) } ?? .text("vertical")]
            } else {
                row.append(u.elevation(above(e.bottom)))
            }
            let d = e.details
            row += [text(d?.level), text(d?.material), text(d?.system), text(d?.condition), .text(checked(e))]
            var notes = [d?.note, e.confidence].compactMap { $0 }.filter { !$0.isEmpty }
            if e.isThicknessAssumed, sizes.contains(where: { $0.field == .thickness }) { notes.append("\(e.kind == .wall ? "thickness" : "depth") not measured") }
            row.append(.text(notes.joined(separator: "; ")))
            return row
        }
        // Columns nobody filled in only make the list harder to read.
        let optional: Set<String> = ["Mark", "Level", "Material", "System", "Condition"]
        let kept = columns.indices.filter { k in !optional.contains(columns[k]) || rows.contains { $0[k] != .empty } }
        return ScheduleTable(title: title, columns: kept.map { columns[$0] }, rows: rows.map { r in kept.map { r[$0] } })
    }

    private static func text(_ s: String?) -> ScheduleTable.Cell { s.map { $0.isEmpty ? .empty : .text($0) } ?? .empty }

    private static func checked(_ e: BoxElement) -> String {
        if e.review == .confirmed { return "confirmed by a person" }
        if e.origin == .manual || e.confidence?.contains("Manual entry") == true { return "typed in" }
        return "not checked"
    }

    /// Whole millimetres or hundredths of an inch: finer than the scan, and no false precision beyond that.
    private struct Measures {
        let size: String, level: String, area: String, volume: String
        private let imperial: Bool

        init(_ u: Units) {
            imperial = u == .imperial
            (size, level, area, volume) = imperial ? ("in", "ft", "ft²", "ft³") : ("mm", "m", "m²", "m³")
        }

        func small(_ m: Double) -> ScheduleTable.Cell { imperial ? .number(m / 0.0254, decimals: 2) : .number((m * 1000).rounded(), decimals: 0) }
        func elevation(_ m: Double?) -> ScheduleTable.Cell { m.map { .number(imperial ? $0 / 0.3048 : $0, decimals: imperial ? 2 : 3) } ?? .empty }
        func square(_ v: Double) -> ScheduleTable.Cell { .number(imperial ? v / 0.09290304 : v, decimals: 2) }
        func cubic(_ v: Double?) -> ScheduleTable.Cell { v.map { .number(imperial ? $0 / 0.028316846592 : $0, decimals: 2) } ?? .empty }
    }
}

/// Writes lists as an Excel workbook, one sheet per list.
public enum Workbook {
    public static func write(_ tables: [ScheduleTable], title: String, to url: URL) throws {
        guard !tables.isEmpty else { throw FormatError.empty("element list") }
        let zip = try ZipWriter(url: url)
        for part in parts(tables, title: title) { try zip.add(Data(part.xml.utf8), as: part.path) }
        try zip.finish()
    }

    static func parts(_ tables: [ScheduleTable], title: String) -> [(path: String, xml: String)] {
        let head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main", office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let package = "http://schemas.openxmlformats.org/package/2006", type = "application/vnd.openxmlformats-officedocument.spreadsheetml"
        let names = sheetNames(tables.map(\.title)), ids = Array(1...tables.count)
        var out: [(path: String, xml: String)] = []
        out.append(("[Content_Types].xml", head + "<Types xmlns=\"\(package)/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"\(type).sheet.main+xml\"/><Override PartName=\"/xl/styles.xml\" ContentType=\"\(type).styles+xml\"/><Override PartName=\"/docProps/core.xml\" ContentType=\"application/vnd.openxmlformats-package.core-properties+xml\"/>"
            + ids.map { "<Override PartName=\"/xl/worksheets/sheet\($0).xml\" ContentType=\"\(type).worksheet+xml\"/>" }.joined() + "</Types>"))
        out.append(("_rels/.rels", head + "<Relationships xmlns=\"\(package)/relationships\"><Relationship Id=\"rId1\" Type=\"\(office)/officeDocument\" Target=\"xl/workbook.xml\"/><Relationship Id=\"rId2\" Type=\"\(package)/relationships/metadata/core-properties\" Target=\"docProps/core.xml\"/></Relationships>"))
        out.append(("docProps/core.xml", head + "<cp:coreProperties xmlns:cp=\"\(package)/metadata/core-properties\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><dc:title>\(escaped(title))</dc:title><dc:creator>Enhcept AsBuilt</dc:creator></cp:coreProperties>"))
        out.append(("xl/workbook.xml", head + "<workbook xmlns=\"\(main)\" xmlns:r=\"\(office)\"><sheets>"
            + ids.map { "<sheet name=\"\(escaped(names[$0 - 1]))\" sheetId=\"\($0)\" r:id=\"rId\($0)\"/>" }.joined() + "</sheets></workbook>"))
        out.append(("xl/_rels/workbook.xml.rels", head + "<Relationships xmlns=\"\(package)/relationships\">"
            + ids.map { "<Relationship Id=\"rId\($0)\" Type=\"\(office)/worksheet\" Target=\"worksheets/sheet\($0).xml\"/>" }.joined()
            + "<Relationship Id=\"rId\(tables.count + 1)\" Type=\"\(office)/styles\" Target=\"styles.xml\"/></Relationships>"))
        // Style 0 text, 1 heading, 2... numbers with 0, 1, 2 and 3 decimals.
        let formats = ["0", "0.0", "0.00", "0.000"]
        out.append(("xl/styles.xml", head + "<styleSheet xmlns=\"\(main)\"><numFmts count=\"4\">" + formats.enumerated().map { "<numFmt numFmtId=\"\(170 + $0.offset)\" formatCode=\"\($0.element)\"/>" }.joined()
            + "</numFmts><fonts count=\"2\"><font><sz val=\"11\"/><name val=\"Calibri\"/></font><font><b/><sz val=\"11\"/><name val=\"Calibri\"/></font></fonts><fills count=\"2\"><fill><patternFill patternType=\"none\"/></fill><fill><patternFill patternType=\"gray125\"/></fill></fills><borders count=\"1\"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs><cellXfs count=\"6\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\"/><xf numFmtId=\"0\" fontId=\"1\" fillId=\"0\" borderId=\"0\" xfId=\"0\" applyFont=\"1\"/>"
            + formats.indices.map { "<xf numFmtId=\"\(170 + $0)\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\" applyNumberFormat=\"1\"/>" }.joined() + "</cellXfs><cellStyles count=\"1\"><cellStyle name=\"Normal\" xfId=\"0\" builtinId=\"0\"/></cellStyles></styleSheet>"))
        for (k, t) in tables.enumerated() { out.append(("xl/worksheets/sheet\(k + 1).xml", head + sheet(t, main))) }
        return out
    }

    private static func sheet(_ t: ScheduleTable, _ namespace: String) -> String {
        func text(_ s: String, _ ref: String, _ style: Int) -> String {
            "<c r=\"\(ref)\" s=\"\(style)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(escaped(String(s.prefix(32_000))))</t></is></c>"
        }
        var xml = "<worksheet xmlns=\"\(namespace)\"><sheetViews><sheetView workbookViewId=\"0\"><pane ySplit=\"1\" topLeftCell=\"A2\" activePane=\"bottomLeft\" state=\"frozen\"/></sheetView></sheetViews><cols>"
        for (c, title) in t.columns.enumerated() {
            var longest = title.count
            for r in t.rows { if case .text(let s) = r[c] { longest = max(longest, s.count) } }
            xml += "<col min=\"\(c + 1)\" max=\"\(c + 1)\" width=\"\(min(60, max(8, longest + 2)))\" customWidth=\"1\"/>"
        }
        xml += "</cols><sheetData><row r=\"1\">" + t.columns.enumerated().map { text($0.element, "\(letters($0.offset))1", 1) }.joined() + "</row>"
        for (r, row) in t.rows.enumerated() {
            xml += "<row r=\"\(r + 2)\">"
            for (c, cell) in row.enumerated() {
                let ref = "\(letters(c))\(r + 2)"
                switch cell {
                case .text(let s) where !s.isEmpty: xml += text(s, ref, 0)
                case .number(let v, let d) where v.isFinite: xml += "<c r=\"\(ref)\" s=\"\(2 + min(3, max(0, d)))\"><v>\(ScheduleTable.format(v, d))</v></c>"
                default: break
                }
            }
            xml += "</row>"
        }
        return xml + "</sheetData></worksheet>"
    }

    /// A, B ... Z, AA, AB ...
    static func letters(_ column: Int) -> String {
        var n = column + 1, out = ""
        while n > 0 {
            out = String(UnicodeScalar(UInt8(65 + (n - 1) % 26))) + out
            n = (n - 1) / 26
        }
        return out
    }

    /// Excel allows 31 characters, none of : \ / ? * [ ], and no name twice.
    static func sheetNames(_ titles: [String]) -> [String] {
        var used = Set<String>()
        return titles.map { title in
            var base = String(title.map { ":\\/?*[]'".contains($0) ? " " : $0 }.prefix(31)).trimmingCharacters(in: .whitespaces)
            if base.isEmpty { base = "Sheet" }
            var name = base, k = 2
            while !used.insert(name.lowercased()).inserted {
                name = String(base.prefix(27)) + " \(k)"
                k += 1
            }
            return name
        }
    }

    static func escaped(_ s: String) -> String {
        var out = ""
        for u in s.unicodeScalars {
            switch u {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            // Other control characters are not allowed in XML and would make Excel refuse the file.
            default: if u.value >= 32 && u.value != 0xFFFE && u.value != 0xFFFF || u == "\n" || u == "\t" { out.unicodeScalars.append(u) }
            }
        }
        return out
    }
}
