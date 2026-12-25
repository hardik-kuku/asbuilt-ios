import Foundation

/// IFC GlobalId: 128-bit UUID compressed to 22 characters (IFC base-64 alphabet).
public enum IFCGuid {
    static let chars = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_$")

    public static func compress(_ uuid: UUID) -> String {
        let u = uuid.uuid
        let b: [UInt8] = [u.0, u.1, u.2, u.3, u.4, u.5, u.6, u.7, u.8, u.9, u.10, u.11, u.12, u.13, u.14, u.15]
        func encode(_ value: UInt32, _ digits: Int) -> String {
            var v = value
            var out = [Character](repeating: "0", count: digits)
            var i = digits - 1
            while i >= 0 {
                out[i] = IFCGuid.chars[Int(v % 64)]
                v /= 64
                i -= 1
            }
            return String(out)
        }
        var s = encode(UInt32(b[0]), 2)
        var i = 1
        while i < 16 {
            s += encode((UInt32(b[i]) << 16) | (UInt32(b[i + 1]) << 8) | UInt32(b[i + 2]), 4)
            i += 3
        }
        return s
    }

    public static func new() -> String { compress(UUID()) }

    /// Always the same ID for the same text, so that a file that is exported again updates the model it is linked to.
    static func stable(_ text: String) -> String {
        /// FNV-1a with two different starts makes 128 bits.
        func hash(_ start: UInt64) -> UInt64 {
            var h = start
            for b in text.utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 }
            return h ^ (h >> 29)
        }
        let a = hash(0xcbf2_9ce4_8422_2325), b = hash(0x9ae1_6a3b_2f90_404f)
        func byte(_ v: UInt64, _ k: UInt64) -> UInt8 { UInt8(truncatingIfNeeded: v >> (8 * k)) }
        return compress(UUID(uuid: (byte(a, 7), byte(a, 6), byte(a, 5), byte(a, 4), byte(a, 3), byte(a, 2), (byte(a, 1) & 0x0f) | 0x80, byte(a, 0),
                                    (byte(b, 7) & 0x3f) | 0x80, byte(b, 6), byte(b, 5), byte(b, 4), byte(b, 3), byte(b, 2), byte(b, 1), byte(b, 0))))
    }
}

/// Which elements a drawing or model contains, and what has to be said about the others.
struct ExportSelection {
    /// With their IDs, and with old risers described as runs that go up.
    let drawn: [BoxElement]
    let notes: [String]

    static func isDrawn(_ e: BoxElement) -> Bool { !e.isLeftOut && e.isValid && e.length >= 0.001 && e.height >= 0.001 }

    init(_ elements: [BoxElement]) {
        let all = BoxElement.withIDs(elements)
        drawn = all.filter(Self.isDrawn).map(\.asRiser)
        let leftOut = all.filter(\.isLeftOut).count
        let unusable = all.filter { !$0.isLeftOut && !Self.isDrawn($0) }.map(\.name)
        let unchecked = drawn.filter(\.isUnchecked).count
        var out: [String] = []
        if unchecked > 0 { out.append("\(unchecked) element(s) were detected automatically and not checked by a person.") }
        if leftOut > 0 { out.append("\(leftOut) element(s) were left out by the operator.") }
        if !unusable.isEmpty { out.append("Not included, no valid size: \(unusable.joined(separator: ", ")).") }
        notes = out
    }
}

extension BoxElement {
    /// Found by the app, and nobody has said yet that it is right.
    public var isUnchecked: Bool { origin == .detected && review == nil }
}

/// IFC4 writer: one storey with walls, doors and windows in their walls, openings, slabs, structure, services and furniture.
///
/// Walls carry an axis and a material layer. Revit therefore makes native walls that can be edited, with the doors and
/// windows hosted in them (seen in Revit 2026 with an invented room; a real scan has not been tried yet).
public enum IFCWriter {
    /// Stated in every IFC file: what this model is and is not.
    public static let referenceNotice = "Phone scan reference model in metres. Not certified as-built. Element descriptions mark assumed or unobserved dimensions."

