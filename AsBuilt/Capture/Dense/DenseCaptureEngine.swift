import SwiftUI
import ARKit
import RealityKit
import AsBuiltCore
import simd
import AVFoundation

enum DenseQuality: String, CaseIterable, Identifiable {
    case fine, standard, large
    var id: String { rawValue }
    var voxel: Double { [0.005, 0.01, 0.02][index] }
    var maxDepth: Double { [2.0, 3.0, 4.5][index] }
    var name: String { ["Fine", "Standard", "Large"][index] }
    /// What it is meant for: a fine grid fills the memory of the phone within a minute in a whole room.
    var use: String { ["Small parts only, not a whole room", "One room", "Large rooms, halls and high ceilings"][index] }
    var label: String { ["5 mm grid · 2 m range", "1 cm grid · 3 m range", "2 cm grid · 4.5 m range"][index] }
    private var index: Int { Self.allCases.firstIndex(of: self)! }
}

@MainActor
final class DenseCaptureEngine: NSObject, ObservableObject, ARSessionDelegate {
    let arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
    @Published var quality: DenseQuality = .standard
    @Published var started = false
    @Published var recording = false
    @Published var pass = 1
    @Published var cells = 0
    @Published var full = false
    @Published var saving = false
    @Published var sampledFrames = 0
    @Published var activeSeconds: Double = 0
    @Published var rangeMeters: Float?
    @Published var usableDepth = 0.0
    @Published var focusSeconds = 0.0
    @Published var reviewingPass = false
    @Published var passReview: DenseIntegrator.PassReview? {
        didSet {
            guard let r = passReview else { return }
            var f: [String: Any] = ["pass": r.number, "included": r.included, "message": r.message]
            if let v = r.overlap { f["overlap"] = v }
            if let v = r.consistentAreas { f["consistent_areas"] = v }
            if let v = r.newAreas { f["new_areas"] = v }
            if let v = r.heldAreas { f["held_areas"] = v }
            if let v = r.largestShift { f["largest_shift_m"] = v }
            Diagnostics.log("pass_review", f)
        }
    }
    @Published var coverage: DenseIntegrator.CoverageUpdate?
    /// Camera heading (radians, top view) when the coverage map last refreshed.
    @Published var mapHeading: Double?
    @Published var failure: String? {
        didSet { if let failure, failure != oldValue { Diagnostics.log("capture_alert", ["message": failure]) } }
    }
    @Published var trackingReady = false
    @Published var lowLight = false {
        didSet { if lowLight != oldValue { Diagnostics.log("low_light", ["on": lowLight]) } }
    }
    @Published var torchOn = false {
        didSet { if torchOn != oldValue { Diagnostics.log("torch", ["on": torchOn]) } }
    }
    @Published var focusMode = true
    @Published var coach = "Starting the camera"
    /// Heat, battery or storage that may end the scan soon. Nil when all is well.
    @Published var warning: String?
    private var integrator: DenseIntegrator?
    private var lastSample: TimeInterval = 0
    private var lastAcceptedSample: TimeInterval?
    private var stableSince: TimeInterval?
    private var finalMesh: Mesh?
    private var focusPose: simd_float4x4?
    private var jumps = PoseJumpDetector()
    private var limitedSince: TimeInterval?
    /// The integrator already knows about the current loss of tracking.
    private var breakReported = false
    /// Recording time (activeSeconds) until which the coach asks to go back to a known surface.
    private var returnHintUntil = 0.0
    private var dir: URL?
    /// Where the phone was when a sample was last taken, for the speed.
    private var lastPosition: SIMD3<Float>?
    private var lastHealthCheck: TimeInterval = 0
    /// Too far, too close, too fast or too little depth, as of the last sample.
    private var sampleHint: String?
    private var tracking = "Initialising…" {
        didSet { if tracking != oldValue { Diagnostics.log("tracking", ["state": tracking.isEmpty ? "normal" : tracking]) } }
    }

