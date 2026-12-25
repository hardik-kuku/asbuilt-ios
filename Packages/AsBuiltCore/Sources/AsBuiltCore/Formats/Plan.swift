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

    public mutating func polygon(_ points: [Vec3], layer: String, color: Int) {
        guard points.count >= 2 else { return }
        for i in 0..<points.count {
            line(points[i], points[(i + 1) % points.count], layer: layer, color: color)
        }
    }

    public mutating func text(_ s: String, at p: Vec3, height: Double, rotation: Double, layer: String, color: Int) {
        let clean = String(s.unicodeScalars.map { $0.isASCII && $0.value >= 32 ? Character($0) : "?" })
        let header = entity("TEXT", layer: layer, color: color)
        lines += header + ["100", "AcDbText",
                  "10", f(p.x), "20", f(p.y), "30", "0.0",
                  "40", f(height), "1", clean, "50", f(rotation), "100", "AcDbText"]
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
    /// - Parameter unseen: per element the parts of a wall, in metres from its start, that the scanner did not see
    ///   (`WallFinding.unseen`). They go on a layer of their own. Empty when the walls were not checked.
    public static func dxf(_ elements: [BoxElement], unseen: [[ClosedRange<Double>]] = []) -> String {
        var d = DXFWriter()
        var hasInferred = false
        for (index, e) in elements.enumerated() {
            let a = e.planStart, b = e.planEnd
            let n = e.planNormal
            let angle = atan2(e.xAxis.y, e.xAxis.x) * 180 / Double.pi
            let readable = (angle > 90 || angle < -90) ? angle + 180 : angle
            switch e.kind {
            case .wall:
                let t = e.thickness
                let hidden = unseen.indices.contains(index) ? unseen[index] : []
                if !hidden.isEmpty { hasInferred = true }
                if t > 0.005 {
                    let o = n * (t / 2)
                    let face = o * PlanTools.scannedSide(of: e, among: elements)
                    if e.isThicknessAssumed {
                        // Measured face on A-WALL; the assumed thickness on its own layer.
                        wallFace(&d, a + face, b + face, hidden)
                        d.polygon([a + o, b + o, b - o, a - o], layer: "A-WALL-ASSUMED-THK", color: 8)
                    } else if hidden.isEmpty {
                        d.polygon([a + o, b + o, b - o, a - o], layer: "A-WALL", color: 7)
                    } else {
                        wallFace(&d, a + face, b + face, hidden)
                        d.line(b + face, b - face, layer: "A-WALL", color: 7)
                        d.line(b - face, a - face, layer: "A-WALL", color: 7)
                        d.line(a - face, a + face, layer: "A-WALL", color: 7)
                    }
                } else {
                    wallFace(&d, a, b, hidden)
                }
                d.text(String(format: "%.3f", e.length), at: e.center + n * (t / 2 + 0.12),
                       height: 0.08, rotation: readable, layer: "A-ANNO-DIMS", color: 2)
            case .door:
                d.line(a, b, layer: "A-DOOR", color: 3)
                d.line(a, a + n * e.length, layer: "A-DOOR", color: 3)
                d.text(String(format: "D %.3f x %.3f", e.length, e.height), at: e.center - n * 0.2,
                       height: 0.06, rotation: readable, layer: "A-ANNO-DOOR", color: 3)
            case .window:
                let o = n * 0.04
                d.line(a + o, b + o, layer: "A-GLAZ", color: 5)
                d.line(a - o, b - o, layer: "A-GLAZ", color: 5)
                d.line(a + o, a - o, layer: "A-GLAZ", color: 5)
                d.line(b + o, b - o, layer: "A-GLAZ", color: 5)
                d.text(String(format: "W %.3f x %.3f", e.length, e.height), at: e.center - n * 0.2,
                       height: 0.06, rotation: readable, layer: "A-ANNO-GLAZ", color: 5)
            case .opening:
                d.line(a, b, layer: "A-OPEN", color: 1)
                d.text(String(format: "OP %.3f", e.length), at: e.center - n * 0.2,
                       height: 0.06, rotation: readable, layer: "A-ANNO-OPEN", color: 1)
            case .object:
                let o = n * (max(e.thickness, 0.02) / 2)
                d.polygon([a + o, b + o, b - o, a - o], layer: "A-FURN", color: 8)
                d.text(e.name, at: e.center, height: 0.06, rotation: readable, layer: "A-ANNO-FURN", color: 8)
            case .beam, .column, .slab, .duct, .pipe, .cableTray, .equipment, .fireProtection:
                let layer: String
                switch e.kind {
                case .beam: layer = "S-BEAM"
                case .column: layer = "S-COLS"
                case .slab: layer = "S-SLAB"
                case .duct: layer = "M-DUCT"
                case .pipe: layer = "P-PIPE"
                case .cableTray: layer = "E-TRAY"
                case .fireProtection: layer = "F-EQPM"
                default: layer = "M-EQPM"
                }
                let o = n * (max(e.thickness, 0.02) / 2)
                d.polygon([a + o, b + o, b - o, a - o], layer: layer, color: 4)
                d.text("\(e.name) \(String(format: "%.3f", e.length))", at: e.center, height: 0.06,
                       rotation: readable, layer: "A-ANNO-DIMS", color: 4)
            }
        }
        // State drawing units and limits visibly as well as in the DXF header.
        let corners = elements.flatMap { [$0.planStart, $0.planEnd] }
        let left = corners.map(\.x).min() ?? 0, bottom = corners.map(\.y).min() ?? 0
        var notes = ["UNITS: METRES (1 DRAWING UNIT = 1 M). VERIFY INSERTION UNITS IN THE RECEIVING DRAWING.",
                     "PHONE SCAN REFERENCE PLAN. NOT CERTIFIED AS-BUILT. CHECK CRITICAL DIMENSIONS ON SITE."]
        if elements.contains(where: { $0.kind == .wall && $0.isThicknessAssumed }) {
            notes.append("LAYER A-WALL-ASSUMED-THK: WALL THICKNESS ASSUMED, NOT MEASURED. A-WALL: SCANNED FACE.")
        }
        if hasInferred {
            notes.append("LAYER A-WALL-INFERRED: HIDDEN FROM THE SCANNER, FOR EXAMPLE BY FURNITURE. POSITION NOT MEASURED.")
        }
        for (i, note) in notes.enumerated() {
            d.text(note, at: Vec3(left, bottom - 0.5 - Double(i) * 0.15, 0), height: 0.08, rotation: 0, layer: "A-ANNO-NOTE", color: 1)
        }
        return d.build()
    }

    /// The room-side line of a wall from `a` to `b`: seen parts on A-WALL, hidden parts on A-WALL-INFERRED.
    private static func wallFace(_ d: inout DXFWriter, _ a: Vec3, _ b: Vec3, _ hidden: [ClosedRange<Double>]) {
        let length = (b - a).length, along = (b - a).normalized
        func line(_ from: Double, _ to: Double, _ layer: String, _ color: Int) {
            if to - from > 0.001 { d.line(a + along * from, a + along * to, layer: layer, color: color) }
        }
        var at = 0.0
        for part in hidden.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let from = max(at, min(length, part.lowerBound)), to = max(from, min(length, part.upperBound))
            line(at, from, "A-WALL", 7)
            line(from, to, "A-WALL-INFERRED", 6)
            at = to
        }
        line(at, length, "A-WALL", 7)
    }
}
