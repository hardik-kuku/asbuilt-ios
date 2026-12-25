import Foundation

public enum PlanTools {
    /// Placeholder thickness for walls whose far face was never observed (metres).
    public static let defaultWallThickness = 0.1
    /// Marker written into `confidence` when a thickness is a placeholder.
    public static let assumedThicknessNote = "thickness assumed"

    /// RoomPlan gives wall *faces*. A BIM wall needs thickness, so keep the scanned
    /// face exactly where it was measured and grow the wall away from the room.
    /// The added thickness is a placeholder and is marked as assumed.
    public static func solidWalls(_ elements: [BoxElement], defaultThickness: Double = defaultWallThickness) -> [BoxElement] {
        let walls = elements.filter { $0.kind == .wall }
        return elements.map { e in
            guard e.kind == .wall, e.thickness <= 0.005 else { return e }
            var w = e
            let side = roomSide(of: e, among: walls)
            w.center = e.center - e.planNormal * (side * defaultThickness / 2)
            w.thickness = defaultThickness
            w.scannedSide = side
            w.confidence = [e.confidence, "Wall \(assumedThicknessNote) (\(defaultThickness) m); only the room-side face was scanned"]
                .compactMap { $0 }.joined(separator: "; ")
            return w
        }
    }

    /// The side of a wall on which the room lies: 1 along `planNormal`, -1 against it.
    /// Seen from inside a room a line of sight crosses the other walls an odd number of times, from outside an even
    /// number. Several lines vote, because walls do not always meet exactly. This also works for an L-shaped room,
    /// where the middle of all walls can lie on the wrong side of a wall.
    static func roomSide(of e: BoxElement, among walls: [BoxElement]) -> Double {
        func votes(_ side: Double) -> Int {
            let n = e.planNormal * side, u = e.xAxis, start = e.center + n * 0.02
            return [-0.9, -0.4, 0, 0.4, 0.9].filter { lean in
                let ray = n + u * lean
                let crossed = walls.filter { $0 != e && crosses($0, from: start, along: ray) }
                return crossed.count % 2 == 1
            }.count
        }
        let along = votes(1), against = votes(-1)
        return along == against ? middleSide(of: e, among: walls) : along > against ? 1 : -1
    }

    /// The side toward the middle of all walls.
    private static func middleSide(of e: BoxElement, among walls: [BoxElement]) -> Double {
        guard !walls.isEmpty else { return -1 }
        let middle = walls.reduce(Vec3.zero) { $0 + $1.center } / Double(walls.count)
        return e.planNormal.dot(Vec3(middle.x - e.center.x, middle.y - e.center.y, 0)) > 0 ? 1 : -1
    }

    /// Does the wall's footprint cross a ray in plan?
    private static func crosses(_ wall: BoxElement, from p: Vec3, along ray: Vec3) -> Bool {
        let a = wall.planStart - p, b = wall.planEnd - p
        let sideA = ray.x * a.y - ray.y * a.x, sideB = ray.x * b.y - ray.y * b.x
        guard (sideA > 0) != (sideB > 0) else { return false }
        let hit = a + (b - a) * (sideA / (sideA - sideB))
        return hit.x * ray.x + hit.y * ray.y > 0
    }

    /// Side of the centre plane with the scanned face: 1 along `planNormal`, -1 against it.
    public static func scannedSide(of e: BoxElement, among elements: [BoxElement]) -> Double {
        e.scannedSide ?? middleSide(of: e, among: elements.filter { $0.kind == .wall })
    }

    /// The wall a door, window or opening lies in: nearly parallel, close to the wall's middle plane and within its
    /// length. `along` and `across` are measured from the wall's centre, along its axis and its normal.
    static func hostWall(of e: BoxElement, among elements: [BoxElement]) -> (index: Int, along: Double, across: Double)? {
        let own = Vec3(e.xAxis.x, e.xAxis.y, 0).normalized
        var best: (index: Int, along: Double, across: Double)?
        for (i, wall) in elements.enumerated() where wall.kind == .wall {
            let axis = Vec3(wall.xAxis.x, wall.xAxis.y, 0).normalized
            let v = e.center - wall.center
            let along = v.x * axis.x + v.y * axis.y, across = -v.x * axis.y + v.y * axis.x
            let thickness = wall.thickness > 0.005 ? wall.thickness : defaultWallThickness
            guard abs(axis.dot(own)) >= 0.985, abs(across) <= thickness / 2 + 0.25, abs(along) <= wall.length / 2 else { continue }
            if let b = best, abs(across) >= abs(b.across) { continue }
            best = (index: i, along: along, across: across)
        }
        return best
    }