    /// - Parameter rooms: nil: the rooms that the walls enclose.
    public static func build(elements: [BoxElement], rooms: [RoomSpace]? = nil, projectName: String, fileName: String,
                             date: Date = Date(), application: String = "Enhcept AsBuilt") -> String {
        let usable = ExportSelection(elements).drawn
        // Height zero is where the phone started, so the storey is put at the foot of the walls. Nothing moves.
        let feet = usable.filter { $0.kind == .wall }.map { $0.center.z - $0.height / 2 }.sorted()
        let notice = ([referenceNotice] + ExportSelection(elements).notes).joined(separator: " ")
        let model = IFCModel(project: projectName, file: fileName, notice: notice, floor: feet.isEmpty ? 0 : feet[(feet.count - 1) / 2])
        for e in usable where e.kind == .wall { model.addWall(e) }
        for e in usable where e.kind != .wall { model.addElement(e) }
        for (i, room) in (rooms ?? RoomFinder.rooms(in: usable)).enumerated() { model.addRoom(room, number: i + 1) }
        model.finish()

        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = TimeZone(identifier: "UTC")
        stamp.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let app = IFCModel.text(application)
        let head = [
            "ISO-10303-21;",
            "HEADER;",
            "FILE_DESCRIPTION(('ViewDefinition [DesignTransferView]',\(IFCModel.text(referenceNotice))),'2;1');",
            "FILE_NAME(\(IFCModel.text(fileName)),'\(stamp.string(from: date))',('Enhcept'),('Enhcept'),\(app),\(app),'');",
            "FILE_SCHEMA(('IFC4'));",
            "ENDSEC;",
            "DATA;"
        ]
        return (head + model.lines + ["ENDSEC;", "END-ISO-10303-21;"]).joined(separator: "\n") + "\n"
    }
}

/// The DATA section while it is being written. Every `add` returns the number of the new line.
private final class IFCModel {
    private struct Wall {
        let id: Int
        let placement: Int
        let element: BoxElement
        let thickness: Double
    }

    private struct WallType {
        let name: String
        let predefined: String
        let thickness: Double
        var members: [Int]
    }

    private(set) var lines: [String] = []
    private var contained: [Int] = []
    private var walls: [Wall] = []
    private var wallTypes: [WallType] = []
    private var spaces: [Int] = []
    private let floor: Double
    private var usedIDs = Set<String>()
    private var origin = 0, up = 0, east = 0, world = 0, body = 0, axes = 0
    private var level = 0, storey = 0, centre = 0, material = 0

    init(project: String, file: String, notice: String, floor: Double) {
        self.floor = floor
        origin = add("IFCCARTESIANPOINT((0.,0.,0.))")
        up = add("IFCDIRECTION((0.,0.,1.))")
        east = add("IFCDIRECTION((1.,0.,0.))")
        world = add("IFCAXIS2PLACEMENT3D(#\(origin),#\(up),#\(east))")
        let context = add("IFCGEOMETRICREPRESENTATIONCONTEXT($,'Model',3,1.E-05,#\(world),$)")
        body = add("IFCGEOMETRICREPRESENTATIONSUBCONTEXT('Body','Model',*,*,*,*,#\(context),$,.MODEL_VIEW.,$)")
        axes = add("IFCGEOMETRICREPRESENTATIONSUBCONTEXT('Axis','Model',*,*,*,*,#\(context),$,.GRAPH_VIEW.,$)")
        let units = [("LENGTHUNIT", "METRE"), ("AREAUNIT", "SQUARE_METRE"), ("VOLUMEUNIT", "CUBIC_METRE"), ("PLANEANGLEUNIT", "RADIAN")]
            .map { add("IFCSIUNIT(*,.\($0.0).,$,.\($0.1).)") }
        let assignment = add("IFCUNITASSIGNMENT((\(list(units))))")
        let root = add("IFCPROJECT(\(id("project|" + project)),$,\(Self.text(project)),\(Self.text(notice)),$,$,$,(#\(context)),#\(assignment))")
        let sitePlacement = add("IFCLOCALPLACEMENT($,#\(world))")
        let site = add("IFCSITE(\(id("site|" + project)),$,'Site',$,$,#\(sitePlacement),$,$,.ELEMENT.,$,$,$,$,$)")
        let buildingPlacement = add("IFCLOCALPLACEMENT(#\(sitePlacement),#\(world))")
        let building = add("IFCBUILDING(\(id("building|" + project)),$,'Building',$,$,#\(buildingPlacement),$,$,.ELEMENT.,$,$,$)")
        level = place(in: buildingPlacement, at: Vec3(0, 0, floor), axis: up, x: east)
        storey = add("IFCBUILDINGSTOREY(\(id("storey|" + file)),$,'Scanned level',$,$,#\(level),$,$,.ELEMENT.,\(number(floor)))")
        for (whole, part) in [(root, site), (site, building), (building, storey)] {
            add("IFCRELAGGREGATES(\(id("aggregate|\(part)|" + file)),$,$,$,#\(whole),(#\(part)))")
        }
        let zero = add("IFCCARTESIANPOINT((0.,0.))")
        centre = add("IFCAXIS2PLACEMENT2D(#\(zero),$)")
        material = add("IFCMATERIAL('Scanned surface',$,$)")
    }

