import Foundation
import AsBuiltCore
import simd

/// Fuses depth samples on its own serial queue.
///
/// The open pass is also collected in pieces of about eight seconds. When a pass is closed, `PassAligner` compares
/// the pieces with everything accepted before and with each other. What fits is merged. What does not fit is kept
/// apart with all its points, so a beam that is scanned twice is not drawn twice.
///
/// Files per pass: passN.ply (the merged part; N counts passes with a merged part), review-passN.ply (the held part,
/// as recorded) and alignment-passN.json (N counts all passes).
///
/// Finished pieces are also written to disk at once (`LiveScan`), so that a scan is not lost when iOS closes the app.
final class DenseIntegrator: @unchecked Sendable {
    let voxel: Double
    let maxDepth: Float
    let cellLimit: Int
    /// Four fifths of the memory for this scan are used. Guarded by `lock`.
    private var nearlyFull = false
    var isNearlyFull: Bool { lock.lock(); defer { lock.unlock() }; return nearlyFull }
    /// Called on the integrator queue: (cells, memory limit reached).
    var onUpdate: (@Sendable (Int, Bool) -> Void)?
    /// Called on the integrator queue about once a second while sampling.
    var onCoverage: (@Sendable (CoverageUpdate) -> Void)?
    /// Called once when the running scan can no longer be written to disk, for example because storage is full.
    var onStorageError: (@Sendable (String) -> Void)?

    struct CoverageUpdate: Sendable {
        let summary: SurfaceCoverage.Summary
        let cells: [SurfaceCoverage.Cell]
        let target: SurfaceCoverage.Target?
        let camera: Vec3
    }

    private let queue = DispatchQueue(label: "asbuilt.dense.integrator", qos: .userInitiated)
    /// Analyses finished pieces and compares passes. `queue` may wait for it, never the other way round.
    private let alignQueue = DispatchQueue(label: "asbuilt.dense.aligner", qos: .userInitiated)
    private let aligner: PassAligner
    private let lock = NSLock()
    private var pending = 0

    /// The open pass: all of it, its finished pieces, and the piece being recorded.
    private var pass: VoxelGrid
    private var pieces: [WeightedCloud] = []
    private var piece: VoxelGrid
    private var builder = PieceBuilder()

    private let fused: VoxelGrid
    private var passIndex = 1
    private var includedPasses = 0
    private var reviews: [PassReview] = []
    /// Checked passes whose files are not written yet.
    private var unsaved: [CheckedPass] = []
    /// Spans all passes: what has been observed so far, and how well.
    private let coverage: SurfaceCoverage
    private var lastCoverageReport: TimeInterval = 0

    private let dir: URL
    private let live: LiveScan
    /// Writes and removes the live files, in order and beside the recording.
    private let liveQueue = DispatchQueue(label: "asbuilt.dense.live", qos: .utility)
    /// Used on `liveQueue` only.
    private var liveFailed = false, isDiscarded = false
    private var walk = ScanWalk()

    /// Saved in pass-review.json; defined in the core package so old files are covered by tests.
    typealias PassReview = AsBuiltCore.PassReview

    private struct CheckedPass {
        let number: Int
        /// Number for passN.ply; nil when nothing was merged.
        let mergedNumber: Int?
        let merged: PointCloud
        let held: PointCloud
        let alignment: PassAlignment
    }

    init(voxel: Double, maxDepth: Float, dir: URL) {
        self.dir = dir
        live = LiveScan(scan: dir)
        self.voxel = voxel
        self.maxDepth = maxDepth
        cellLimit = ProcessInfo.processInfo.physicalMemory >= 7_500_000_000 ? 8_000_000 : 5_000_000
        aligner = PassAligner(range: Double(maxDepth))
        pass = VoxelGrid(voxelSize: voxel)
        piece = VoxelGrid(voxelSize: voxel)
        fused = VoxelGrid(voxelSize: voxel)
        var settings = SurfaceCoverage.Settings()
        settings.goodRange = min(2.5, Double(maxDepth) * 0.8)
        coverage = SurfaceCoverage(settings: settings)
    }

    // MARK: Recording