    /// The same element with another thickness. The scanned face of a wall stays where it was measured, so the
    /// room keeps its size and the wall grows or shrinks on the side that was not seen.
    public static func withThickness(_ thickness: Double, _ e: BoxElement, among elements: [BoxElement]) -> BoxElement {
        var out = e
        out.thickness = thickness
        guard e.kind == .wall, thickness.isFinite, thickness >= 0 else { return out }
        let side = scannedSide(of: e, among: elements)
        out.center = e.center + e.planNormal * (side * (e.thickness - thickness) / 2)
        out.scannedSide = side
        return out
    }
}

/// ASCII R2000 DXF writer with explicit metre units for insertion into CAD drawings.
public struct DXFWriter {
    private var lines: [String] = []
    private var layerHandles: [String: Int] = [:]
    private var nextHandle = 0x1000

    public init() {}

    private func f(_ v: Double) -> String { String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), v) }

    private mutating func entity(_ type: String, layer: String, color: Int) -> [String] {
        // The bundled empty R2000 database has model-space block record handle 17.
        if layer != "0", layer.caseInsensitiveCompare("Defpoints") != .orderedSame, layerHandles[layer] == nil {
            layerHandles[layer] = nextHandle
            nextHandle += 1
        }
        let handle = String(nextHandle, radix: 16, uppercase: true)
        nextHandle += 1
        return ["0", type, "5", handle, "330", "17", "100", "AcDbEntity", "8", layer, "62", "\(color)"]
    }

    public mutating func line(_ a: Vec3, _ b: Vec3, layer: String, color: Int) {
        let header = entity("LINE", layer: layer, color: color)
        lines += header + ["100", "AcDbLine",
                  "10", f(a.x), "20", f(a.y), "30", "0.0",
                  "11", f(b.x), "21", f(b.y), "31", "0.0"]
    }

    public mutating func circle(_ center: Vec3, radius: Double, layer: String, color: Int) {
        let header = entity("CIRCLE", layer: layer, color: color)
        lines += header + ["100", "AcDbCircle", "10", f(center.x), "20", f(center.y), "30", "0.0", "40", f(radius)]
    }

    public mutating func polygon(_ points: [Vec3], layer: String, color: Int) {
        guard points.count >= 2 else { return }
        for i in 0..<points.count {
            line(points[i], points[(i + 1) % points.count], layer: layer, color: color)
        }
    }

    public mutating func text(_ s: String, at p: Vec3, height: Double, rotation: Double, layer: String, color: Int) {
        let clean = Self.plain(s)
        let header = entity("TEXT", layer: layer, color: color)
        lines += header + ["100", "AcDbText",
                  "10", f(p.x), "20", f(p.y), "30", "0.0",
                  "40", f(height), "1", clean, "50", f(rotation), "100", "AcDbText"]
    }

    /// Text for a drawing: `\U+00E9` for everything outside plain ASCII, and no control codes by accident (`%%c`, `^`).
    static func plain(_ s: String) -> String {
        var out = ""
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0..<32: out += " "
            case 94: out += "^ "
            case 32...126: out.unicodeScalars.append(scalar)
            default: for unit in String(scalar).utf16 { out += "\\U+" + String(format: "%04X", Int(unit)) }
            }
        }
        return out.replacingOccurrences(of: "%%", with: "% %")
    }

    public func build() -> String {
        // A complete empty R2000 database, generated with ezdxf, supplies the required
        // tables, block records, model/paper space and object dictionaries. AutoCAD's
        // importer rejects an ENTITIES-only R2000 file even when other parsers accept it.
        guard let url = Bundle.module.url(forResource: "DXF-R2000-template", withExtension: "dxf"),
              var drawing = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        drawing = drawing.replacingOccurrences(of: "\r\n", with: "\n")
        let layerRecords = layerHandles.sorted { $0.key < $1.key }.flatMap { name, handle in
            // Table 1 is the layer table; 13 is the template's normal plot-style record.
            ["0", "LAYER", "5", String(handle, radix: 16, uppercase: true), "330", "1", "100", "AcDbSymbolTableRecord",
             "100", "AcDbLayerTableRecord", "2", name, "70", "0", "62", "7", "6", "Continuous", "370", "-3", "390", "13"]
        }
        let replacements = [
            "__ASBUILT_SEED__": String(nextHandle + 1, radix: 16, uppercase: true),
            "__ASBUILT_FINGERPRINT__": "{\(UUID().uuidString)}",
            "__ASBUILT_VERSION__": "{\(UUID().uuidString)}",
            "__ASBUILT_JULIAN_DATE__": String(format: "%.8f", locale: Locale(identifier: "en_US_POSIX"), Date().timeIntervalSince1970 / 86400 + 2440587.5),
            "__ASBUILT_LAYER_COUNT__": String(2 + layerHandles.count),
            "__ASBUILT_LAYER_RECORDS__\n": layerRecords.isEmpty ? "" : layerRecords.joined(separator: "\n") + "\n",
            "__ASBUILT_ENTITIES__\n": lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        ]
        for (marker, value) in replacements { drawing = drawing.replacingOccurrences(of: marker, with: value) }
        return drawing
    }
}

