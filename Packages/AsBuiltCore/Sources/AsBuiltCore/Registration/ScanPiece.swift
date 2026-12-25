import Foundation

/// About eight seconds of scanning, analysed once and never changed.
/// Tracking hardly drifts inside such a piece, so it can be treated as rigid.
public final class ScanPiece: Sendable {
    /// Fewer samples than this say nothing about the position.
    static let minimumSamples = 60

    /// Seconds, on the clock of the frames.
    public let start: Double
    public let end: Double
    /// Surface samples: one per 2 cm cell and one per 4 cm cell.
    let surface: SurfaceCloud
    let coarse: [SurfaceSample]
    /// Selections with every facing direction represented: 4 cm samples for the solver, 2 cm samples for the evidence.
    let solverSamples: [SurfaceSample]
    let evidenceSamples: [SurfaceSample]
    let bounds: Bounds
    let center: Vec3
    /// Main wall direction.
    let axis: Vec3
    /// Every third depth frame.
    let glances: [DepthGlance]
    /// Phone position in the first frame.
    let firstCamera: Vec3

    init(samples: [SurfaceSample], glances: [DepthGlance], firstCamera: Vec3, start: Double, end: Double) {
        self.start = start
        self.end = end
        self.firstCamera = firstCamera
        self.glances = glances
        surface = SurfaceCloud(samples)
        coarse = SampleAverager(samples, cell: PieceGrid.coarseCell).samples()
        var box = Bounds()
        var sum = Vec3.zero
        for s in samples {
            box.add(s.position)
            sum = sum + s.position
        }
        bounds = box
        center = samples.isEmpty ? .zero : sum / Double(samples.count)
        axis = Facing.mainAxis(coarse)
        solverSamples = Facing.balance(Facing.spread(coarse, limit: 8, axis: axis), walls: 200, flat: 200, axis: axis)
        evidenceSamples = Facing.balance(Facing.spread(samples, limit: 16, axis: axis), walls: 400, flat: 400, axis: axis)
    }

    /// Enough surface to judge where it belongs?
    var isJudged: Bool { surface.samples.count >= ScanPiece.minimumSamples }
}

/// Grid sizes used for pass alignment (metres).
enum PieceGrid {
    static let fineCell = 0.02
    static let coarseCell = 0.04
}

/// Collects depth frames into one `ScanPiece`.
public struct PieceBuilder {
    /// A piece ends after this many frames or seconds, or when tracking breaks.
    public static let frameLimit = 48
    public static let timeLimit = 12.0

    private struct Cell {
        var sum = Vec3.zero
        /// Sum of the directions towards the phone.
        var towards = Vec3.zero
        var count = 0.0
    }

    private var index = KeyIndex(capacity: 1 << 14)
    private var cells: [Cell] = []
    private var glances: [DepthGlance] = []
    private var firstCamera = Vec3.zero
    private var start = 0.0
    private var end = 0.0
    public private(set) var frames = 0

    public init() {}

    /// Must this piece be finished before a frame taken at `time` is added?
    public func isFull(at time: Double) -> Bool {
        frames >= PieceBuilder.frameLimit || (frames > 0 && time - start >= PieceBuilder.timeLimit)
    }

    /// Adds one frame. `points`: packed x y z of its reliable depth pixels (capture frame, Y up, metres).
    public mutating func add(points: [Float], glance: DepthGlance, time: Double) {
        let camera = glance.camera
        if frames == 0 {
            start = time
            firstCamera = camera
        }
        end = time
        if frames % 3 == 1 { glances.append(glance) }
        frames += 1
        for i in 0..<(points.count / 3) {
            let p = Vec3(Double(points[3 * i]), Double(points[3 * i + 1]), Double(points[3 * i + 2]))
            guard abs(p.x) < 10_000, abs(p.y) < 10_000, abs(p.z) < 10_000 else { continue } // also drops NaN
            let c = index.insert(PointHash.key(p, cell: PieceGrid.fineCell))
            if c == cells.count { cells.append(Cell()) }
            cells[c].sum = cells[c].sum + p
            cells[c].towards = cells[c].towards + (camera - p).normalized
            cells[c].count += 1
        }
    }

    /// Finds the surface directions and builds the piece. Takes a moment: call it off the capture queue.
    public func finish() -> ScanPiece {
        var points: [Vec3] = []
        var towards: [Vec3] = []
        for c in cells where c.count >= 3 {
            points.append(c.sum / c.count)
            towards.append(c.towards)
        }
        let hash = PointHash(points, cell: 0.10)
        let samples: [SurfaceSample] = points.indices.compactMap { (i: Int) -> SurfaceSample? in
            guard let n = SurfaceNormal.estimate(at: points[i], in: hash, radius: 0.05) else { return nil }
            return SurfaceSample(points[i], normal: n.dot(towards[i]) < 0 ? -n : n)
        }
        return ScanPiece(samples: samples, glances: glances, firstCamera: firstCamera, start: start, end: end)
    }
}
