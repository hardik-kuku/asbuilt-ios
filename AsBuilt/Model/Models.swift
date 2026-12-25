import Foundation
import AsBuiltCore

enum ScanKind: String, Codable, CaseIterable, Identifiable {
    case dense, room, object

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dense: return "Detailed scan"
        case .room: return "Room scan"
        case .object: return "Object scan"
        }
    }

    var subtitle: String {
        switch self {
        case .dense: return "Everything you can see: walls, beams, ducts and pipes. Gives points and a 3D surface. For a floor plan, use Room scan."
        case .room: return "One room. Finds walls, doors and windows. Gives a plan for AutoCAD and Revit."
        case .object: return "One object, from all sides. Gives a 3D model."
        }
    }

    var shortName: String {
        switch self {
        case .dense: return "Dense"
        case .room: return "Room"
        case .object: return "Object"
        }
    }

    var icon: String {
        switch self {
        case .dense: return "cube.transparent"
        case .room: return "square.split.bottomrightquarter"
        case .object: return "shippingbox"
        }
    }

    /// Patch radius for fitting planes when measuring in this kind of scan.
    var patchRadius: Double {
        switch self {
        case .dense: return Measurer.buildingPatchRadius
        case .room: return 0.10
        case .object: return Measurer.objectPatchRadius
        }
    }
}

struct ProjectRecord: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var createdAt: Date
    var folderName: String
    // Added in 0.4. Projects from older versions do not have them.
    var address: String? = nil
    var client: String? = nil
    var notes: String? = nil

    var details: ProjectDetails {
        ProjectDetails(name: name, address: address ?? "", client: client ?? "", notes: notes ?? "")
    }

    /// Address and client on one line, or nil when neither is known.
    var place: String? {
        let parts = [address, client].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// What the user types about a project.
struct ProjectDetails: Equatable {
    var name = ""
    var address = ""
    var client = ""
    var notes = ""

    /// The same without spaces and empty lines around the text.
    var cleaned: ProjectDetails {
        func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
        return ProjectDetails(name: trim(name), address: trim(address), client: trim(client), notes: trim(notes))
    }
}

struct ScanRecord: Codable, Identifiable, Hashable {
    var id: UUID
    var kind: ScanKind
    var createdAt: Date
    var folderName: String
    var device: String
    var deviceModel: String
    var iosVersion: String
    var passCount: Int
    var pointCount: Int
    var triangleCount: Int
    var voxelSize: Double?
    var maxDepth: Double?
    var notes: String
    /// Name given by the user, for example "Kitchen". Added in 0.4.
    var name: String? = nil

    var title: String {
        guard let name, !name.isEmpty else { return kind.title }
        return name
    }

    /// Written by `ProjectStore` when a scan folder had no record.
    var isRecovered: Bool { notes.hasPrefix("Recovered:") }
}

/// The digital laser meter (or caliper) used as field truth.
struct MeterInfo: Codable, Hashable {
    var name: String
    var accuracyMM: Double
    var bluetooth: Bool
}

/// One check distance measured on site with the digital meter.
struct ReferenceItem: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    /// Meter readings in metres; the average is used.
    var readings: [Double] = []
    /// Measure edge-to-edge / corner-to-corner instead of surface-to-surface.
    var pointToPoint = false
    var hint = ""

    var value: Double? {
        readings.isEmpty ? nil : readings.reduce(0, +) / Double(readings.count)
    }

    var spread: Double? {
        guard readings.count >= 2, let lo = readings.min(), let hi = readings.max() else { return nil }
        return hi - lo
    }
}

/// Project-wide field references: measured once, used to check every scan (every phone, every pass).
struct FieldReferences: Codable, Equatable {
    var meter: MeterInfo?
    var selfTest: [Double] = []
    var items: [ReferenceItem] = []
    /// Tool the self-test was made with. Nil in older files and when it was made with the chosen tool.
    var selfTestTool: String? = nil
    /// Stated accuracy of that tool. Two tools can have the same name. Nil in files from before 26 December 2026.
    var selfTestToolMM: Double? = nil

    /// Three readings of one tool say nothing about another one. Two devices with the same name and the same stated
    /// accuracy cannot be told apart here.
    var selfTestIsForThisTool: Bool {
        (selfTestTool == nil || selfTestTool == meter?.name) && (selfTestToolMM == nil || selfTestToolMM == meter?.accuracyMM)
    }

    /// Changes the tool. The readings of its test are kept, so that choosing the old tool again brings its test back.
    mutating func choose(_ new: MeterInfo?) {
        if let old = meter, !selfTest.isEmpty, selfTestTool == nil || (selfTestTool == old.name && selfTestToolMM == nil) {
            selfTestTool = old.name
            selfTestToolMM = old.accuracyMM
        }
        meter = new
    }

    /// Adds a reading to the self-test of the chosen tool. A test of another tool is replaced.
    mutating func addSelfTest(_ metres: Double) {
        if !selfTestIsForThisTool { selfTest = [] }
        selfTestTool = meter?.name
        selfTestToolMM = meter?.accuracyMM
        selfTest.append(metres)
    }