/// 2D as-built floor plan from room elements (metres, 1 unit = 1 m).
public enum PlanDrawing {
    /// - Parameters:
    ///   - unseen: per element the parts of a wall, in metres from its start, that the scanner did not see
    ///     (`WallFinding.unseen`). They go on a layer of their own. Empty when the walls were not checked.
    ///   - rooms: nil: the rooms that the walls enclose.
    public static func dxf(_ elements: [BoxElement], unseen: [[ClosedRange<Double>]] = [], rooms: [RoomSpace]? = nil) -> String {
        var d = DXFWriter()
        var hasInferred = false, hasDoor = false, hasHeights = false
        let selection = ExportSelection(elements)
        // The caller's order is kept for `unseen`.
        let hiddenParts = Dictionary(zip(BoxElement.withIDs(elements), elements.indices).map { ($0.id, unseen.indices.contains($1) ? unseen[$1] : []) },
                                     uniquingKeysWith: { first, _ in first })
        let all = selection.drawn, walls = all.filter { $0.kind == .wall }
        // Where a wall is cut, in metres from its start.
        var gaps: [UUID?: [ClosedRange<Double>]] = [:]
        var hosts: [UUID?: BoxElement] = [:]
        for e in all where e.kind == .door || e.kind == .window || e.kind == .opening {
            guard let found = PlanTools.hostWall(of: e, among: walls) else { continue }
            let wall = walls[found.index], from = wall.length / 2 + found.along - e.length / 2
            hosts[e.id] = wall
            // A niche does not go through the wall.
            if ElementType.of(e).key == "niche" { continue }
            gaps[wall.id, default: []].append(max(0, min(wall.length, from))...max(0, min(wall.length, from + e.length)))
        }
        let feet = walls.map(\.bottom).sorted()
        let floor = feet.isEmpty ? nil : feet[(feet.count - 1) / 2]

        for e in all {
            let a = e.planStart, b = e.planEnd
            let n = e.planNormal
            let angle = atan2(e.xAxis.y, e.xAxis.x) * 180 / Double.pi
            let readable = (angle > 90 || angle < -90) ? angle + 180 : angle
            // What nobody has checked never shares a layer with what was measured or confirmed.
            let layer = ElementType.of(e).layer + (e.isUnchecked ? "-UNCHECKED" : "")
            switch e.kind {
            case .wall:
                let t = e.thickness
                let hidden = hiddenParts[e.id] ?? []
                if !hidden.isEmpty { hasInferred = true }
                let cuts = gaps[e.id] ?? []
                if t > 0.005 {
                    let o = n * (t / 2)
                    let face = o * PlanTools.scannedSide(of: e, among: all)
                    for part in remaining(e.length, cuts) {
                        let p = a + e.xAxis * part.lowerBound, q = a + e.xAxis * part.upperBound
                        if e.isThicknessAssumed {
                            // Measured face on A-WALL; the assumed thickness on its own layer.
                            d.polygon([p + o, q + o, q - o, p - o], layer: "A-WALL-ASSUMED-THK", color: 8)
                        } else if hidden.isEmpty {
                            d.polygon([p + o, q + o, q - o, p - o], layer: layer, color: 7)
                        } else {
                            d.line(q + face, q - face, layer: layer, color: 7)
                            d.line(q - face, p - face, layer: layer, color: 7)
                            d.line(p - face, p + face, layer: layer, color: 7)
                        }
                    }
                    if e.isThicknessAssumed || !hidden.isEmpty { wallFace(&d, a + face, b + face, hidden, cuts, layer) }
                } else {
                    wallFace(&d, a, b, hidden, cuts, layer)
                }
                d.text(String(format: "%.3f", e.length), at: e.center + n * (t / 2 + 0.12),
                       height: 0.08, rotation: readable, layer: "A-ANNO-DIMS", color: 2)
            case .door:
                hasDoor = true
                d.line(a, b, layer: layer, color: 3)
                d.text(String(format: "D %.3f x %.3f", e.length, e.height), at: e.center - n * 0.2,
                       height: 0.06, rotation: readable, layer: "A-ANNO-DOOR", color: 3)
            case .window:
                d.line(a, b, layer: layer, color: 5)
                // The edges of the hole, where the wall or the window has a known thickness.
                let depth = hosts[e.id]?.thickness ?? e.thickness
                if depth > 0.005 {
                    let middle = hosts[e.id].map { n * ($0.center - e.center).dot(n) } ?? .zero, o = n * (depth / 2)
                    for side in [o, o * -1] { d.line(a + middle + side, b + middle + side, layer: layer, color: 5) }
                }
                d.text(String(format: "W %.3f x %.3f", e.length, e.height), at: e.center - n * 0.2,
                       height: 0.06, rotation: readable, layer: "A-ANNO-GLAZ", color: 5)
            case .opening:
                d.line(a, b, layer: layer, color: 1)
                d.text(String(format: "OP %.3f", e.length), at: e.center - n * 0.2,
                       height: 0.06, rotation: readable, layer: "A-ANNO-OPEN", color: 1)
            case .object:
                outline(&d, e, layer: layer, color: 8)
                d.text(e.name, at: e.center, height: 0.06, rotation: readable, layer: "A-ANNO-FURN", color: 8)
            case .beam, .column, .slab, .duct, .pipe, .cableTray, .equipment, .fireProtection:
                outline(&d, e, layer: layer, color: 4)
                var label = [e.details?.mark, e.name, size(e)].compactMap { $0 }.joined(separator: " ")
                if e.kind.isRun, let floor {
                    hasHeights = true
                    label += String(format: " BOTTOM %+.3f", e.bottom - floor)
                }
                d.text(label, at: e.center, height: 0.06, rotation: readable, layer: "A-ANNO-DIMS", color: 4)
            }
        }
        let rooms = rooms ?? RoomFinder.rooms(in: all)
        for r in rooms {
            let p = r.labelPoint
            let lines = [r.name, String(format: "%.2f m2", r.area)] + (r.height.map { [String(format: "H %.3f", $0)] } ?? [])
            for (i, line) in lines.enumerated() {
                d.text(line, at: Vec3(p.x, p.y - Double(i) * 0.18, 0), height: 0.12, rotation: 0, layer: "A-AREA-IDEN", color: 7)
            }
        }
        // State drawing units and limits visibly as well as in the DXF header.
        let corners = all.flatMap { $0.planOutline() }
        let left = corners.map(\.x).min() ?? 0, bottom = corners.map(\.y).min() ?? 0
        var notes = ["UNITS: METRES (1 DRAWING UNIT = 1 M). VERIFY INSERTION UNITS IN THE RECEIVING DRAWING.",
                     "PHONE SCAN REFERENCE PLAN. NOT CERTIFIED AS-BUILT. CHECK CRITICAL DIMENSIONS ON SITE."]
        if walls.contains(where: \.isThicknessAssumed) {
            notes.append("LAYER A-WALL-ASSUMED-THK: WALL THICKNESS ASSUMED, NOT MEASURED. A-WALL: SCANNED FACE.")
        }
        if hasInferred {
            notes.append("LAYER A-WALL-INFERRED: HIDDEN FROM THE SCANNER, FOR EXAMPLE BY FURNITURE. POSITION NOT MEASURED.")
        }
        if !rooms.isEmpty { notes.append("ROOM AREAS ARE BETWEEN THE SCANNED WALL FACES. NOT FOR CONTRACTS WITHOUT A CHECK ON SITE.") }
        if hasDoor { notes.append("DOORS ARE DRAWN CLOSED: THE HINGE SIDE AND SWING WERE NOT MEASURED.") }
        if hasHeights { notes.append("BOTTOM: HEIGHT OF THE LOWEST POINT ABOVE THE FOOT OF THE WALLS, IN METRES.") }
        if all.contains(where: \.isUnchecked) { notes.append("LAYERS ENDING IN -UNCHECKED: FOUND BY THE APP, NOT CHECKED BY A PERSON.") }
        notes += selection.notes.map { $0.uppercased() }
        for (i, note) in notes.enumerated() {
            d.text(note, at: Vec3(left, bottom - 0.5 - Double(i) * 0.15, 0), height: 0.08, rotation: 0, layer: "A-ANNO-NOTE", color: 1)
        }
        return d.build()
    }