    // MARK: Elements

    func addWall(_ e: BoxElement) {
        let thickness = width(e), foot = upright(e), kind = ElementType.of(e)
        let a = add("IFCCARTESIANPOINT((\(number(-e.length / 2)),0.))"), b = add("IFCCARTESIANPOINT((\(number(e.length / 2)),0.))")
        let line = add("IFCPOLYLINE((#\(a),#\(b)))")
        let axis = add("IFCSHAPEREPRESENTATION(#\(axes),'Axis','Curve2D',(#\(line)))")
        let solid = block(e.length, thickness, e.height)
        let shape = product([axis, solid])
        // Revit takes the name of its wall type from the object type.
        let type = "Scanned \(kind.title.lowercased()) \(millimetres(thickness)) mm" + (e.isThicknessAssumed ? " (thickness assumed)" : "")
        let wall = add("IFCWALL(\(head(e)),\(Self.text(type)),#\(foot),#\(shape),\(tag(e)),.\(kind.ifcType ?? "STANDARD").)")
        if let i = wallTypes.firstIndex(where: { $0.name == type }) {
            wallTypes[i].members.append(wall)
        } else {
            wallTypes.append(WallType(name: type, predefined: kind.ifcType ?? "STANDARD", thickness: thickness, members: [wall]))
        }
        contained.append(wall)
        walls.append(Wall(id: wall, placement: foot, element: e, thickness: thickness))
        properties(e, wall)
    }

    func addElement(_ e: BoxElement) {
        switch e.kind {
        case .wall: addWall(e)
        case .door, .window, .opening: addFitting(e)
        case .slab where ElementType.of(e).ifc == "IFCSLAB": addSlab(e)
        case .beam, .duct, .pipe, .cableTray: addRun(e)
        case .slab, .column, .object, .equipment, .fireProtection: addBlock(e)
        }
    }

    /// Door, window or opening: cut into the wall it lies in, or left on its own when there is none.
    private func addFitting(_ e: BoxElement) {
        let thickness = width(e), key = Self.key(e), isNiche = ElementType.of(e).ifcType == "RECESS"
        let name = Self.text(e.name)
        var placement = 0, depth = thickness
        var hole: Int?
        if let found = PlanTools.hostWall(of: e, among: walls.map { $0.element }) {
            let wall = walls[found.index]
            let sill = (e.center.z - e.height / 2) - (wall.element.center.z - wall.element.height / 2)
            let play = max(0, (wall.thickness - thickness) / 2), across = max(-play, min(play, found.across))
            // A niche with a known depth does not go through the wall.
            let isShallow = isNiche && e.thickness > 0.005 && e.thickness < wall.thickness
            let cut = place(in: wall.placement, at: Vec3(found.along, isShallow ? across : 0, sill), axis: up, x: east)
            let shape = product([block(e.length, isShallow ? thickness : wall.thickness + 0.02, e.height)])
            let opening = add("IFCOPENINGELEMENT(\(e.kind == .opening ? head(e) : "\(id("opening|" + key)),$,\(name),$"),$,#\(cut),#\(shape),$,.\(isNiche ? "RECESS" : "OPENING").)")
            add("IFCRELVOIDSELEMENT(\(id("voids|" + key)),$,$,$,#\(wall.id),#\(opening))")
            if e.kind == .opening { return properties(e, opening) }
            placement = place(in: cut, at: Vec3(0, across, 0), axis: up, x: east)
            depth = min(thickness, wall.thickness)
            hole = opening
        } else {
            placement = upright(e)
        }
        let shape = product([block(e.length, depth, e.height)])
        let element: Int
        if e.kind == .opening {
            element = add("IFCBUILDINGELEMENTPROXY(\(head(e)),'Opening',#\(placement),#\(shape),\(tag(e)),.NOTDEFINED.)")
        } else {
            let kind = e.kind == .door ? "DOOR" : "WINDOW"
            element = add("IFC\(kind)(\(head(e)),$,#\(placement),#\(shape),\(tag(e)),\(number(e.height)),\(number(e.length)),.\(kind).,$,$)")
        }
        if let hole { add("IFCRELFILLSELEMENT(\(id("fills|" + key)),$,$,$,#\(hole),#\(element))") }
        contained.append(element)
        properties(e, element)
    }

