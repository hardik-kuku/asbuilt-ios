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
}

/// IFC4 writer: one storey with walls, doors and windows in their walls, openings, slabs, structure, services and furniture.
///
/// Walls carry an axis and a material layer. Revit therefore makes native walls that can be edited, with the doors and
/// windows hosted in them (seen in Revit 2026 with an invented room; a real scan has not been tried yet).
public enum IFCWriter {
    /// Stated in every IFC file: what this model is and is not.
    public static let referenceNotice = "Phone scan reference model in metres. Not certified as-built. Element descriptions mark assumed or unobserved dimensions."

    public static func build(elements: [BoxElement], projectName: String, fileName: String,
                             date: Date = Date(), application: String = "Enhcept AsBuilt") -> String {
        let usable = elements.filter { $0.length > 0.01 && $0.height > 0.01 }
        // Height zero is where the phone started, so the storey is put at the foot of the walls. Nothing moves.
        let feet = usable.filter { $0.kind == .wall }.map { $0.center.z - $0.height / 2 }.sorted()
        let model = IFCModel(project: projectName, floor: feet.isEmpty ? 0 : feet[(feet.count - 1) / 2])
        for e in usable where e.kind == .wall { model.addWall(e) }
        for e in usable where e.kind != .wall { model.addElement(e) }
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
        let thickness: Double
        var members: [Int]
    }

    private(set) var lines: [String] = []
    private var contained: [Int] = []
    private var walls: [Wall] = []
    private var wallTypes: [WallType] = []
    private let floor: Double
    private var origin = 0, up = 0, east = 0, world = 0, body = 0, axes = 0
    private var level = 0, storey = 0, centre = 0, material = 0

    init(project: String, floor: Double) {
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
        let root = add("IFCPROJECT(\(id()),$,\(Self.text(project)),\(Self.text(IFCWriter.referenceNotice)),$,$,$,(#\(context)),#\(assignment))")
        let sitePlacement = add("IFCLOCALPLACEMENT($,#\(world))")
        let site = add("IFCSITE(\(id()),$,'Site',$,$,#\(sitePlacement),$,$,.ELEMENT.,$,$,$,$,$)")
        let buildingPlacement = add("IFCLOCALPLACEMENT(#\(sitePlacement),#\(world))")
        let building = add("IFCBUILDING(\(id()),$,'Building',$,$,#\(buildingPlacement),$,$,.ELEMENT.,$,$,$)")
        level = place(in: buildingPlacement, at: Vec3(0, 0, floor), axis: up, x: east)
        storey = add("IFCBUILDINGSTOREY(\(id()),$,'Scanned level',$,$,#\(level),$,$,.ELEMENT.,\(number(floor)))")
        for (whole, part) in [(root, site), (site, building), (building, storey)] {
            add("IFCRELAGGREGATES(\(id()),$,$,$,#\(whole),(#\(part)))")
        }
        let zero = add("IFCCARTESIANPOINT((0.,0.))")
        centre = add("IFCAXIS2PLACEMENT2D(#\(zero),$)")
        material = add("IFCMATERIAL('Scanned surface',$,$)")
    }

    // MARK: Elements

    func addWall(_ e: BoxElement) {
        let thickness = width(e), foot = upright(e)
        let a = add("IFCCARTESIANPOINT((\(number(-e.length / 2)),0.))"), b = add("IFCCARTESIANPOINT((\(number(e.length / 2)),0.))")
        let line = add("IFCPOLYLINE((#\(a),#\(b)))")
        let axis = add("IFCSHAPEREPRESENTATION(#\(axes),'Axis','Curve2D',(#\(line)))")
        let solid = block(e.length, thickness, e.height)
        let shape = product([axis, solid])
        // Revit takes the name of its wall type from the object type.
        let type = "Scanned wall \(millimetres(thickness)) mm" + (e.isThicknessAssumed ? " (thickness assumed)" : "")
        let wall = add("IFCWALL(\(id()),$,\(Self.text(e.name)),\(note(e)),\(Self.text(type)),#\(foot),#\(shape),$,.STANDARD.)")
        if let i = wallTypes.firstIndex(where: { $0.name == type }) {
            wallTypes[i].members.append(wall)
        } else {
            wallTypes.append(WallType(name: type, thickness: thickness, members: [wall]))
        }
        contained.append(wall)
        walls.append(Wall(id: wall, placement: foot, element: e, thickness: thickness))
    }