    /// Sizes in metres, the way they are written on drawings: section, then length.
    private static func size(_ e: BoxElement) -> String {
        func m(_ v: Double) -> String { String(format: "%.3f", v) }
        let other = e.kind.isRun ? e.height : e.length
        let isEven = e.isRound && abs(other - e.thickness) < 0.001
        switch e.kind {
        case .beam, .duct, .pipe, .cableTray:
            let section = isEven ? "DIA \(m(e.thickness))" : "\(m(e.thickness)) x \(m(e.height))"
            let slope = !e.isSloping ? "" : e.slope == nil ? " VERTICAL" : String(format: " SLOPE %.1f DEG", abs(e.pitch ?? 0))
            return "\(section) L \(m(e.length))\(slope)"
        case .slab: return "\(m(e.length)) x \(m(e.thickness)) THK \(m(e.height))"
        default: return (isEven ? "DIA \(m(e.thickness))" : "\(m(e.length)) x \(m(e.thickness))") + " H \(m(e.height))"
        }
    }

    /// The outline seen from above, at its real size.
    private static func outline(_ d: inout DXFWriter, _ e: BoxElement, layer: String, color: Int) {
        let isUpright = !e.kind.isRun || e.slope == nil
        let across = e.kind.isRun ? e.height : e.length
        if e.thickness < 0.001 {
            let reach = e.axis * (e.length / 2)
            d.line(e.center - reach, e.center + reach, layer: layer, color: color)
        } else if e.isRound, isUpright, abs(across - e.thickness) < 0.001 {
            d.circle(e.center, radius: e.thickness / 2, layer: layer, color: color)
        } else if e.isRound, isUpright {
            let u = e.xAxis.normalized * (across / 2), v = e.planNormal.normalized * (e.thickness / 2)
            d.polygon((0..<48).map { e.center + u * cos(Double($0) * Double.pi / 24) + v * sin(Double($0) * Double.pi / 24) }, layer: layer, color: color)
        } else {
            d.polygon(e.planOutline(minimumWidth: 0), layer: layer, color: color)
        }
    }