    private func addSlab(_ e: BoxElement) {
        let type = "Scanned slab \(millimetres(e.height)) mm"
        let foot = upright(e)
        let shape = product([block(e.length, width(e), e.height)])
        let slab = add("IFCSLAB(\(head(e)),\(Self.text(type)),#\(foot),#\(shape),\(tag(e)),.\(ElementType.of(e).ifcType ?? "FLOOR").)")
        let use = layer(e.height, "AXIS3", offset: 0, name: type).use
        add("IFCRELASSOCIATESMATERIAL(\(id("material|" + Self.key(e))),$,$,$,(#\(slab)),#\(use))")
        contained.append(slab)
        properties(e, slab)
    }

    /// Beam, brace, duct, pipe or tray: the section is swept along the length, also when that slopes or goes up.
    private func addRun(_ e: BoxElement) {
        let start = e.axisStart
        let along = direction(e.axis), across = direction(e.planNormal.normalized)
        let placement = place(in: level, at: Vec3(start.x, start.y, start.z - floor), axis: along, x: across)
        let section = section(e, width(e), e.height)
        let end = add("IFCCARTESIANPOINT((0.,0.,\(number(e.length))))")
        let line = add("IFCPOLYLINE((#\(origin),#\(end)))")
        let axis = add("IFCSHAPEREPRESENTATION(#\(axes),'Axis','Curve3D',(#\(line)))")
        finish(e, placement, product([axis, sweep(section, e.length)]))
    }

    private func addBlock(_ e: BoxElement) {
        finish(e, upright(e), product([sweep(section(e, e.length, width(e)), e.height)]))
    }

    /// The line of an element whose class and predefined type come from its `ElementType`.
    private func finish(_ e: BoxElement, _ placement: Int, _ shape: Int) {
        let type = ElementType.of(e)
        // A user-defined type must have a name, and for furniture and services it says what the element is.
        let title = type == ElementType.plain(e.kind) ? (e.kind == .object ? e.category ?? type.title : type.discipline == .structure ? nil : type.title) : type.title
        let element = add("\(type.ifc)(\(head(e)),\(title.map(Self.text) ?? "$"),#\(placement),#\(shape),\(tag(e))\(type.ifcType.map { ",.\($0)." } ?? ""))")
        contained.append(element)
        properties(e, element)
    }