    override init() {
        super.init()
        arView.debugOptions.insert(.showSceneUnderstanding)
        arView.session.delegate = self
        arView.session.delegateQueue = .main
    }

    /// - Parameter dir: the scan folder.
    func run(in dir: URL) {
        self.dir = dir
        let c = ARWorldTrackingConfiguration()
        c.sceneReconstruction = .meshWithClassification
        c.frameSemantics = [.sceneDepth]
        c.environmentTexturing = .none
        arView.session.run(c)
    }

    func stop() { setTorch(false); arView.session.pause() }

    /// The user threw the scan away: nothing more may be written into its folder.
    func discard() {
        stop()
        integrator?.discard()
    }

    func setTorch(_ enabled: Bool) {
        guard enabled || torchOn else { return }
        if let problem = Torch.set(enabled) { failure = problem }
        torchOn = Torch.isOn
    }

    func start() {
        guard !reviewingPass, !saving else { return }
        if integrator == nil {
            guard let dir else { return }
            let i = DenseIntegrator(voxel: quality.voxel, maxDepth: Float(quality.maxDepth), dir: dir)
            i.onUpdate = { [weak self] c, f in Task { @MainActor in self?.cells = c; self?.full = f } }
            i.onStorageError = { [weak self] message in
                Task { @MainActor in
                    self?.recording = false
                    self?.failure = "The iPhone could not save the scan while recording: \(message). Press Finish now to keep what you have, then make space."
                }
            }
            i.onCoverage = { [weak self] update in
                Task { @MainActor in
                    guard let self else { return }
                    self.coverage = update
                    if let t = self.arView.session.currentFrame?.camera.transform {
                        let f = -t.columns.2
                        self.mapHeading = atan2(Double(f.x), Double(-f.z))
                    }
                }
            }
            integrator = i
        }
        started = true
        recording = true
        lastAcceptedSample = nil
        focusPose = nil
        focusSeconds = 0
    }

