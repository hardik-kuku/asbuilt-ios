import Foundation
import RoomPlan
import AsBuiltCore

/// Puts scans back together that were cut off because iOS closed the app or the battery ran out.
///
/// Runs once after the app has started. Nothing that was recorded is changed or removed before the result is saved.
@MainActor
enum ScanRecovery {
    /// Returns how many scans were put back together.
    static func run(_ store: ProjectStore) async -> Int {
        var count = 0
        for project in store.projects {
            for scan in store.scans(in: project) where scan.isRecovered && scan.pointCount == 0 {
                let dir = store.url(for: scan, in: project)
                do {
                    guard let record = try await rescued(scan, in: dir) else { continue }
                    try store.persistScan(record, in: project)
                    removeLiveFiles(in: dir)
                    count += 1
                    Diagnostics.log("scan_rescued", ["scan": Diagnostics.shortID(scan.folderName), "kind": scan.kind.shortName,
                                                     "points": record.pointCount, "passes": record.passCount])
                } catch {
                    // The files stay where they are, for another try at the next start.
                    Diagnostics.log("scan_rescue_failed", ["scan": Diagnostics.shortID(scan.folderName), "error": error.localizedDescription])
                }
            }
            await finishDecisions(store, project)
        }
        return count
    }

    /// Decisions about held parts that were cut off while they were saved.
    private static func finishDecisions(_ store: ProjectStore, _ project: ProjectRecord) async {
        for scan in store.scans(in: project) where scan.kind == .dense {
            let dir = store.url(for: scan, in: project), id = Diagnostics.shortID(scan.folderName)
            do {
                guard let points = try await Task.detached(priority: .utility, operation: { try HeldReview.finish(in: dir) }).value else { continue }
                Diagnostics.log("held_decision_finished", ["scan": id, "points": points])
                store.reload()
            } catch { Diagnostics.log("held_decision_failed", ["scan": id, "error": error.localizedDescription]) }
        }
    }

    private static func rescued(_ scan: ScanRecord, in dir: URL) async throws -> ScanRecord? {
        switch scan.kind {
        case .dense: return try await Task.detached(priority: .utility) { try dense(scan, in: dir) }.value
        case .room: return try await Task.detached(priority: .utility) { try room(scan, in: dir) }.value
        case .object: return nil // its photos stay in the scan folder
        }
    }

    private nonisolated static func dense(_ scan: ScanRecord, in dir: URL) throws -> ScanRecord? {
        guard let r = try LiveScan(scan: dir).rescue() else { return nil }
        if let open = r.unchecked {
            let reviews = JSONIO.read([PassReview].self, from: dir.appendingPathComponent("pass-review.json")) ?? []
            try PLY.pointCloud(open.points).write(to: dir.appendingPathComponent("review-pass\(open.review.number).ply"), options: .atomic)
            try JSONIO.write(open.alignment, to: dir.appendingPathComponent("alignment-pass\(open.review.number).json"))
            try JSONIO.write(reviews + [open.review], to: dir.appendingPathComponent("pass-review.json"))
        }
        try PLY.pointCloud(r.cloud).write(to: dir.appendingPathComponent("fused.ply"), options: .atomic)
        var out = scan
        out.passCount = r.passes
        out.pointCount = r.cloud.count
        out.voxelSize = r.settings.voxelSize
        out.maxDepth = r.settings.maxDepth
        out.notes = "Recovered: the app was closed during this scan. Everything except the last few seconds was kept."
            + (r.unchecked == nil ? "" : " The last round was not compared with the earlier ones and waits for your check.")
        return out
    }

    private nonisolated static func room(_ scan: ScanRecord, in dir: URL) throws -> ScanRecord? {
        guard let data = try? Data(contentsOf: RoomEvidence.liveRoom(in: dir)) else { return nil }
        let room = try JSONDecoder().decode(CapturedRoom.self, from: data)
        guard !room.walls.isEmpty else { return nil }
        let recording = RoomEvidence.liveRecording(in: dir)
        let stats = try RoomExporter.export(room, observedMesh: Mesh(), recording: recording, to: dir)
        var out = scan
        out.passCount = 1
        out.pointCount = stats.points
        out.triangleCount = stats.triangles
        out.voxelSize = 0.02
        out.notes = "Recovered: the app was closed during this room scan. \(stats.walls) walls and \(stats.openings) doors, windows and openings were kept as they were a few seconds before. Compare them with the room."
        return out
    }

    private static func removeLiveFiles(in dir: URL) {
        LiveScan(scan: dir).remove()
        try? FileManager.default.removeItem(at: RoomEvidence.liveFolder(in: dir))
    }
}