    /// A room between the scanned wall faces. Without a scanned ceiling it has an area but no body.
    func addRoom(_ r: RoomSpace, number: Int) {
        guard r.outline.count >= 3, r.area > 0 else { return }
        let key = r.id?.uuidString ?? "room \(number)"
        let placement = place(in: level, at: Vec3(0, 0, r.floor - floor), axis: up, x: east)
        var shape = "$"
        if let height = r.height {
            let points = r.outline.map { add("IFCCARTESIANPOINT((\(self.number($0.x)),\(self.number($0.y))))") }
            let line = add("IFCPOLYLINE((\(list(points + points.prefix(1)))))")
            shape = "#\(product([sweep(add("IFCARBITRARYCLOSEDPROFILEDEF(.AREA.,$,#\(line))"), height)]))"
        }
        let space = add("IFCSPACE(\(id("space|" + key)),$,'\(number)',\(r.confidence.map(Self.text) ?? "$"),$,#\(placement),\(shape),\(Self.text(r.name)),.ELEMENT.,.INTERNAL.,$)")
        var sizes = [add("IFCQUANTITYAREA('NetFloorArea',$,$,\(self.number(r.area)),$)"), add("IFCQUANTITYLENGTH('NetPerimeter',$,$,\(self.number(r.perimeter)),$)")]
        if let height = r.height { sizes.append(add("IFCQUANTITYLENGTH('Height',$,$,\(self.number(height)),$)")) }
        let set = add("IFCELEMENTQUANTITY(\(id("sizes|" + key)),$,'Qto_SpaceBaseQuantities',$,$,(\(list(sizes))))")
        add("IFCRELDEFINESBYPROPERTIES(\(id("has sizes|" + key)),$,$,$,(#\(space)),#\(set))")
        spaces.append(space)
    }

    /// What is known about an element beyond its shape, and how it is known.
    private func properties(_ e: BoxElement, _ element: Int) {
        var values: [(String, String)] = []
        func put(_ name: String, _ value: String?) {
            if let value, !value.isEmpty { values.append((name, "IFCTEXT(\(Self.text(value)))")) }
        }
        switch e.origin {
        case .roomScan: put("Source", "Room scan")
        case .detected: put("Source", "Detected automatically in the scan")
        case .manual: put("Source", "Entered by the operator")
        case nil: break
        }
        if e.isUnchecked { put("Review", "Not checked by a person") } else if e.review == .confirmed { put("Review", "Confirmed by the operator") }
        if e.thickness <= 0.005 || e.isThicknessAssumed { values.append(("ThicknessAssumed", "IFCBOOLEAN(.T.)")) }
        if let d = e.details {
            put("Mark", d.mark); put("Level", d.level); put("Material", d.material); put("System", d.system)
            put("Condition", d.condition); put("Note", d.note)
        }
        guard !values.isEmpty else { return }
        let lines = values.map { add("IFCPROPERTYSINGLEVALUE('\($0.0)',$,\($0.1),$)") }
        let set = add("IFCPROPERTYSET(\(id("properties|" + Self.key(e))),$,'Enhcept_AsBuilt',$,(\(list(lines))))")
        add("IFCRELDEFINESBYPROPERTIES(\(id("has properties|" + Self.key(e))),$,$,$,(#\(element)),#\(set))")
    }

    func finish() {
        for t in wallTypes {
            let made = layer(t.thickness, "AXIS2", offset: -t.thickness / 2, name: t.name)
            add("IFCRELASSOCIATESMATERIAL(\(id("wall material|" + t.name)),$,$,$,(\(list(t.members))),#\(made.use))")
            let type = add("IFCWALLTYPE(\(id("wall type|" + t.name)),$,\(Self.text(t.name)),$,$,$,$,$,$,.\(t.predefined).)")
            add("IFCRELASSOCIATESMATERIAL(\(id("wall type material|" + t.name)),$,$,$,(#\(type)),#\(made.layers))")
            add("IFCRELDEFINESBYTYPE(\(id("wall type use|" + t.name)),$,$,$,(\(list(t.members))),#\(type))")
        }
        if !spaces.isEmpty { add("IFCRELAGGREGATES(\(id("spaces")),$,$,$,#\(storey),(\(list(spaces))))") }
        guard !contained.isEmpty else { return }
        add("IFCRELCONTAINEDINSPATIALSTRUCTURE(\(id("contained")),$,$,$,(\(list(contained))),#\(storey))")
    }

    // MARK: Parts

    @discardableResult
    private func add(_ body: String) -> Int {
        lines.append("#\(lines.count + 1)=\(body);")
        return lines.count
    }

    private func direction(_ v: Vec3) -> Int { add("IFCDIRECTION((\(number(v.x)),\(number(v.y)),\(number(v.z))))") }

    private func place(in parent: Int, at p: Vec3, axis: Int, x: Int) -> Int {
        let point = add("IFCCARTESIANPOINT((\(number(p.x)),\(number(p.y)),\(number(p.z))))")
        let frame = add("IFCAXIS2PLACEMENT3D(#\(point),#\(axis),#\(x))")
        return add("IFCLOCALPLACEMENT(#\(parent),#\(frame))")
    }

    /// Placement at the foot of a block, x along its length. Only slabs may slope.
    private func upright(_ e: BoxElement) -> Int {
        let slopes = e.kind == .slab && e.isSloping
        let high = slopes ? e.up : Vec3(0, 0, 1), foot = e.center - high * (e.height / 2)
        return place(in: level, at: Vec3(foot.x, foot.y, foot.z - floor), axis: slopes ? direction(high) : up, x: direction(slopes ? e.axis : axisDirection(e)))
    }

    /// Round or rectangular, `x` by `y`.
    private func section(_ e: BoxElement, _ x: Double, _ y: Double) -> Int {
        guard e.isRound else { return rectangle(x, y) }
        // A clearly oval section stays oval. A small difference becomes the mean diameter, which `note` states.
        if abs(x - y) > 0.1 * max(x, y) { return add("IFCELLIPSEPROFILEDEF(.AREA.,$,#\(centre),\(number(x / 2)),\(number(y / 2)))") }
        return add("IFCCIRCLEPROFILEDEF(.AREA.,$,#\(centre),\(number((x + y) / 4)))")
    }

    private func rectangle(_ x: Double, _ y: Double) -> Int {
        add("IFCRECTANGLEPROFILEDEF(.AREA.,$,#\(centre),\(number(x)),\(number(y)))")
    }

    private func sweep(_ section: Int, _ depth: Double) -> Int {
        let solid = add("IFCEXTRUDEDAREASOLID(#\(section),#\(world),#\(up),\(number(depth)))")
        return add("IFCSHAPEREPRESENTATION(#\(body),'Body','SweptSolid',(#\(solid)))")
    }

    private func block(_ length: Double, _ thickness: Double, _ height: Double) -> Int {
        sweep(rectangle(length, thickness), height)
    }

    private func product(_ shapes: [Int]) -> Int { add("IFCPRODUCTDEFINITIONSHAPE($,$,(\(list(shapes))))") }

    private func layer(_ thickness: Double, _ along: String, offset: Double, name: String) -> (layers: Int, use: Int) {
        let one = add("IFCMATERIALLAYER(#\(material),\(number(thickness)),$,$,$,$,$)")
        let layers = add("IFCMATERIALLAYERSET((#\(one)),\(Self.text(name)),$)")
        let use = add("IFCMATERIALLAYERSETUSAGE(#\(layers),.\(along).,.POSITIVE.,\(number(offset)),$)")
        return (layers: layers, use: use)
    }

    private func axisDirection(_ e: BoxElement) -> Vec3 {
        let a = Vec3(e.xAxis.x, e.xAxis.y, 0)
        return a.length > 0 ? a.normalized : Vec3(1, 0, 0)
    }

    private func width(_ e: BoxElement) -> Double {
        e.thickness > 0.005 ? e.thickness : e.kind == .wall ? PlanTools.defaultWallThickness : 0.05
    }

    private func note(_ e: BoxElement) -> String {
        var notes = [e.confidence].compactMap { $0 }
        if e.thickness <= 0.005 { notes.append("Thickness not observed; \(number(width(e))) m placeholder") }
        if e.isUnchecked { notes.append("Detected automatically, not checked by a person") }
        let other = e.kind.isRun ? e.height : e.length
        if e.isRound, abs(other - e.thickness) > 0.001, abs(other - e.thickness) <= 0.1 * max(other, e.thickness) {
            notes.append("Drawn round with the mean diameter; measured \(millimetres(e.thickness)) x \(millimetres(other)) mm")
        }
        return notes.isEmpty ? "$" : Self.text(notes.joined(separator: "; "))
    }

    private static func key(_ e: BoxElement) -> String { e.id?.uuidString ?? "" }

    /// Global ID, owner, name and description. The ID is that of the element, so it survives a new export.
    private func head(_ e: BoxElement) -> String {
        let own = e.id.map(IFCGuid.compress) ?? IFCGuid.new()
        return "\(usedIDs.insert(own).inserted ? "'" + own + "'" : id(Self.key(e))),$,\(Self.text(e.name)),\(note(e))"
    }

    private func tag(_ e: BoxElement) -> String {
        guard let mark = e.details?.mark, !mark.isEmpty else { return "$" }
        return Self.text(mark)
    }

    /// The same ID every time for the same thing, and never twice in one file.
    private func id(_ what: String) -> String {
        var out = IFCGuid.stable(what), copy = 1
        while !usedIDs.insert(out).inserted { out = IFCGuid.stable("\(what)|\(copy)"); copy += 1 }
        return "'" + out + "'"
    }
    private func list(_ ids: [Int]) -> String { ids.map { "#\($0)" }.joined(separator: ",") }
    private func number(_ v: Double) -> String { String(format: "%.6f", v) }
    private func millimetres(_ v: Double) -> String { String(format: "%.0f", v * 1000) }

    /// STEP string: quotes and backslashes doubled, everything outside plain ASCII as UTF-16 code units, `\X2\00E9\X0\`.
    static func text(_ text: String) -> String {
        var out = "", wide = ""
        func flush() {
            if !wide.isEmpty { out += "\\X2\\" + wide + "\\X0\\"; wide = "" }
        }
        for scalar in text.unicodeScalars {
            if scalar.value > 126 {
                for unit in String(scalar).utf16 { wide += String(format: "%04X", Int(unit)) }
                continue
            }
            flush()
            switch scalar {
            case "'": out += "''"
            case "\\": out += "\\\\"
            // A new line or tab.
            default: out.unicodeScalars.append(scalar.value >= 32 ? scalar : " ")
            }
        }
        flush()
        return "'" + out + "'"
    }
}