    func nextPass(dir: URL) {
        guard let integrator, !reviewingPass, !saving else { return }
        recording = false
        reviewingPass = true
        integrator.endPass(dir: dir) { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                self.reviewingPass = false
                switch result {
                case .success(let review):
                    if let review {
                        self.passReview = review
                        self.pass = review.number + 1
                        // The closed round takes far less memory. The next frame finds out whether that is enough.
                        self.full = false
                    } else { self.failure = "Nothing usable was recorded in this round. Tap the red button and scan again." }
                case .failure(let error): self.failure = error.localizedDescription
                }
            }
        }
    }

    /// Returns (passes, points, triangles).
    func finish(dir: URL) async throws -> (Int, Int, Int) {
        recording = false
        saving = true
        defer { saving = false }
        if finalMesh == nil {
            finalMesh = MeshExtractor.mesh(from: arView.session.currentFrame?.anchors ?? [])
        }
        guard let integ = integrator, let mesh = finalMesh else { throw ExportError(message: "Start a scan first") }
        let result: Result<(Int, Int, Int), Error> = await withCheckedContinuation { cont in
            integ.finish(dir: dir, mesh: mesh) { cont.resume(returning: $0) }
        }
        let saved = try result.get()
        stop()
        return saved
    }

    private func handle(_ frame: ARFrame) {
        switch frame.camera.trackingState {
        case .normal: tracking = ""
        case .notAvailable: tracking = "Tracking not available"
        case .limited(let r):
            switch r {
            case .excessiveMotion: tracking = "Too fast. Move slowly"
            case .insufficientFeatures: tracking = "Too little to see: add light, or aim at something with detail"
            case .relocalizing: tracking = "Position lost. Go back to where you were"
            default: tracking = "Starting: move the phone slowly"
            }
        }
        watchTracking(frame)
        let dark = frame.lightEstimate.map { $0.ambientIntensity < 250 } ?? false
        if dark != lowLight { lowLight = dark }
        if tracking.isEmpty {
            if stableSince == nil { stableSince = frame.timestamp }
            trackingReady = frame.timestamp - (stableSince ?? frame.timestamp) >= 1.0
        } else {
            stableSince = nil
            trackingReady = false
            lastAcceptedSample = nil
            focusSeconds = 0
            focusPose = nil
        }
        checkHealth(frame.timestamp)
        if full { coach = "This scan is full. Press Finish, then start a new scan for the next area."; return }
        if !trackingReady { coach = tracking.isEmpty ? "Hold the phone still for a moment" : tracking; return }
        guard recording, let integ = integrator else {
            coach = started ? "Paused · round \(pass). Tap the red button to go on."
                            : "Ready. Stand 1 to \(Int(quality.maxDepth)) m from a wall and tap the red button."
            return
        }
        let returnHint = activeSeconds < returnHintUntil ? "Position may be off: first scan a surface you already scanned" : nil
        coach = sampleHint ?? returnHint ?? coverageInstruction(frame.camera.transform)
            ?? "Sweep slowly from floor to ceiling. Show corners, and beams from below and from both sides."
        guard frame.timestamp - lastSample >= 1.0 / 6.0 else { return }
        let seconds = frame.timestamp - lastSample
        lastSample = frame.timestamp
        if let s = DepthSampler.capture(frame) {
            let valid = s.depth.indices.filter { s.confidence[$0] == 2 && s.depth[$0].isFinite && s.depth[$0] >= 0.2 && s.depth[$0] <= Float(quality.maxDepth) }
            usableDepth = Double(valid.count) / Double(s.depth.count)
            let center = (s.height / 2) * s.width + s.width / 2
            rangeMeters = s.confidence[center] == 2 && s.depth[center].isFinite && s.depth[center] > 0 ? s.depth[center] : nil
            // Walking faster than about 0.7 m/s blurs the depth picture and thins the points.
            let position = frame.camera.transform.columns.3
            let moved = lastPosition.map { simd_distance($0, SIMD3(position.x, position.y, position.z)) } ?? 0
            lastPosition = SIMD3(position.x, position.y, position.z)
            if let distance = rangeMeters, Double(distance) > quality.maxDepth { sampleHint = "Too far. Move closer to the surface" }
            else if let distance = rangeMeters, distance < 0.35 { sampleHint = "Too close. Step back to about 1 m" }
            else if usableDepth < 0.15 { sampleHint = "Aim at a solid, well-lit surface. Glass and mirrors do not scan." }
            else if seconds < 0.5 && Double(moved) / seconds > 0.7 { sampleHint = "Too fast. Walk slowly" }
            else { sampleHint = nil }
            if usableDepth >= 0.15 && integ.integrate(s) {
                if let previous = lastAcceptedSample {
                    let seconds = min(0.25, frame.timestamp - previous)
                    activeSeconds += seconds
                    updateFocus(pose: frame.camera.transform, seconds: seconds)
                }
                lastAcceptedSample = frame.timestamp
                sampledFrames += 1
                finalMesh = nil
            } else { lastAcceptedSample = nil; focusPose = nil; focusSeconds = 0 }
        }
    }

    /// Heat, battery and storage, every few seconds. The scan goes on; the user decides.
    private func checkHealth(_ time: TimeInterval) {
        guard time - lastHealthCheck >= 5 else { return }
        lastHealthCheck = time
        var problem: String?
        switch ProcessInfo.processInfo.thermalState {
        case .critical: problem = "The iPhone is very hot. Press Finish now; iOS may stop the scan."
        case .serious: problem = "The iPhone is getting hot and slows down. Finish this scan soon."
        default: break
        }
        UIDevice.current.isBatteryMonitoringEnabled = true
        let battery = UIDevice.current.batteryLevel
        if problem == nil, battery >= 0, battery < 0.1, UIDevice.current.batteryState == .unplugged {
            problem = "Battery below 10 %. Press Finish soon to save the scan."
        }
        if problem == nil, let free = Diagnostics.freeBytes, free < 500_000_000 {
            problem = "Less than 0.5 GB free on this iPhone. Press Finish soon to save the scan."
        }
        if problem == nil, !full, integrator?.isNearlyFull == true {
            problem = "This scan is almost full. Finish the part you are at, then press Finish and start a new scan."
        }
        if problem != warning {
            warning = problem
            if let problem { Diagnostics.log("capture_warning", ["message": problem]) }
        }
    }

    /// Finds the moments after which new points may no longer line up with the earlier ones: tracking lost,
    /// limited for more than a second, or a jump of the reported position. The repeat-pass check starts a new run there.
    private func watchTracking(_ frame: ARFrame) {
        var reason: String?
        switch frame.camera.trackingState {
        case .normal:
            limitedSince = nil
            breakReported = false
            let t = frame.camera.transform
            if let jump = jumps.add(time: frame.timestamp, position: vector(t.columns.3), forward: vector(-t.columns.2)) {
                trackingBroke(String(format: "position jump %.1f cm, %.1f deg", jump.distance * 100, jump.degrees))
            }
            return
        case .notAvailable, .limited(.initializing), .limited(.relocalizing):
            reason = "tracking lost"
        case .limited:
            let since = limitedSince ?? frame.timestamp
            limitedSince = since
            if frame.timestamp - since >= 1 { reason = "limited tracking" }
        }
        jumps.reset()
        guard let reason, !breakReported else { return }
        breakReported = true
        trackingBroke(reason)
    }

    private func trackingBroke(_ reason: String) {
        guard let integrator, sampledFrames > 0 else { return }
        integrator.trackingBroke()
        returnHintUntil = activeSeconds + 8
        Diagnostics.log("tracking_break", ["reason": reason, "pass": pass, "recording": recording])
    }

    private func vector(_ c: SIMD4<Float>) -> Vec3 { Vec3(Double(c.x), Double(c.y), Double(c.z)) }

    /// One instruction toward the nearest weak observed surface, from spatial coverage.
    private func coverageInstruction(_ t: simd_float4x4) -> String? {
        guard let target = coverage?.target else { return nil }
        // ARKit's camera axes belong to the phone held sideways. Upright, its x axis points down and its y axis right.
        return CoverageGuide.instruction(for: target, camera: vector(t.columns.3), forward: vector(-t.columns.2),
                                         right: vector(t.columns.1), up: vector(-t.columns.0))
    }

    private func updateFocus(pose: simd_float4x4, seconds: Double) {
        guard focusMode, let distance = rangeMeters, distance >= 0.2,
              Double(distance) <= quality.maxDepth, usableDepth >= 0.4 else {
            focusPose = nil; focusSeconds = 0; return
        }
        if let previous = focusPose {
            let movement = simd_distance(previous.columns.3, pose.columns.3)
            let direction = simd_dot(previous.columns.2, pose.columns.2)
            if movement <= 0.15 && direction >= 0.978 {
                focusSeconds = min(2, focusSeconds + seconds)
                return
            }
        }
        focusPose = pose
        focusSeconds = 0
    }

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        MainActor.assumeIsolated { handle(frame) }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        let msg = error.localizedDescription
        MainActor.assumeIsolated {
            recording = false
            trackingReady = false
            failure = "The camera stopped: \(msg) It is being started again. What you scanned is kept."
            guard let dir else { return }
            if !breakReported { trackingBroke("session failed") }
            breakReported = true
            jumps.reset()
            stableSince = nil
            // Without this the red button stays locked until the scan is given up.
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self?.run(in: dir)
            }
        }
    }

    nonisolated func sessionWasInterrupted(_ session: ARSession) {
        MainActor.assumeIsolated {
            recording = false
            trackingReady = false
            stableSince = nil
            jumps.reset()
            if !breakReported { trackingBroke("interrupted") }
            breakReported = true
            failure = "The scan was interrupted. Go back to where you scanned before, tap the red button, and begin with a surface you already scanned."
        }
    }

    nonisolated func sessionShouldAttemptRelocalization(_ session: ARSession) -> Bool { true }
}

