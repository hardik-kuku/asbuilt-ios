import SwiftUI
import RoomPlan
import ARKit
import AsBuiltCore

/// Delegate object for RoomCaptureView (the protocol requires NSSecureCoding).
final class RoomDelegate: NSObject, RoomCaptureViewDelegate {
    static var supportsSecureCoding: Bool { true }
    var onResult: ((CapturedRoom?, Error?) -> Void)?
    override init() { super.init() }
    required init?(coder: NSCoder) { super.init() }
    func encode(with coder: NSCoder) {}
    func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool { true }
    func captureView(didPresent processedResult: CapturedRoom, error: Error?) { onResult?(processedResult, error) }
}

/// Writes the room Apple has drawn so far to disk every few seconds, so that it is not lost when iOS closes the app.
final class RoomKeeper: NSObject, RoomCaptureSessionDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "asbuilt.room.keeper", qos: .utility)
    /// Used on `queue` only.
    private var dir: URL?
    private var lastSave: TimeInterval = 0

    func begin(in dir: URL) { queue.async { self.dir = dir } }
    /// Waits for a running write. After this nothing is written any more.
    func end() { queue.sync { dir = nil } }

    func captureSession(_ session: RoomCaptureSession, didUpdate room: CapturedRoom) {
        let now = ProcessInfo.processInfo.systemUptime
        queue.async { [self] in
            guard let dir, now - lastSave >= 8, !room.walls.isEmpty else { return }
            lastSave = now
            do {
                try FileManager.default.createDirectory(at: RoomEvidence.liveFolder(in: dir), withIntermediateDirectories: true)
                try JSONEncoder().encode(room).write(to: RoomEvidence.liveRoom(in: dir), options: .atomic)
            } catch { Diagnostics.log("live_save_failed", ["error": error.localizedDescription, "free_bytes": Diagnostics.freeBytes ?? -1]) }
        }
    }
}

/// Hosts Apple's RoomCaptureView (live guidance + processed model preview).
final class RoomCaptureController: UIViewController {
    private(set) var captureView: RoomCaptureView!
    let roomDelegate = RoomDelegate()
    private let arSession = ARSession()
    private(set) var observedMesh = Mesh()
    let evidence = RoomEvidence()
    private let keeper = RoomKeeper()
    private var isRunning = false

    override func viewDidLoad() {
        super.viewDidLoad()
        let configuration = ARWorldTrackingConfiguration()
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) {
            configuration.sceneReconstruction = .meshWithClassification
        }
        arSession.run(configuration)
        captureView = RoomCaptureView(frame: view.bounds, arSession: arSession)
        captureView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        captureView.delegate = roomDelegate
        captureView.captureSession.delegate = keeper
        view.addSubview(captureView)
    }

    /// - Parameter dir: the scan folder, for the files that make a cut-off scan recoverable.
    func start(in dir: URL) {
        guard !isRunning else { return }
        isRunning = true
        keeper.begin(in: dir)
        captureView.captureSession.run(configuration: RoomCaptureSession.Configuration())
        evidence.start(arSession, in: dir)
    }

    func stop() {
        Torch.set(false)
        guard isRunning else { return }
        isRunning = false
        observedMesh = MeshExtractor.mesh(from: arSession.currentFrame?.anchors ?? [])
        evidence.stop(arSession, meshTriangles: observedMesh.triangleCount)
        captureView?.captureSession.stop()
    }

    /// Scanning starts again after a failure. The phone may have a new idea of where it is, so the earlier LiDAR points
    /// could lie beside the new room: they are dropped.
    func restart(in dir: URL) {
        stop()
        evidence.reset()
        start(in: dir)
    }

    /// Ends the camera as well, when the screen is left without a result.
    func shutDown() {
        stop()
        arSession.pause()
    }

    /// Call before the scan folder is removed or its final files are written.
    func endLiveFiles() {
        keeper.end()
        evidence.endLiveFiles()
    }
}

struct RoomCaptureRepresentable: UIViewControllerRepresentable {
    let controller: RoomCaptureController
    func makeUIViewController(context: Context) -> RoomCaptureController { controller }
    func updateUIViewController(_ c: RoomCaptureController, context: Context) {}
}

struct RoomCaptureScreen: View {
    private enum Phase { case ready, scanning, processing, preview, saving, failed }

    let record: ScanRecord
    let dir: URL
    let done: (ScanRecord?) -> Void
    @State private var controller = RoomCaptureController()
    @State private var phase = Phase.ready
    @State private var room: CapturedRoom?
    @State private var error: String?
    @State private var confirmDiscard = false
    @State private var torchOn = false