    var selfTestSpread: Double? {
        guard selfTest.count >= 2, let lo = selfTest.min(), let hi = selfTest.max() else { return nil }
        return hi - lo
    }

    var selfTestPassed: Bool {
        selfTestIsForThisTool && selfTest.count >= 3 && (selfTestSpread ?? 1) <= 0.003
    }

    var measuredItems: [ReferenceItem] { items.filter { $0.value != nil } }
}

/// A meter distance found in one scan.
struct ReferenceMatch: Codable, Hashable {
    var referenceID: UUID
    var pickA: PickResult
    var pickB: PickResult
    var distance: ScanDistance
    var passDistances: [Double]
    /// Points the distance was read from (`ScanStamp`). Nil in checks saved before build 8.
    var points: String? = nil
    /// The points of the scan have changed since. The distance must be read again.
    var outdated: Bool? = nil
}

struct ScanCheckup: Codable {
    var matches: [ReferenceMatch] = []
    var applyScale = false
    var result: AccuracyResult?
    var updatedAt = Date()

    /// Accuracy in mm that is counted with when no measuring tool is chosen.
    static let unknownToolMM = 3.0

    /// Marks the distances that were read from other points than the scan has now. True when a mark changed.
    /// - Parameter points: stamp of the points as they are now, nil when they cannot be read.
    /// - Parameter rebuilt: when the points were last written again after a decision about a held part. Checks from
    ///   before build 8 have no stamp, so only their date can tell.
    mutating func compare(points: String?, rebuilt: Date?) -> Bool {
        var changed = false
        for i in matches.indices {
            let old: Bool
            // Points that cannot be read are not the points the distance was read from.
            if let stamp = matches[i].points { old = stamp != points }
            else { old = matches[i].outdated == true || rebuilt.map { $0 > updatedAt.addingTimeInterval(2) } ?? false }
            if old != (matches[i].outdated ?? false) { matches[i].outdated = old; changed = true }
        }
        return changed
    }

    /// The matches that count: one for each distance that was measured by hand. When a distance was read more than once,
    /// the reading with the largest error counts.
    func used(with refs: FieldReferences) -> [ReferenceMatch] {
        var out: [ReferenceMatch] = [], place: [UUID: Int] = [:]
        for m in matches {
            guard let v = refs.items.first(where: { $0.id == m.referenceID })?.value, v.isFinite, v > 0, m.distance.value.isFinite else { continue }
            if let i = place[m.referenceID] {
                if abs(m.distance.value - v) > abs(out[i].distance.value - v) { out[i] = m }
            } else {
                place[m.referenceID] = out.count
                out.append(m)
            }
        }
        return out
    }

    /// This check with a result for exactly the distances that count. A saved result can be older than that.
    func current(with refs: FieldReferences) -> ScanCheckup {
        guard let result, result.count != used(with: refs).count else { return self }
        var out = self
        out.grade(with: refs)
        return out
    }

    /// Works out the result again from the matches and the distances as they are now. True when it changed.
    @discardableResult
    mutating func grade(with refs: FieldReferences) -> Bool {
        let before = try? JSONIO.encoder().encode(result)
        let tool = (refs.meter?.accuracyMM ?? Self.unknownToolMM) / 1000
        var conflicts: [String] = []
        let pairs: [CheckPair] = used(with: refs).compactMap { m in
            guard let item = refs.items.first(where: { $0.id == m.referenceID }), let v = item.value else { return nil }
            if matches.contains(where: { $0.referenceID == item.id && $0.outdated == true }) {
                conflicts.append("\(item.name): the points of this scan changed after this distance was read in 3D, or cannot be read now. Read it again.")
            }
            // Two right readings of one distance lie at most twice the tool's accuracy apart.
            if let spread = item.spread, spread > max(0.002, 2 * tool) + 1e-9 {
                conflicts.append("\(item.name): your readings are \(String(format: "%.1f", spread * 1000)) mm apart. Measure again and remove the wrong one.")
            }
            return CheckPair(name: item.name, reference: v, scan: m.distance.value, passValues: m.passDistances)
        }
        result = AccuracyAnalyzer.analyze(pairs, applyScale: applyScale, referenceAccuracy: tool)
        let known = result?.holds ?? []
        if !conflicts.isEmpty { result?.holds = known + conflicts }
        guard (try? JSONIO.encoder().encode(result)) != before else { return false }
        updatedAt = Date()
        return true
    }
}

enum FileNames {
    /// Safe folder / file name part.
    static func safe(_ s: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let cleaned = String(s.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        let trimmed = cleaned.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "Project" : String(trimmed.prefix(40))
    }

    static func stamp(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HHmmss"
        return f.string(from: date)
    }
}

enum JSONIO {
    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    static func write<T: Encodable>(_ value: T, to url: URL) throws {
        try encoder().encode(value).write(to: url, options: .atomic)
    }

    static func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder().decode(type, from: data)
    }
}
