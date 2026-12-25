import Foundation

/// Finds beams, columns, walls, wide ceiling drops and long overhead runs in a scan, and keeps every other shape as
/// its own piece.
///
/// Nothing here is certified: a person has to check every element. A size that was not seen gets a remark and is never
/// made up. Beams and walls have to follow the two main directions of the building; anything else stays an object.
/// Reference with the results on simulated scans: `07 Element Detection`.
public enum ElementDetector {
    public struct Element: Hashable, Sendable {
        /// `.beam`, `.slab` (a wide drop in the ceiling), `.wall`, `.column`, `.duct` (a long run near the ceiling) or `.object`.
        public var kind: BoxElement.Kind
        /// Round column: length = thickness = diameter.
        public var isRound: Bool
        /// Z up, metres.
        public var center: Vec3
        /// Horizontal unit vector along the length.
        public var xAxis: Vec3
        public var length: Double
        public var height: Double
        /// 0 for a wall seen from one side.
        public var thickness: Double
        /// Side faces seen (beams and rectangular columns).
        public var facesSeen: Int?
        /// Share of the length that was really scanned (beams and walls).
        public var seenShare: Double?
        /// Points on the element, after thinning to one per 2 cm.
        public var pointCount: Int
        /// Everything a person should check.
        public var remarks: [Remark]
    }

    public enum Remark: Hashable, Codable, Sendable {
        /// Beam: the other side is taken from the underside only.
        case oneSideSeen
        /// A wide drop in the ceiling (bulkhead), not a beam.
        case wideDrop
        /// Wall: only one face was scanned.
        case thicknessNotSeen
        /// Seen up to this height above the floor only; it may go on.
        case topNotSeen(Double)
        /// Nothing above it is known.
        case heightFromHighestPoint
        /// How many of the 4 sides of a column.
        case facesSeen(Int)
        /// The part inside the wall is not seen.
        case attachedToWall
        /// Share of the length; the gaps were bridged.
        case partlyScanned(Double)
        /// Kept as scanned.
        case notRecognised
        /// Pipe, duct or cable tray: the type has to be confirmed.
        case overheadRun

        /// One sentence for the user.
        public var text: String {
            switch self {
            case .oneSideSeen: return "Only one side was scanned, so the width comes from the underside."
            case .wideDrop: return "This is a wide drop in the ceiling, not a beam."
            case .thicknessNotSeen: return "Only one face was scanned, so the thickness is not known."
            case .topNotSeen(let height): return String(format: "It was scanned up to %.2f m above the floor only and may go on.", height)
            case .heightFromHighestPoint: return "The top was not seen, so the height ends at the highest scanned point."
            case .facesSeen(let count): return "Only \(count) of the 4 sides \(count == 1 ? "was" : "were") scanned."
            case .attachedToWall: return "It touches a wall, and the part inside the wall is not seen."
            case .partlyScanned(let share): return String(format: "Only %.0f %% of the length was scanned; the gaps were filled in.", share * 100)
            case .notRecognised: return "The shape was not recognised and is kept as scanned."
            case .overheadRun: return "This long run near the ceiling may be a pipe, a duct or a cable tray: please confirm."
            }
        }
    }

    public struct Result: Sendable {
        /// Elevations; nil when not seen. Without a floor no elements are looked for.
        public var floor: Double?
        public var ceiling: Double?
        /// Main direction of the building, degrees 0 ..< 90.
        public var direction: Double
        public var elements: [Element]
        /// Points inside the region, and all others: outside it or with broken coordinates.
        public var kept: Int
        public var leftOut: Int
    }

    /// `cloud` as the app stores it: Y up, metres.
    public static func find(in cloud: PointCloud, region: ScanRegion? = nil) -> Result {
        find(count: cloud.count, region: region) { cloud.point($0).zUp }
    }

    /// The same for Z-up points.
    static func find(_ points: [Vec3], region: ScanRegion? = nil) -> Result {
        find(count: points.count, region: region) { points[$0] }
    }