    func addElement(_ e: BoxElement) {
        switch e.kind {
        case .wall: addWall(e)
        case .door, .window, .opening: addFitting(e)
        case .slab: addSlab(e)
        case .beam: addRun(e, "IFCBEAM", ".BEAM.")
        case .duct: addRun(e, "IFCDUCTSEGMENT", ".NOTDEFINED.")
        case .pipe: addRun(e, "IFCPIPESEGMENT", ".NOTDEFINED.")
        case .cableTray: addRun(e, "IFCCABLECARRIERSEGMENT", ".CABLETRAYSEGMENT.")
        case .column: addBlock(e, "IFCCOLUMN", type: "$", end: ",.COLUMN.")
        case .object: addBlock(e, "IFCFURNITURE", type: Self.text(e.category ?? "Object"), end: ",.NOTDEFINED.")
        case .fireProtection where e.name.lowercased().contains("sprinkler"):
            addBlock(e, "IFCFIRESUPPRESSIONTERMINAL", type: "'Fire protection'", end: ",.SPRINKLER.")
        // The trade is not known, so these stay in a neutral class.
        case .fireProtection: addBlock(e, "IFCDISTRIBUTIONELEMENT", type: "'Fire protection'", end: "")
        case .equipment: addBlock(e, "IFCDISTRIBUTIONELEMENT", type: "'Equipment'", end: "")
        }
    }

    /// Door, window or opening: cut into the wall it lies in, or left on its own when there is none.
    private func addFitting(_ e: BoxElement) {
        let thickness = width(e)
        let name = Self.text(e.name)
        var placement = 0, depth = thickness
        var hole: Int?
        if let found = PlanTools.hostWall(of: e, among: walls.map { $0.element }) {
            let wall = walls[found.index]
            let sill = (e.center.z - e.height / 2) - (wall.element.center.z - wall.element.height / 2)
            let cut = place(in: wall.placement, at: Vec3(found.along, 0, sill), axis: up, x: east)
            let shape = product([block(e.length, wall.thickness + 0.02, e.height)])
            let opening = add("IFCOPENINGELEMENT(\(id()),$,\(name),\(e.kind == .opening ? note(e) : "$"),$,#\(cut),#\(shape),$,.OPENING.)")
            add("IFCRELVOIDSELEMENT(\(id()),$,$,$,#\(wall.id),#\(opening))")
            if e.kind == .opening { return }
            let play = max(0, (wall.thickness - thickness) / 2)
            placement = place(in: cut, at: Vec3(0, max(-play, min(play, found.across)), 0), axis: up, x: east)
            depth = min(thickness, wall.thickness)
            hole = opening
        } else {
            placement = upright(e)
        }
        let shape = product([block(e.length, depth, e.height)])
        let element: Int
        if e.kind == .opening {
            element = add("IFCBUILDINGELEMENTPROXY(\(id()),$,\(name),\(note(e)),'Opening',#\(placement),#\(shape),$,.NOTDEFINED.)")
        } else {
            let kind = e.kind == .door ? "DOOR" : "WINDOW"
            element = add("IFC\(kind)(\(id()),$,\(name),\(note(e)),$,#\(placement),#\(shape),$,\(number(e.height)),\(number(e.length)),.\(kind).,$,$)")
        }
        if let hole { add("IFCRELFILLSELEMENT(\(id()),$,$,$,#\(hole),#\(element))") }
        contained.append(element)
    }