    /// Returns false when the queue is busy and the sample was dropped.
    @discardableResult
    func integrate(_ s: DepthSample) -> Bool {
        lock.lock()
        if pending >= 2 { lock.unlock(); return false }
        pending += 1
        lock.unlock()
        queue.async { [self] in
            // A finished piece takes about a quarter of the memory of the same points in a grid.
            let compacted = pieces.reduce(0) { $0 + $1.points.count } / 4
            let used = pass.count + fused.count + piece.count + compacted, full = used >= cellLimit
            lock.lock(); nearlyFull = used * 5 >= cellLimit * 4; lock.unlock()
            if !full { add(s) }
            lock.lock(); pending -= 1; lock.unlock()
            onUpdate?(pass.count + fused.count, full)
        }
        return true
    }

    private func add(_ s: DepthSample) {
        if builder.isFull(at: s.time) { finishPiece() }
        let t = s.transform.columns.3
        walk.add(camera: Vec3(Double(t.x), Double(t.y), Double(t.z)))
        let p = DepthSampler.points(s, maxDepth: maxDepth)
        pass.add(points: p.xyz, colors: p.rgb)
        piece.add(points: p.xyz, colors: p.rgb)
        builder.add(points: p.xyz, glance: DepthSampler.glance(s), time: s.time)
        updateCoverage(s, xyz: p.xyz)
    }

    /// Ends the piece being recorded. Its surface analysis runs on the other queue, so sampling goes on.
    private func finishPiece() {
        guard builder.frames > 0 else { return }
        let done = builder
        builder = PieceBuilder()
        let cloud = piece.compact()
        saveLive(cloud, number: pieces.count)
        pieces.append(cloud)
        piece = VoxelGrid(voxelSize: voxel)
        alignQueue.async { [aligner] in aligner.add(done.finish()) }
    }

    private func saveLive(_ cloud: WeightedCloud, number: Int) {
        let pass = passIndex, path = walk
        liveQueue.async { [self] in
            guard !isDiscarded else { return }
            do {
                if !live.exists { try live.begin(LiveScan.Settings(voxelSize: voxel, maxDepth: Double(maxDepth))) }
                try live.save(cloud, pass: pass, number: number)
                try JSONIO.write(path, to: dir.appendingPathComponent("walk.json"))
            } catch {
                guard !liveFailed else { return }
                liveFailed = true
                Diagnostics.log("live_save_failed", ["error": error.localizedDescription, "free_bytes": Diagnostics.freeBytes ?? -1])
                onStorageError?(error.localizedDescription)
            }
        }
    }

    /// The user threw the scan away. Waits for a running write, so that none comes after the folder was removed.
    func discard() { liveQueue.sync { isDiscarded = true } }

    /// Tracking was lost, or the reported position jumped: what follows may no longer line up with what came before.
    func trackingBroke() {
        queue.async { [self] in
            finishPiece()
            alignQueue.async { [aligner] in aligner.trackingBroke() }
        }
    }

    private func updateCoverage(_ s: DepthSample, xyz: [Float]) {
        let t = s.transform.columns.3
        let camera = Vec3(Double(t.x), Double(t.y), Double(t.z))
        var points: [Vec3] = []
        points.reserveCapacity(xyz.count / 27 + 1)
        for i in stride(from: 0, to: xyz.count - 2, by: 27) { // every 9th point is plenty for 10 cm cells
            points.append(Vec3(Double(xyz[i]), Double(xyz[i + 1]), Double(xyz[i + 2])))
        }
        coverage.addFrame(camera: camera, points: points)
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastCoverageReport >= 1, let onCoverage else { return }
        lastCoverageReport = now
        onCoverage(CoverageUpdate(summary: coverage.summary(), cells: coverage.snapshot(limit: 3000),
                                  target: coverage.nextTarget(camera: camera), camera: camera))
    }

    // MARK: Closing a pass

    /// Checks and saves the open pass. Completion gets nil when the pass has no usable data.
    func endPass(dir: URL, completion: @escaping @Sendable (Result<PassReview?, Error>) -> Void) {
        queue.async { [self] in
            completion(Result { try closePass(dir: dir) })
        }
    }

