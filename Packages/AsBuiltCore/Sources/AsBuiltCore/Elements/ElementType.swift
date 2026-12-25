import Foundation

/// A type a person can choose for an element, with its place in BIM and CAD files.
///
/// The `key` is stored in `BoxElement.category`. App versions that do not know a key still open the file and show the
/// element by its `kind`. The keys of furniture are the names Apple RoomPlan uses.
public struct ElementType: Hashable, Sendable, Identifiable {
    public enum Discipline: String, Codable, CaseIterable, Sendable {
        case architecture, structure, mechanical, electrical, plumbing, fire, interior

        public var title: String { self == .fire ? "Fire protection" : rawValue.capitalized }
    }

    public let key: String
    public let title: String
    public let kind: BoxElement.Kind
    public let discipline: Discipline
    /// Usual cross-section.
    public let isRound: Bool
    /// IFC4 class and predefined type.
    let ifc: String, ifcType: String?
    /// Layer in the DXF plan.
    let layer: String

    public var id: String { key }

    fileprivate init(_ key: String, _ title: String, _ kind: BoxElement.Kind, _ discipline: Discipline,
                     _ ifc: String, _ ifcType: String?, _ layer: String, round: Bool = false) {
        self.key = key
        self.title = title
        self.kind = kind
        self.discipline = discipline
        self.ifc = ifc
        self.ifcType = ifcType
        self.layer = layer
        isRound = round
    }

    /// The type of an element: its category, or the plain type of its kind.
    public static func of(_ e: BoxElement) -> ElementType {
        if let key = e.category, let known = byKey[key], known.kind == e.kind { return known }
        return plain(e.kind)
    }

    /// What an element of this kind is when nothing more is known.
    public static func plain(_ kind: BoxElement.Kind) -> ElementType {
        all.first { $0.kind == kind } ?? all[0]
    }

    /// The first type of each kind is its plain type. Walls, doors, windows and openings have their own IFC code.
    public static let all: [ElementType] = architecture + structure + mechanical + electrical + plumbing + fire + interior

