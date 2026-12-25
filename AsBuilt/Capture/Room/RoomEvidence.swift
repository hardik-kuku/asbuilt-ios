import ARKit
import AsBuiltCore

/// Records what the LiDAR sees while RoomPlan scans a room: coloured points, and surface points that know which side
/// they were seen from. RoomPlan itself only returns the walls it draws; this is what they are compared with.
///
/// It reads the frames of the running session and never changes the session. Every 20 seconds the points are written to
/// `live-room/` in the scan folder, where `ScanRecovery` finds them when the app was closed before the scan was saved.
@MainActor
final class RoomEvidence {
    struct Recording: Sendable {
        let cloud: PointCloud
        let surface: ScannedSurface
        let walk: ScanWalk
    }

    nonisolated static func liveFolder(in scan: URL) -> URL { scan.appendingPathComponent("live-room", isDirectory: true) }
    /// The room as Apple had drawn it so far.
    nonisolated static func liveRoom(in scan: URL) -> URL { liveFolder(in: scan).appendingPathComponent("room.json") }
    private nonisolated static func liveCloud(in scan: URL) -> URL { liveFolder(in: scan).appendingPathComponent("cloud.bin") }
    private nonisolated static func liveWalk(in scan: URL) -> URL { liveFolder(in: scan).appendingPathComponent("walk.json") }

    /// The LiDAR points of a scan that was cut off. Nil when none were written.
    nonisolated static func liveRecording(in scan: URL) -> Recording? {
        guard let data = try? Data(contentsOf: liveCloud(in: scan)), let points = try? WeightedCloud.decode(data) else { return nil }
        let cloud = points.cloud(minObservations: 2) { _ in true }
        let walk = JSONIO.read(ScanWalk.self, from: liveWalk(in: scan)) ?? ScanWalk()
        let surface = ScannedSurface(cloud: cloud, path: walk.points.map(\.yUp))
        return cloud.isEmpty ? nil : Recording(cloud: cloud, surface: surface, walk: walk)
    }

    private let recorder = Recorder()
    private var loop: Task<Void, Never>?
    private var lastFrame: TimeInterval = 0
    private var frames = 0, depthFrames = 0, usedFrames = 0

    func start(_ session: ARSession, in scan: URL) {
        guard loop == nil else { return }
        recorder.keepLiveFiles(in: scan)
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard let self else { return }
                self.sample(session)
            }
        }
    }

    /// Ends recording and logs what the session delivered, because Apple does not document it for room scans.
    func stop(_ session: ARSession, meshTriangles: Int) {
        guard loop != nil else { return }
        loop?.cancel()
        loop = nil
        var fields: [String: Any] = ["frames": frames, "depth_frames": depthFrames, "used_frames": usedFrames, "mesh_triangles": meshTriangles]
        if let c = session.configuration {
            fields["configuration"] = String(describing: type(of: c))
            fields["frame_semantics"] = Int(c.frameSemantics.rawValue)
            if let world = c as? ARWorldTrackingConfiguration { fields["scene_reconstruction"] = Int(world.sceneReconstruction.rawValue) }
        }
        Diagnostics.log("room_evidence", fields)
    }

    /// Forgets everything recorded so far.
    func reset() {
        recorder.reset()
        frames = 0
        depthFrames = 0
        usedFrames = 0
    }

    /// Waits for a running write. After this no live file is written any more.
    func endLiveFiles() { recorder.keepLiveFiles(in: nil) }

    /// Everything recorded so far. Nil when the session delivered no usable depth.
    func recording() async -> Recording? {
        let r = await recorder.recording()
        return r.surface.count >= 500 && !r.cloud.isEmpty ? r : nil
    }

    private func sample(_ session: ARSession) {
        guard let frame = session.currentFrame, frame.timestamp > lastFrame else { return }
        lastFrame = frame.timestamp
        frames += 1
        guard case .normal = frame.camera.trackingState, let s = DepthSampler.capture(frame) else { return }
        depthFrames += 1
        if recorder.add(s) { usedFrames += 1 }
    }

    /// Fuses frames on its own queue. A frame that arrives while it is busy is dropped.
    private final class Recorder: @unchecked Sendable {
        private let queue = DispatchQueue(label: "asbuilt.room.evidence", qos: .utility)
        private let lock = NSLock()
        private var busy = false
        private var points = VoxelGrid(voxelSize: 0.02)
        private var surface = SurfaceRecorder()
        private var walk = ScanWalk()

        func reset() {
            queue.sync {
                points = VoxelGrid(voxelSize: 0.02)
                surface = SurfaceRecorder()
                walk = ScanWalk()
            }
        }
        private var scan: URL?
        private var lastSave = ProcessInfo.processInfo.systemUptime

        func keepLiveFiles(in scan: URL?) { queue.sync { self.scan = scan } }

        private func saveLive() {
            let now = ProcessInfo.processInfo.systemUptime
            guard let scan, now - lastSave >= 20 else { return }
            lastSave = now
            do {
                try FileManager.default.createDirectory(at: RoomEvidence.liveFolder(in: scan), withIntermediateDirectories: true)
                try points.compact().encode().write(to: RoomEvidence.liveCloud(in: scan), options: .atomic)
                try JSONIO.write(walk, to: RoomEvidence.liveWalk(in: scan))
            } catch { Diagnostics.log("live_save_failed", ["error": error.localizedDescription, "free_bytes": Diagnostics.freeBytes ?? -1]) }
        }

        func add(_ s: DepthSample) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !busy else { return false }
            busy = true
            queue.async { [self] in
                let p = DepthSampler.points(s, maxDepth: 4, every: 2)
                if points.count < 1_500_000 { points.add(points: p.xyz, colors: p.rgb) }
                let t = s.transform.columns.3, camera = Vec3(Double(t.x), Double(t.y), Double(t.z))
                surface.add(points: p.xyz, camera: camera)
                walk.add(camera: camera)
                saveLive()
                lock.lock()
                busy = false
                lock.unlock()
            }
            return true
        }

        func recording() async -> Recording {
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    continuation.resume(returning: Recording(cloud: points.pointCloud(minObservations: 2), surface: surface.surface(), walk: walk))
                }
            }
        }
    }
}