    /// Closes the open pass, writes fused.ply and mesh.bin. Completion gets (passes, points, triangles).
    func finish(dir: URL, mesh: Mesh, completion: @escaping @Sendable (Result<(Int, Int, Int), Error>) -> Void) {
        queue.async { [self] in
            completion(Result {
                _ = try closePass(dir: dir)
                let cloud = fused.pointCloud(minObservations: 2)
                guard cloud.count > 0 else { throw ExportError(message: "No usable depth data. Resume scanning.") }
                try PLY.pointCloud(cloud).write(to: dir.appendingPathComponent("fused.ply"), options: .atomic)
                // ARKit's mesh contains all passes, including what was kept apart.
                let rejected = reviews.contains { $0.needsReview }
                if !mesh.isEmpty {
                    let name = rejected ? "unreviewed-mesh.bin" : "mesh.bin"
                    try MeshIO.encode(mesh).write(to: dir.appendingPathComponent(name), options: .atomic)
                }
                // Surface points that know which side they were seen from: needed to find beams and columns.
                let surface = alignQueue.sync { aligner.acceptedSurface }
                if !surface.isEmpty { try surface.encode().write(to: dir.appendingPathComponent("surface.bin"), options: .atomic) }
                try JSONIO.write(walk, to: dir.appendingPathComponent("walk.json"))
                liveQueue.async { [live] in live.remove() }
                return (includedPasses, cloud.count, rejected ? 0 : mesh.triangleCount)
            })
        }
    }

    private func closePass(dir: URL) throws -> PassReview? {
        finishPiece()
        let recorded = pass.pointCloud(minObservations: 2)
        guard !recorded.isEmpty else {
            // Nothing new, but an earlier pass may still have to be written after a storage error.
            let retried = unsaved.isEmpty ? nil : reviews.last
            try savePasses(dir: dir)
            return retried
        }

        let started = ProcessInfo.processInfo.systemUptime
        let result = alignQueue.sync { aligner.closePass() }
        var alignment = result.alignment
        var merged = recorded, held = PointCloud()
        if result.isAllAccepted {
            fused.merge(pass)
            pass = VoxelGrid(voxelSize: voxel)
        } else {
            pass = VoxelGrid(voxelSize: voxel) // its points are in the pieces too; free the memory first
            let partition = PassPartition(result, points: pieces, voxelSize: voxel)
            alignment.parts = partition.parts
            merged = partition.accepted.pointCloud(minObservations: 2)
            held = partition.review
            fused.merge(partition.accepted)
        }
        pieces = []

        if !merged.isEmpty { includedPasses += 1 }
        var review = PassReview(number: passIndex, overlap: nil, included: !merged.isEmpty, message: alignment.message)
        review.heldAreas = alignment.parts.isEmpty ? nil : alignment.parts.count
        review.largestShift = alignment.parts.filter { $0.kind == .shifted }.compactMap(\.shift).max()
        reviews.append(review)
        unsaved.append(CheckedPass(number: passIndex, mergedNumber: merged.isEmpty ? nil : includedPasses,
                                   merged: merged, held: held, alignment: alignment))
        passIndex += 1
        log(alignment, seconds: ProcessInfo.processInfo.systemUptime - started)
        try savePasses(dir: dir)
        return review
    }

    /// Writes the files of checked passes. After an error they stay in memory and are written the next time.
    private func savePasses(dir: URL) throws {
        while let p = unsaved.first {
            if let n = p.mergedNumber {
                try PLY.pointCloud(p.merged).write(to: dir.appendingPathComponent("pass\(n).ply"), options: .atomic)
            }
            if !p.held.isEmpty {
                try PLY.pointCloud(p.held).write(to: dir.appendingPathComponent("review-pass\(p.number).ply"), options: .atomic)
            }
            try JSONIO.write(p.alignment, to: dir.appendingPathComponent("alignment-pass\(p.number).json"))
            try JSONIO.write(reviews, to: dir.appendingPathComponent("pass-review.json"))
            unsaved.removeFirst()
            liveQueue.async { [live] in live.removePieces(ofPass: p.number) }
        }
    }

    private func log(_ a: PassAlignment, seconds: Double) {
        func mm(_ v: Double) -> Double { (v * 10_000).rounded() / 10 }
        Diagnostics.log("pass_alignment", [
            "pass": a.pass, "check_seconds": (seconds * 10).rounded() / 10,
            "noise_mm": mm(a.noise), "tolerance_mm": mm(a.tolerance),
            "pieces": a.pieces.map { "\($0.run):\($0.state.rawValue)" + ($0.shift.map { ":\(mm($0))" } ?? "") },
            "parts": a.parts.map { "\($0.kind.rawValue):\($0.pointCount)" }
        ])
    }
}