    private static let byKey: [String: ElementType] = Dictionary(all.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })

    private static let architecture: [ElementType] = [
        ElementType("wall", "Wall", .wall, .architecture, "IFCWALL", "STANDARD", "A-WALL"),
        ElementType("partition", "Partition", .wall, .architecture, "IFCWALL", "PARTITIONING", "A-WALL"),
        ElementType("glassPartition", "Glass partition", .wall, .architecture, "IFCWALL", "PARTITIONING", "A-WALL"),
        ElementType("door", "Door", .door, .architecture, "IFCDOOR", "DOOR", "A-DOOR"),
        ElementType("window", "Window", .window, .architecture, "IFCWINDOW", "WINDOW", "A-GLAZ"),
        ElementType("opening", "Opening", .opening, .architecture, "IFCOPENINGELEMENT", "OPENING", "A-OPEN"),
        ElementType("niche", "Niche or recess", .opening, .architecture, "IFCOPENINGELEMENT", "RECESS", "A-OPEN")
    ]

    private static let structure: [ElementType] = [
        ElementType("beam", "Beam", .beam, .structure, "IFCBEAM", "BEAM", "S-BEAM"),
        ElementType("steelBeam", "Steel beam", .beam, .structure, "IFCBEAM", "BEAM", "S-BEAM"),
        ElementType("lintel", "Lintel", .beam, .structure, "IFCBEAM", "LINTEL", "S-BEAM"),
        ElementType("brace", "Brace", .beam, .structure, "IFCMEMBER", "BRACE", "S-BRAC"),
        ElementType("column", "Column", .column, .structure, "IFCCOLUMN", "COLUMN", "S-COLS"),
        ElementType("steelColumn", "Steel column", .column, .structure, "IFCCOLUMN", "COLUMN", "S-COLS"),
        ElementType("slab", "Slab", .slab, .structure, "IFCSLAB", "FLOOR", "S-SLAB"),
        ElementType("roof", "Roof slab", .slab, .structure, "IFCSLAB", "ROOF", "S-SLAB"),
        ElementType("foundation", "Foundation", .slab, .structure, "IFCFOOTING", "NOTDEFINED", "S-FNDN"),
        ElementType("ceilingDrop", "Ceiling drop", .slab, .architecture, "IFCCOVERING", "CEILING", "A-CLNG"),
        ElementType("falseCeiling", "False ceiling", .slab, .architecture, "IFCCOVERING", "CEILING", "A-CLNG"),
        ElementType("ramp", "Ramp", .slab, .architecture, "IFCRAMP", "NOTDEFINED", "A-FLOR-STRS")
    ]

    private static let mechanical: [ElementType] = [
        ElementType("duct", "Duct", .duct, .mechanical, "IFCDUCTSEGMENT", "NOTDEFINED", "M-DUCT"),
        ElementType("roundDuct", "Round duct", .duct, .mechanical, "IFCDUCTSEGMENT", "NOTDEFINED", "M-DUCT", round: true),
        // The trade of a plain "equipment" is not known, so it stays in a neutral class.
        ElementType("equipment", "Equipment", .equipment, .mechanical, "IFCDISTRIBUTIONELEMENT", nil, "M-EQPM"),
        ElementType("ductFitting", "Duct fitting", .equipment, .mechanical, "IFCDUCTFITTING", "NOTDEFINED", "M-DUCT"),
        ElementType("diffuser", "Diffuser or grille", .equipment, .mechanical, "IFCAIRTERMINAL", "NOTDEFINED", "M-EQPM"),
        ElementType("airConditioner", "Air conditioner", .equipment, .mechanical, "IFCUNITARYEQUIPMENT", "SPLITSYSTEM", "M-EQPM"),
        ElementType("airHandler", "Air handling unit", .equipment, .mechanical, "IFCUNITARYEQUIPMENT", "AIRHANDLER", "M-EQPM"),
        ElementType("fan", "Fan", .equipment, .mechanical, "IFCFAN", "NOTDEFINED", "M-EQPM"),
        ElementType("support", "Support or hanger", .equipment, .mechanical, "IFCDISCRETEACCESSORY", "BRACKET", "M-EQPM")
    ]

    private static let electrical: [ElementType] = [
        ElementType("cableTray", "Cable tray", .cableTray, .electrical, "IFCCABLECARRIERSEGMENT", "CABLETRAYSEGMENT", "E-TRAY"),
        ElementType("conduit", "Conduit", .cableTray, .electrical, "IFCCABLECARRIERSEGMENT", "CONDUITSEGMENT", "E-TRAY", round: true),
        ElementType("distributionBoard", "Distribution board", .equipment, .electrical, "IFCELECTRICDISTRIBUTIONBOARD", "DISTRIBUTIONBOARD", "E-EQPM"),
        ElementType("light", "Light fitting", .equipment, .electrical, "IFCLIGHTFIXTURE", "NOTDEFINED", "E-LITE"),
        ElementType("socket", "Socket", .equipment, .electrical, "IFCOUTLET", "POWEROUTLET", "E-POWR"),
        ElementType("lightSwitch", "Switch", .equipment, .electrical, "IFCSWITCHINGDEVICE", "NOTDEFINED", "E-POWR"),
        ElementType("junctionBox", "Junction box", .equipment, .electrical, "IFCJUNCTIONBOX", "NOTDEFINED", "E-POWR")
    ]

    private static let plumbing: [ElementType] = [
        ElementType("pipe", "Pipe", .pipe, .plumbing, "IFCPIPESEGMENT", "NOTDEFINED", "P-PIPE", round: true),
        ElementType("waterPipe", "Water pipe", .pipe, .plumbing, "IFCPIPESEGMENT", "NOTDEFINED", "P-PIPE", round: true),
        ElementType("drainPipe", "Drain pipe", .pipe, .plumbing, "IFCPIPESEGMENT", "NOTDEFINED", "P-PIPE", round: true),
        ElementType("pipeFitting", "Pipe fitting", .equipment, .plumbing, "IFCPIPEFITTING", "NOTDEFINED", "P-PIPE"),
        ElementType("valve", "Valve", .equipment, .plumbing, "IFCVALVE", "NOTDEFINED", "P-PIPE"),
        ElementType("pump", "Pump", .equipment, .plumbing, "IFCPUMP", "NOTDEFINED", "P-EQPM"),
        ElementType("tank", "Tank", .equipment, .plumbing, "IFCTANK", "NOTDEFINED", "P-EQPM")
    ]

    private static let fire: [ElementType] = [
        ElementType("fireProtection", "Fire protection", .fireProtection, .fire, "IFCDISTRIBUTIONELEMENT", nil, "F-EQPM"),
        ElementType("sprinkler", "Sprinkler head", .fireProtection, .fire, "IFCFIRESUPPRESSIONTERMINAL", "SPRINKLER", "F-EQPM"),
        ElementType("hydrant", "Hydrant", .fireProtection, .fire, "IFCFIRESUPPRESSIONTERMINAL", "FIREHYDRANT", "F-EQPM"),
        ElementType("hoseReel", "Hose reel", .fireProtection, .fire, "IFCFIRESUPPRESSIONTERMINAL", "HOSEREEL", "F-EQPM"),
        ElementType("extinguisher", "Fire extinguisher", .fireProtection, .fire, "IFCFIRESUPPRESSIONTERMINAL", "USERDEFINED", "F-EQPM"),
        ElementType("smokeDetector", "Smoke detector", .fireProtection, .fire, "IFCSENSOR", "SMOKESENSOR", "F-EQPM"),
        ElementType("fireAlarm", "Alarm device", .fireProtection, .fire, "IFCALARM", "NOTDEFINED", "F-EQPM"),
        ElementType("sprinklerPipe", "Sprinkler pipe", .pipe, .fire, "IFCPIPESEGMENT", "NOTDEFINED", "F-PIPE", round: true)
    ]

    private static let interior: [ElementType] = [
        ElementType("object", "Object", .object, .interior, "IFCBUILDINGELEMENTPROXY", "NOTDEFINED", "A-FURN"),
        ElementType("stairs", "Stairs", .object, .architecture, "IFCSTAIR", "NOTDEFINED", "A-FLOR-STRS"),
        ElementType("railing", "Railing", .object, .architecture, "IFCRAILING", "NOTDEFINED", "A-FLOR-HRAL"),
        ElementType("sink", "Sink", .object, .plumbing, "IFCSANITARYTERMINAL", "SINK", "P-FIXT"),
        ElementType("toilet", "Toilet", .object, .plumbing, "IFCSANITARYTERMINAL", "TOILETPAN", "P-FIXT"),
        ElementType("bathtub", "Bathtub", .object, .plumbing, "IFCSANITARYTERMINAL", "BATH", "P-FIXT"),
        ElementType("table", "Table", .object, .interior, "IFCFURNITURE", "TABLE", "A-FURN"),
        ElementType("chair", "Chair", .object, .interior, "IFCFURNITURE", "CHAIR", "A-FURN"),
        ElementType("sofa", "Sofa", .object, .interior, "IFCFURNITURE", "SOFA", "A-FURN"),
        ElementType("bed", "Bed", .object, .interior, "IFCFURNITURE", "BED", "A-FURN"),
        ElementType("storage", "Cabinet or shelf", .object, .interior, "IFCFURNITURE", "SHELF", "A-FURN"),
        ElementType("wardrobe", "Wardrobe", .object, .interior, "IFCFURNITURE", "NOTDEFINED", "A-FURN"),
        ElementType("counter", "Counter", .object, .interior, "IFCFURNITURE", "NOTDEFINED", "A-FURN"),
        ElementType("refrigerator", "Refrigerator", .object, .interior, "IFCELECTRICAPPLIANCE", "REFRIGERATOR", "A-FURN"),
        ElementType("stove", "Stove", .object, .interior, "IFCELECTRICAPPLIANCE", "NOTDEFINED", "A-FURN"),
        ElementType("oven", "Oven", .object, .interior, "IFCELECTRICAPPLIANCE", "NOTDEFINED", "A-FURN"),
        ElementType("dishwasher", "Dishwasher", .object, .interior, "IFCELECTRICAPPLIANCE", "DISHWASHER", "A-FURN"),
        ElementType("washerDryer", "Washer or dryer", .object, .interior, "IFCELECTRICAPPLIANCE", "WASHINGMACHINE", "A-FURN"),
        ElementType("television", "Television", .object, .interior, "IFCAUDIOVISUALAPPLIANCE", "DISPLAY", "A-FURN"),
        ElementType("fireplace", "Fireplace", .object, .interior, "IFCBUILDINGELEMENTPROXY", "NOTDEFINED", "A-FURN")
    ]
}

