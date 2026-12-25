import Foundation

/// A building element as a box, in Z-up project coordinates (metres).
///
/// It comes from Apple RoomPlan, from `ElementDetector`, or from a person who typed it in. Blocks such as walls, columns
/// and furniture stand upright on `length` x `thickness`. Runs such as beams, pipes and ducts have the cross-section
/// `thickness` x `height` along `length`, and may slope.
public struct BoxElement: Hashable, Codable, Sendable {
    /// Finer types are kept in `category` (see `ElementType`). A new case here would make older app versions refuse the file.
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case wall, door, window, opening, object, beam, column, slab, duct, pipe, cableTray, equipment, fireProtection

        /// The section is swept along the length. Everything else stands upright on its plan outline.
        public var isRun: Bool { self == .beam || self == .duct || self == .pipe || self == .cableTray }
    }

    public enum Section: String, Codable, Sendable { case rectangular, round }

    public enum Origin: String, Codable, Sendable { case roomScan, detected, manual }

    /// What a person decided. An element that was left out stays in the file and can come back.
    public enum Review: String, Codable, Sendable { case confirmed, leftOut }

    public var kind: Kind
    public var name: String
    /// Centre of the element (Z up).
    public var center: Vec3
    /// Horizontal unit direction along the element's length.
    public var xAxis: Vec3
    public var length: Double
    public var height: Double
    /// Thickness across the element (0 when only a face was scanned).
    public var thickness: Double
    /// Key of an `ElementType`, or the name RoomPlan gives an object (table, sofa ...).
    public var category: String?
    /// How sure the size and place are, in words: RoomPlan's confidence, what was not seen, what was typed in.
    public var confidence: String?
    /// Side of the centre plane with the scanned face of a wall: 1 along `planNormal`, -1 against it.
    /// Nil in files from builds before 7; `PlanTools.scannedSide` then works it out the way those builds did.
    public var scannedSide: Double?

    // Added after the first releases: all optional, so older files still open.

    /// Stays the same when the element is renamed, edited or exported again.
    public var id: UUID?
    /// Shape of the cross-section. Nil: rectangular.
    public var section: Section?
    /// Rise of the length above the horizontal in degrees; 90 is a riser. Nil: level.
    public var pitch: Double?
    public var origin: Origin?
    public var review: Review?
    /// Typed in by a person.
    public var details: ElementDetails?

    public init(kind: Kind, name: String, center: Vec3, xAxis: Vec3, length: Double, height: Double,
                thickness: Double, category: String? = nil, confidence: String? = nil, scannedSide: Double? = nil,
                id: UUID? = nil, section: Section? = nil, pitch: Double? = nil, origin: Origin? = nil) {
        self.kind = kind
        self.name = name
        self.center = center
        self.xAxis = xAxis
        self.length = length
        self.height = height
        self.thickness = thickness
        self.category = category
        self.confidence = confidence
        self.scannedSide = scannedSide
        self.id = id
        self.section = section
        self.pitch = pitch
        self.origin = origin
    }

    /// A pipe without a recorded section is round when it is as wide as high: that is how pipes used to be typed in.
    public var isRound: Bool {
        if let section { return section == .round }
        return kind == .pipe && thickness > 0 && abs(thickness - height) <= 0.1 * max(thickness, height)
    }
    public var isLeftOut: Bool { review == .leftOut }

    /// Horizontal normal (90 degrees left of `xAxis`).
    public var planNormal: Vec3 { Vec3(-xAxis.y, xAxis.x, 0) }

    /// True when no thickness was observed: none recorded, or the placeholder from
    /// `PlanTools.solidWalls` is still in place. Exports must label such geometry as assumed.
    public var isThicknessAssumed: Bool {
        thickness <= 0.005
            || ((confidence?.contains(PlanTools.assumedThicknessNote) ?? false)
                && abs(thickness - PlanTools.defaultWallThickness) < 1e-9)
    }

    /// Ends of a level element in plan. For a sloping one use `axisStart` and `axisEnd`.
    public var planStart: Vec3 { center - xAxis * (length / 2) }
    public var planEnd: Vec3 { center + xAxis * (length / 2) }
}

/// What a person knows about an element beyond its shape. The app never guesses any of this.
public struct ElementDetails: Hashable, Codable, Sendable {
    /// Label on drawings, for example B1 or C3.
    public var mark: String?
    /// Storey of the building.
    public var level: String?
    public var material: String?
    /// Service it belongs to, for example chilled water supply.
    public var system: String?
    public var condition: String?
    public var note: String?
    /// File names in the scan folder.
    public var photos: [String]?

    public init(mark: String? = nil, level: String? = nil, material: String? = nil, system: String? = nil,
                condition: String? = nil, note: String? = nil, photos: [String]? = nil) {
        self.mark = mark
        self.level = level
        self.material = material
        self.system = system
        self.condition = condition
        self.note = note
        self.photos = photos
    }

    public var isEmpty: Bool {
        let texts: [String?] = [mark, level, material, system, condition, note]
        return texts.allSatisfy { ($0 ?? "").isEmpty } && (photos ?? []).isEmpty
    }
}

// MARK: Geometry in space

extension BoxElement {
    /// Horizontal direction of the length.
    private var heading: Vec3 {
        let a = Vec3(xAxis.x, xAxis.y, 0)
        return a.length > 1e-9 ? a.normalized : Vec3(1, 0, 0)
    }