    var body: some View {
        if !RoomCaptureSession.isSupported {
            VStack(spacing: 16) {
                Text("A room scan needs an iPhone with LiDAR.").font(.headline)
                Button("Close") { done(nil) }.buttonStyle(.secondaryCompact)
            }
        } else {
            ZStack {
                RoomCaptureRepresentable(controller: controller).ignoresSafeArea()
                VStack {
                    topBar
                    Spacer()
                    if let error { Text(error).foregroundStyle(Theme.redText).capturePanel() }
                    if phase == .ready { instructions }
                    if phase == .failed { wayOut }
                }
                .padding()
            }
            .onAppear {
                controller.roomDelegate.onResult = { r, e in
                    Task { @MainActor in
                        room = r
                        error = e?.localizedDescription
                        phase = r == nil ? .failed : .preview
                    }
                }
            }
            .confirmationDialog("Discard this room scan?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard scan", role: .destructive) { discard() }
                Button("Keep scanning", role: .cancel) {}
            } message: { Text("The scanned room will be deleted. Use Done, then Save, to keep it.") }
        }
    }

    private var topBar: some View {
        HStack {
            Button { if phase == .ready { discard() } else { confirmDiscard = true } } label: { Image(systemName: "xmark").frame(width: 18) }
                .buttonStyle(.secondaryCompact).disabled(phase == .saving).accessibilityLabel("Cancel")
            Spacer()
            if phase == .scanning {
                Button {
                    error = Torch.set(!torchOn)
                    torchOn = Torch.isOn
                } label: { Image(systemName: torchOn ? "flashlight.on.fill" : "flashlight.off.fill").frame(width: 18) }
                    .buttonStyle(.secondaryCompact).accessibilityLabel(torchOn ? "Turn torch off" : "Turn torch on")
            }
            switch phase {
            case .scanning: Button("Done") { phase = .processing; controller.stop(); torchOn = false }.buttonStyle(.primaryCompact)
            case .preview: Button("Save") { save() }.buttonStyle(.primaryCompact)
            case .processing, .saving: ProgressView()
            case .ready, .failed: EmptyView()
            }
        }
    }

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Scan one room").font(.headline)
            Label("Open the doors and turn on the lights.", systemImage: "lightbulb")
            Label("Walk slowly along the walls. Show every corner, the floor and the whole ceiling.", systemImage: "figure.walk")
            Label("Point at beams, columns and pipes from two sides, 1 to 3 m away.", systemImage: "square.stack.3d.up")
            Label("End where you began, then press Done.", systemImage: "arrow.triangle.2.circlepath")
            Button("Start scanning") {
                phase = .scanning
                error = nil
                controller.start(in: dir)
            }
            .buttonStyle(.primaryAction)
        }
        .font(.subheadline).foregroundStyle(Theme.ink).frame(maxWidth: .infinity, alignment: .leading).capturePanel()
    }

    /// Apple could not finish the room.
    private var wayOut: some View {
        VStack(spacing: 8) {
            Text("The room could not be finished").font(.headline)
            Text("This happens in very large or very dark rooms, or when the phone lost its position.")
                .font(.footnote).foregroundStyle(Theme.sub).multilineTextAlignment(.center)
            if let kept = keptRoom {
                Button("Keep the last good state (\(kept.walls.count) walls)") {
                    room = kept
                    error = nil
                    phase = .preview
                }
                .buttonStyle(.primaryAction)
            }
            Button("Scan again") {
                error = nil
                phase = .scanning
                controller.restart(in: dir)
            }
            .buttonStyle(.secondaryAction)
        }
        .foregroundStyle(Theme.ink).frame(maxWidth: .infinity).capturePanel()
    }

    private var keptRoom: CapturedRoom? {
        (try? Data(contentsOf: RoomEvidence.liveRoom(in: dir))).flatMap { try? JSONDecoder().decode(CapturedRoom.self, from: $0) }
    }

    private func discard() {
        controller.shutDown()
        controller.endLiveFiles()
        done(nil)
    }

    private func save() {
        guard let room else { return }
        phase = .saving
        Task { @MainActor in
            do {
                let recording = await controller.evidence.recording()
                let stats = try RoomExporter.export(room, observedMesh: controller.observedMesh, recording: recording, to: dir)
                controller.endLiveFiles()
                try? FileManager.default.removeItem(at: RoomEvidence.liveFolder(in: dir))
                let walls = await WallReview.checkNewScan(dir)
                var r = record
                r.passCount = 1
                r.pointCount = stats.points
                r.triangleCount = stats.triangles
                r.voxelSize = 0.02
                let evidence = walls.map { "Walls compared with the LiDAR surface: \($0)." }
                    ?? (stats.hasSurface ? "LiDAR surface recorded." : "Only the drawn room, no LiDAR surface was recorded. Use a Detailed scan for structure.")
                r.notes = "\(stats.walls) walls, \(stats.openings) doors/windows/openings, \(stats.objects) objects. \(evidence)"
                done(r)
            } catch {
                self.error = error.localizedDescription
                phase = .preview
            }
        }
    }
}