private struct ARViewContainer: UIViewRepresentable {
    let arView: ARView
    func makeUIView(context: Context) -> ARView { arView }
    func updateUIView(_ uiView: ARView, context: Context) {}
}

struct DenseCaptureView: View {
    let record: ScanRecord
    let dir: URL
    let done: (ScanRecord?) -> Void
    @StateObject private var engine = DenseCaptureEngine()
    @State private var automatic = false
    @State private var confirmDiscard = false

    var body: some View {
        ZStack {
            ARViewContainer(arView: engine.arView).ignoresSafeArea()
            VStack(spacing: 8) {
                HStack {
                    Button {
                        if engine.started { confirmDiscard = true } else { engine.discard(); done(nil) }
                    } label: { Image(systemName: "xmark").frame(width: 18) }
                    .buttonStyle(.secondaryCompact).accessibilityLabel("Cancel")
                    .disabled(engine.saving || engine.reviewingPass)
                    Spacer()
                    Text("\(engine.cells.formatted()) points · round \(engine.pass)").font(.caption.monospacedDigit())
                        .foregroundStyle(.white).padding(.horizontal, 10).padding(.vertical, 8)
                        .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: Theme.radius))
                    Spacer()
                    Button { engine.setTorch(!engine.torchOn) } label: {
                        Image(systemName: engine.torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                            .frame(width: 18)
                    }.buttonStyle(.secondaryCompact).accessibilityLabel(engine.torchOn ? "Turn torch off" : "Turn torch on")
                }
                status
                Spacer()
                if engine.focusMode && engine.recording {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(engine.focusSeconds >= 2 ? Color.white : Theme.red, style: StrokeStyle(lineWidth: 2, dash: [12, 8]))
                        .frame(width: 200, height: 180)
                        .overlay(alignment: .bottom) {
                            VStack(spacing: 6) {
                                ProgressView(value: engine.focusSeconds, total: 2).tint(Theme.red)
                                Text(engine.focusSeconds >= 2 ? "Enough from here. Move on" : "Hold for a moment on this surface")
                                    .font(.caption).multilineTextAlignment(.center)
                            }.foregroundStyle(Theme.ink).padding(8).background(Theme.bg, in: RoundedRectangle(cornerRadius: Theme.radius))
                        }
                        .allowsHitTesting(false)
                    Spacer()
                }
                if engine.saving || engine.reviewingPass {
                    ProgressView(engine.saving ? "Checking and saving. Keep the app open." : "Comparing this round with the earlier ones…").capturePanel()
                } else {
                    controls
                }
            }
            .padding()
        }
        .onAppear { engine.run(in: dir) }
        .onChange(of: engine.trackingReady) { _, ready in
            if ready && automatic && !engine.started { engine.start() }
        }
        .onChange(of: automatic) { _, enabled in
            if enabled && engine.trackingReady && !engine.started { engine.start() }
        }
        .alert("Please check", isPresented: Binding(get: { engine.failure != nil }, set: { if !$0 { engine.failure = nil } })) {
            Button("OK") { engine.failure = nil }
        } message: { Text(engine.failure ?? "") }
        .confirmationDialog("Discard this scan?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard scan", role: .destructive) { engine.discard(); done(nil) }
            Button("Keep scanning", role: .cancel) {}
        } message: { Text("Everything scanned so far will be deleted. Use Finish to save the scan instead.") }
        .onDisappear { engine.stop() }
    }

    /// One compact panel: coaching tip, tracking and depth readouts, and any warnings.
    private var status: some View {
        VStack(spacing: 4) {
            Text(engine.coach).font(.headline).multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Label(engine.trackingReady ? "Position OK" : "Position not steady",
                      systemImage: engine.trackingReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(engine.trackingReady ? Theme.ink : Theme.warnText)
                if engine.started {
                    Text(engine.rangeMeters.map { String(format: "%.2f m", $0) } ?? "– m")
                    Text("\(Int(engine.usableDepth * 100)) % of the picture measured")
                }
                Text("\(Int(engine.activeSeconds))s")
            }
            .font(.caption.monospacedDigit())
            if engine.lowLight {
                Label(engine.torchOn ? "Dark here. The torch helps only up to about 2 m: add room lighting."
                                     : "Dark here: add room lighting or turn on the torch.", systemImage: "lightbulb")
                    .font(.caption).foregroundStyle(Theme.warnText)
            }
            if let warning = engine.warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(Theme.warnText)
            }
            if engine.started, let coverage = engine.coverage {
                CoverageMapView(update: coverage, heading: engine.mapHeading)
            }
            if let review = engine.passReview {
                Label("Round \(review.number): " + review.message + (review.overlap.map { " (\(Int($0 * 100))% overlap)" } ?? ""),
                      systemImage: review.needsReview ? "exclamationmark.triangle.fill" : "info.circle")
                    .font(.caption).foregroundStyle(review.needsReview ? Theme.warnText : Theme.ink)
            }
        }
        .foregroundStyle(Theme.ink)
        .frame(maxWidth: .infinity)
        .capturePanel()
    }

    private var controls: some View {
        VStack(spacing: 8) {
            if !engine.started {
                ChoiceBar(label: "Quality", options: DenseQuality.allCases.map { ($0, $0.name) }, selection: $engine.quality)
                Text(engine.quality.use).font(.footnote).foregroundStyle(Theme.ink)
                Text("\(engine.quality.label) · grid size and range limit, not accuracy")
                    .font(.caption2).foregroundStyle(Theme.sub)
            }
            HStack {
                Button { engine.focusMode.toggle() } label: { Label("Aiming frame", systemImage: "scope") }
                    .buttonStyle(SecondaryButtonStyle(selected: engine.focusMode))
                    .accessibilityAddTraits(engine.focusMode ? .isSelected : [])
                if !engine.started {
                    Button { automatic.toggle() } label: { Label("Start by itself", systemImage: "play.circle") }
                        .buttonStyle(SecondaryButtonStyle(selected: automatic))
                        .accessibilityAddTraits(automatic ? .isSelected : [])
                }
            }
            HStack(spacing: 12) {
                if engine.started { Button("Scan again from another side") { engine.nextPass(dir: dir) }.buttonStyle(.secondaryAction) }
                Button {
                    engine.recording ? (engine.recording = false) : engine.start()
                } label: {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.ink, lineWidth: 3).frame(width: 64, height: 64)
                        if engine.recording {
                            HStack(spacing: 7) { ForEach(0..<2, id: \.self) { _ in Theme.red.frame(width: 11, height: 32) } }
                        } else { RoundedRectangle(cornerRadius: 3).fill(Theme.red).frame(width: 42, height: 42) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(!engine.recording && !engine.trackingReady ? 0.35 : 1)
                .disabled(!engine.recording && !engine.trackingReady)
                .accessibilityLabel(engine.recording ? "Pause" : engine.started ? "Resume" : "Start")
                if engine.started { Button("Finish") { finish() }.buttonStyle(.primaryAction) }
            }
            Text(engine.recording ? "Scanning. Tap to pause" : engine.started ? "Paused. Tap to go on" : engine.trackingReady ? "Tap to start" : "Getting ready")
                .font(.caption.weight(.medium))
            if engine.started {
                Text("\"Scan again from another side\" saves this round and pauses. Then scan the same area from a different side: the app compares both, so nothing is drawn twice. For another room, press Finish and start a new scan.")
                    .font(.caption2).foregroundStyle(Theme.sub).multilineTextAlignment(.center)
            }
        }
        .foregroundStyle(Theme.ink)
        .capturePanel()
    }

    private func finish() {
        Task {
            do {
            let (passes, points, tris) = try await engine.finish(dir: dir)
            var r = record
            r.passCount = passes
            r.pointCount = points
            r.triangleCount = tris
            r.voxelSize = engine.quality.voxel
            r.maxDepth = engine.quality.maxDepth
            done(r)
            } catch { engine.failure = error.localizedDescription }
        }
    }
}