    private var rise: Double {
        guard let pitch, pitch.isFinite else { return 0 }
        return pitch * Double.pi / 180
    }

    public var isSloping: Bool { abs(rise) > 1e-6 }

    /// Direction of the length in space.
    public var axis: Vec3 { isSloping ? heading * cos(rise) + Vec3(0, 0, sin(rise)) : heading }
    /// Direction of the height: straight up unless the element slopes.
    public var up: Vec3 { isSloping ? heading * -sin(rise) + Vec3(0, 0, cos(rise)) : Vec3(0, 0, 1) }

    public var axisStart: Vec3 { center - axis * (length / 2) }
    public var axisEnd: Vec3 { center + axis * (length / 2) }

    /// Highest and lowest point.
    public var top: Double { center.z + (abs(axis.z) * length + abs(up.z) * height) / 2 }
    public var bottom: Double { center.z - (abs(axis.z) * length + abs(up.z) * height) / 2 }

    /// Fall of a run, in metres per metre of plan length. Nil for a riser.
    public var slope: Double? { abs(cos(rise)) < 0.02 ? nil : tan(rise) }

    /// The eight corners of the box, the four at the start of the length first.
    public var corners: [Vec3] {
        let along = axis * (length / 2), across = planNormal.normalized * (max(thickness, 0) / 2), high = up * (height / 2)
        var out: [Vec3] = []
        for end in [-1.0, 1.0] {
            for (a, h) in [(-1.0, -1.0), (1.0, -1.0), (1.0, 1.0), (-1.0, 1.0)] {
                let p = center + along * end
                out.append(p + across * a + high * h)
            }
        }
        return out
    }

    /// Outline seen from above, for drawings. A round column or riser is given as a polygon.
    public func planOutline(minimumWidth: Double = 0.02) -> [Vec3] {
        let width = max(thickness, minimumWidth)
        let isUpright = !kind.isRun || abs(cos(rise)) < 0.02
        if isRound, isUpright {
            let radius = max(width, kind.isRun ? height : length) / 2
            return (0..<24).map { (k: Int) -> Vec3 in
                let angle = Double(k) * Double.pi / 12
                return Vec3(center.x + radius * cos(angle), center.y + radius * sin(angle), center.z)
            }
        }
        let reach = (abs(cos(rise)) * length + abs(sin(rise)) * height) / 2
        let a = heading * reach, n = Vec3(-heading.y, heading.x, 0) * (width / 2)
        return [center - a - n, center + a - n, center + a + n, center - a + n]
    }

    /// Solid content in cubic metres. Zero when a size is unknown.
    public var volume: Double {
        guard length > 0, height > 0, thickness > 0 else { return 0 }
        guard isRound else { return length * height * thickness }
        let round = Double.pi / 4
        return kind.isRun ? round * thickness * height * length : round * length * thickness * height
    }

    /// Before a slope could be entered, a riser was typed in as a small plan size with a large height.
    /// This is the same box, described as a run that goes up.
    public var asRiser: BoxElement {
        guard kind.isRun, kind != .beam, pitch == nil, length > 0, height > 2 * length, height > 2 * thickness else { return self }
        var out = self
        out.length = height
        out.height = length
        out.pitch = 90
        return out
    }

    /// Can it be drawn and exported?
    public var isValid: Bool {
        let sizes = [length, height, thickness, center.x, center.y, center.z, xAxis.x, xAxis.y, pitch ?? 0]
        return sizes.allSatisfy { $0.isFinite } && length > 0 && height > 0 && thickness >= 0
    }
}

// MARK: Identity

extension BoxElement {
    /// Gives every element an ID. Elements of older files get one that is worked out from their content, so two exports
    /// of the same project can still be compared.
    public static func withIDs(_ elements: [BoxElement]) -> [BoxElement] {
        var used = Set<UUID>()
        return elements.map { e in
            var out = e
            var id = e.id ?? e.contentID(copy: 0)
            var copy = 1
            while !used.insert(id).inserted {
                id = e.contentID(copy: copy)
                copy += 1
            }
            out.id = id
            return out
        }
    }

    private func contentID(copy: Int) -> UUID {
        func mm(_ v: Double) -> String { v.isFinite && abs(v) < 1e9 ? String(Int64((v * 1000).rounded())) : "-" }
        let sizes = [center.x, center.y, center.z, length, height, thickness].map(mm).joined(separator: ",")
        let text = "\(kind.rawValue)|\(name)|\(sizes)|\(copy)"
        /// FNV-1a with two different starts makes 128 bits.
        func hash(_ start: UInt64) -> UInt64 {
            var h = start
            for b in text.utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 }
            return h ^ (h >> 29)
        }
        let a = hash(0xcbf2_9ce4_8422_2325), b = hash(0x9ae1_6a3b_2f90_404f)
        func byte(_ v: UInt64, _ k: UInt64) -> UInt8 { UInt8(truncatingIfNeeded: v >> (8 * k)) }
        return UUID(uuid: (byte(a, 7), byte(a, 6), byte(a, 5), byte(a, 4), byte(a, 3), byte(a, 2), (byte(a, 1) & 0x0f) | 0x80, byte(a, 0),
                           (byte(b, 7) & 0x3f) | 0x80, byte(b, 6), byte(b, 5), byte(b, 4), byte(b, 3), byte(b, 2), byte(b, 1), byte(b, 0)))
    }
}