    /// The parts of a wall between its doors, windows and openings.
    static func remaining(_ length: Double, _ gaps: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = [], at = 0.0
        for gap in gaps.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if gap.lowerBound - at > 0.001 { out.append(at...gap.lowerBound) }
            at = max(at, gap.upperBound)
        }
        if length - at > 0.001 { out.append(at...length) }
        return out
    }

    /// The room-side line of a wall from `a` to `b`: seen parts on A-WALL, hidden parts on A-WALL-INFERRED.
    private static func wallFace(_ d: inout DXFWriter, _ a: Vec3, _ b: Vec3, _ hidden: [ClosedRange<Double>],
                                 _ cuts: [ClosedRange<Double>], _ layer: String) {
        let length = (b - a).length, along = (b - a).normalized
        func line(_ from: Double, _ to: Double, _ layer: String, _ color: Int) {
            for part in remaining(length, cuts) {
                let p = max(from, part.lowerBound), q = min(to, part.upperBound)
                if q - p > 0.001 { d.line(a + along * p, a + along * q, layer: layer, color: color) }
            }
        }
        var at = 0.0
        for part in hidden.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let from = max(at, min(length, part.lowerBound)), to = max(from, min(length, part.upperBound))
            line(at, from, layer, 7)
            line(from, to, "A-WALL-INFERRED", 6)
            at = to
        }
        line(at, length, layer, 7)
    }
}