    private static func find(count: Int, region: ScanRegion?, point: (Int) -> Vec3) -> Result {
        let scan = BuildingScan(count: count, region: region, point: point)
        let levels = scan.floorAndCeiling()
        var degrees = (scan.direction * 180 / Double.pi).truncatingRemainder(dividingBy: 90)
        if degrees < 0 { degrees += 90 }
        if degrees >= 90 { degrees = 0 } // a tiny negative angle, rounded
        var result = Result(floor: levels.floor, ceiling: levels.ceiling, direction: degrees, elements: [],
                            kept: scan.kept, leftOut: count - scan.kept)
        guard let floor = levels.floor else { return result }
        var detection = Detection(scan, floor: floor, ceiling: levels.ceiling)
        detection.findBeams()
        let rest = detection.findWalls()
        detection.findColumns(rest)
        detection.keepOthers()
        let found = detection.beams + detection.walls + detection.columns + detection.others
        result.elements = found.map { scan.placed($0) }
        return result
    }
}

/// Settings of the reference, metres. They come from simulated scans and still have to be checked on real ones.
enum DetectorSettings {
    /// One point is kept per cube of this size.
    static let thinning = 0.02
    /// Cubes in which the direction of a surface is estimated.
    static let facingCell = 0.12
    static let wideFacingCell = 0.2
    /// Flat: the smallest spread is less than this share of the middle one.
    static let flatness = 0.35
    /// Upward part of the direction a surface faces: above this it is level, below `upright` it stands.
    static let level = 0.9
    static let upright = 0.3
    /// Undersides of beams start this far above the floor.
    static let lowestUnderside = 1.8
    /// Plan grids for undersides and for upright surfaces.
    static let undersideCell = 0.05
    static let uprightCell = 0.04
    /// Upright surface has to be there in this share of all height slices; scans have holes.
    static let slice = 0.25
    static let sliceShare = 0.5
    static let shortestBeam = 0.8
    static let shortestWall = 1.0
    static let beamWidth = 0.10...1.20
    static let columnWidth = 0.12...1.20
    /// Unscanned length that is bridged inside one beam or wall.
    static let bridgedGap = 1.0
    /// Below this share a partly scanned length gets a remark.
    static let wellScanned = 0.7
}

/// One search through one scan, in the coordinates of `BuildingScan`. Every step builds on the ones before it.
struct Detection {
    typealias Element = ElementDetector.Element

    let scan: BuildingScan
    let floor: Double
    let ceiling: Double?
    /// Points that belong to something already found.
    var isUsed: [Bool]
    var beams: [Element] = []
    var walls: [Element] = []
    var columns: [Element] = []
    var others: [Element] = []

    init(_ scan: BuildingScan, floor: Double, ceiling: Double?) {
        self.scan = scan
        self.floor = floor
        self.ceiling = ceiling
        let top = ceiling ?? .infinity
        isUsed = zip(scan.points, scan.surfaces).map { p, surface in
            surface.contains(.level) && (abs(p.z - floor) < 0.04 || abs(p.z - top) < 0.04)
        }
    }

    mutating func use(_ numbers: [Int]) {
        for i in numbers { isUsed[i] = true }
    }
}

extension ElementDetector.Element {
    /// The direction of its length while it is still in the coordinates of `BuildingScan`.
    var axis: PlanAxis { xAxis.x > 0.5 ? .x : .y }
    var bottom: Double { center.z - height / 2 }

    /// Distance in plan from the centre: along the length, and across it.
    func distance(to p: Vec3) -> (along: Double, across: Double) {
        (abs(axis.along(p) - axis.along(center)), abs(axis.across(p) - axis.across(center)))
    }

    /// Notes how much of the length was seen, in whole percent.
    mutating func setSeenShare(_ share: Double) {
        let rounded = (min(1, share) * 100).rounded() / 100
        seenShare = rounded
        if rounded < DetectorSettings.wellScanned { remarks.append(.partlyScanned(rounded)) }
    }
}