    private func addSlab(_ e: BoxElement) {
        let type = "Scanned slab \(millimetres(e.height)) mm"
        let foot = upright(e)
        let shape = product([block(e.length, width(e), e.height)])
        let slab = add("IFCSLAB(\(id()),$,\(Self.text(e.name)),\(note(e)),\(Self.text(type)),#\(foot),#\(shape),$,.FLOOR.)")
        let use = layer(e.height, "AXIS3", offset: 0, name: type).use
        add("IFCRELASSOCIATESMATERIAL(\(id()),$,$,$,(#\(slab)),#\(use))")
        contained.append(slab)
    }

    /// Beam, duct, pipe or tray: the section is swept along the length. A pipe that is as wide as it is high is round.
    private func addRun(_ e: BoxElement, _ type: String, _ predefined: String) {
        let thickness = width(e), a = axisDirection(e)
        let start = Vec3(e.center.x - a.x * e.length / 2, e.center.y - a.y * e.length / 2, e.center.z - floor)
        let along = direction(a), across = direction(Vec3(-a.y, a.x, 0))
        let placement = place(in: level, at: start, axis: along, x: across)
        let isRound = e.kind == .pipe && abs(thickness - e.height) <= 0.1 * max(thickness, e.height)
        let section = isRound
            ? add("IFCCIRCLEPROFILEDEF(.AREA.,$,#\(centre),\(number((thickness + e.height) / 4)))")
            : rectangle(thickness, e.height)
        let end = add("IFCCARTESIANPOINT((0.,0.,\(number(e.length))))")
        let line = add("IFCPOLYLINE((#\(origin),#\(end)))")
        let axis = add("IFCSHAPEREPRESENTATION(#\(axes),'Axis','Curve3D',(#\(line)))")
        let shape = product([axis, sweep(section, e.length)])
        contained.append(add("\(type)(\(id()),$,\(Self.text(e.name)),\(note(e)),$,#\(placement),#\(shape),$,\(predefined))"))
    }

    private func addBlock(_ e: BoxElement, _ type: String, type objectType: String, end: String) {
        let foot = upright(e)
        let shape = product([block(e.length, width(e), e.height)])
        contained.append(add("\(type)(\(id()),$,\(Self.text(e.name)),\(note(e)),\(objectType),#\(foot),#\(shape),$\(end))"))
    }

    func finish() {
        for t in wallTypes {
            let made = layer(t.thickness, "AXIS2", offset: -t.thickness / 2, name: t.name)
            add("IFCRELASSOCIATESMATERIAL(\(id()),$,$,$,(\(list(t.members))),#\(made.use))")
            let type = add("IFCWALLTYPE(\(id()),$,\(Self.text(t.name)),$,$,$,$,$,$,.STANDARD.)")
            add("IFCRELASSOCIATESMATERIAL(\(id()),$,$,$,(#\(type)),#\(made.layers))")
            add("IFCRELDEFINESBYTYPE(\(id()),$,$,$,(\(list(t.members))),#\(type))")
        }
        guard !contained.isEmpty else { return }
        add("IFCRELCONTAINEDINSPATIALSTRUCTURE(\(id()),$,$,$,(\(list(contained))),#\(storey))")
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

    /// Placement at the foot of an upright element, x along its length.
    private func upright(_ e: BoxElement) -> Int {
        let along = direction(axisDirection(e))
        return place(in: level, at: Vec3(e.center.x, e.center.y, e.center.z - e.height / 2 - floor), axis: up, x: along)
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
        return notes.isEmpty ? "$" : Self.text(notes.joined(separator: "; "))
    }

    private func id() -> String { "'" + IFCGuid.new() + "'" }
    private func list(_ ids: [Int]) -> String { ids.map { "#\($0)" }.joined(separator: ",") }
    private func number(_ v: Double) -> String { String(format: "%.6f", v) }
    private func millimetres(_ v: Double) -> String { String(format: "%.0f", v * 1000) }

    /// STEP string: quotes and backslashes doubled, everything outside plain ASCII replaced.
    static func text(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "'": out += "''"
            case "\\": out += "\\\\"
            default: out.unicodeScalars.append(scalar.isASCII && scalar.value >= 32 ? scalar : "?")
            }
        }
        return "'" + out + "'"
    }
}