/// One size of an element, named the way people on site name it.
public struct ElementSize: Hashable, Sendable {
    public enum Field: Hashable, Sendable { case length, height, thickness, diameter }

    public let title: String
    public let field: Field

    init(_ title: String, _ field: Field) {
        self.title = title
        self.field = field
    }

    /// The sizes to show and ask for, most important first. The same box field means different things: the thickness of
    /// a slab is its `height`, the height of a column is not its `length`.
    public static func fields(for e: BoxElement) -> [ElementSize] {
        let round = e.isRound
        switch e.kind {
        case .wall: return [.init("Length", .length), .init("Height", .height), .init("Thickness", .thickness)]
        case .door, .window, .opening: return [.init("Width", .length), .init("Height", .height), .init("Depth in the wall", .thickness)]
        case .beam: return round ? [.init("Length", .length), .init("Diameter", .diameter)]
            : [.init("Length", .length), .init("Width", .thickness), .init("Depth", .height)]
        case .column: return round ? [.init("Height", .height), .init("Diameter", .diameter)]
            : [.init("Height", .height), .init("Width", .length), .init("Depth", .thickness)]
        case .slab: return [.init("Length", .length), .init("Width", .thickness), .init("Thickness", .height)]
        case .duct, .pipe, .cableTray: return round ? [.init("Length", .length), .init("Diameter", .diameter)]
            : [.init("Length", .length), .init("Width", .thickness), .init("Height", .height)]
        case .object, .equipment, .fireProtection: return round ? [.init("Height", .height), .init("Diameter", .diameter)]
            : [.init("Length", .length), .init("Width", .thickness), .init("Height", .height)]
        }
    }
}

extension BoxElement {
    public subscript(size: ElementSize.Field) -> Double {
        get {
            switch size {
            case .length: return length
            case .height: return height
            case .thickness, .diameter: return thickness
            }
        }
        set {
            switch size {
            case .length: length = newValue
            case .height: height = newValue
            case .thickness: thickness = newValue
            case .diameter:
                thickness = newValue
                if kind.isRun { height = newValue } else { length = newValue }
            }
        }
    }

    /// The same element with another type. A type that is usually round makes it round only when it was as wide as high.
    public func changed(to type: ElementType) -> BoxElement {
        var out = self
        let across = type.kind.isRun ? height : length
        let isEven = abs(across - thickness) <= 0.1 * max(across, thickness)
        out.kind = type.kind
        // The plain type needs no category, and older versions show its kind anyway.
        out.category = type == ElementType.plain(type.kind) ? nil : type.key
        out.section = type.isRound && isEven ? .round : (type.kind == .column || type.kind.isRun ? section : nil)
        if !type.kind.isRun && type.kind != .slab { out.pitch = nil }
        return out
    }
}
