import SwiftUI
import RealityKit
import AsBuiltCore

/// Apple Object Capture (guided photos + LiDAR scale) → on-device photogrammetry → model.usdz, mesh.bin, fused.ply.
struct ObjectCaptureScreen: View {
    let record: ScanRecord
    let dir: URL
    let done: (ScanRecord?) -> Void
    @State private var session: ObjectCaptureSession?
    @State private var passes = 1
    /// A round is complete: its points are shown and the user chooses how to go on.
    @State private var reviewing = false
    /// Capture without a box around one object: surfaces and things nobody can walk around.
    @State private var freeform = false
    /// Apple advised against turning this object over.
    @State private var hardToTurn = false
    /// How often each of Apple's warnings came up, for the diagnostics log.
    @State private var warnings: [String: Int] = [:]
    @State private var progress: Double?
    @State private var message: String?
    @State private var rebuilding = false
    @State private var reconstructionError = false
    @State private var captureStarted: Date?
    @State private var confirmDiscard = false

    private var images: URL { dir.appendingPathComponent("Images", isDirectory: true) }
    private var checkpoint: URL { dir.appendingPathComponent("Checkpoint", isDirectory: true) }

    var body: some View {
        ZStack {
            picture
            VStack {
                topBar
                if let captureStarted, session != nil, !reviewing { elapsed(since: captureStarted) }
                if let text = hint ?? message { advice(text, isWarning: hint != nil) }
                Spacer()
                if reviewing { review } else { controls }
                if reconstructionError {
                    Button("Build the model again") { reconstruct() }.buttonStyle(.primaryAction)
                    Button("Close and keep the photos") { keepPhotos() }.buttonStyle(.secondaryAction)
                }
            }
            .padding()
        }
        .onAppear(perform: start)
        .onChange(of: session?.userCompletedScanPass) { _, complete in
            if complete == true { session?.pause(); reviewing = true }
        }
        .onChange(of: session?.feedback) { old, new in noteWarnings(new ?? [], before: old ?? []) }
        .onChange(of: session?.state) { _, state in
            guard let state else { return }
            switch state {
            case .completed: reconstruct()
            case .failed(let e):
                message = "The capture stopped: \(e.localizedDescription). The photos taken so far are kept."
                reconstructionError = hasPhotos
                Diagnostics.log("object_failed", ["step": "capture", "error": e.localizedDescription])
            default: break
            }
        }
        .confirmationDialog("Discard this object scan?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard scan", role: .destructive) { session?.cancel(); Torch.set(false); done(nil) }
            Button("Keep scanning", role: .cancel) {}
        } message: { Text("All photos and any model being built will be deleted.") }
    }

    // MARK: Parts of the screen

    @ViewBuilder private var picture: some View {
        if let session, progress == nil {
            if reviewing { CapturedPoints(session: session).ignoresSafeArea() }
            else { ObjectCaptureView(session: session).ignoresSafeArea() }
        } else if let progress {
            VStack(spacing: 12) {
                ProgressView(value: progress).tint(Theme.red)
                Text("Building the 3D model on the phone… \(Int(progress * 100)) %")
                Text("Keep the app open.").font(.caption).foregroundStyle(Theme.sub)
            }
            .padding(40)
        }
    }

    private var topBar: some View {
        HStack {
            Button {
                if (session?.numberOfShotsTaken ?? 0) > 0 || progress != nil || captureStarted != nil || reconstructionError { confirmDiscard = true }
                else { session?.cancel(); done(nil) }
            } label: { Image(systemName: "xmark").frame(width: 18) }
            .buttonStyle(.secondaryCompact).disabled(rebuilding).accessibilityLabel("Cancel")
            Spacer()
            if let s = session {
                Text("\(s.numberOfShotsTaken) of \(s.maximumNumberOfInputImages) photos · round \(passes)")
                    .font(.caption.monospacedDigit()).foregroundStyle(.white).padding(8)
                    .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: Theme.radius))
            }
        }
    }

    private func elapsed(since start: Date) -> some View {
        TimelineView(.periodic(from: start, by: 1)) { context in
            Text("Elapsed \(Int(max(0, context.date.timeIntervalSince(start)))) s")
                .font(.caption.monospacedDigit()).foregroundStyle(.white).padding(8)
                .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: Theme.radius))
        }
    }

    private func advice(_ text: String, isWarning: Bool) -> some View {
        Text(text).font(.subheadline.weight(.medium)).foregroundStyle(isWarning ? Theme.warnText : Theme.ink)
            .frame(maxWidth: .infinity, alignment: .leading).capturePanel()
    }

    /// Apple's most important live warning, in plain words.
    private var hint: String? {
        guard let s = session, progress == nil, !reviewing else { return nil }
        return ObjectHint.text(s.feedback, tracking: s.cameraTracking)
    }

    /// Shown after each round, over the points captured so far.
    private var review: some View {
        VStack(spacing: 8) {
            Text("Round \(passes) complete").font(.headline)
            Text("Turn the view and look for empty areas. What is missing here will be missing in the model. \(ObjectHint.nextRound(after: passes, freeform: freeform, hardToTurn: hardToTurn))")
                .font(.footnote).foregroundStyle(Theme.sub).multilineTextAlignment(.center)
            Button("Next round, lower or higher") { nextRound(turned: false) }.buttonStyle(.primaryAction)
            if !freeform {
                Button(hardToTurn ? "Turn it over anyway" : "Turn it over and scan the underside") { nextRound(turned: true) }
                    .buttonStyle(.secondaryAction)
            }
            Button("Build the model") { reviewing = false; session?.resume(); session?.finish() }.buttonStyle(.secondaryAction)
        }
        .foregroundStyle(Theme.ink).frame(maxWidth: .infinity).capturePanel()
    }

    @ViewBuilder private var controls: some View {
        if let s = session, progress == nil {
            Group {
                switch s.state {
                case .ready:
                    Button("Detect object") {
                        if s.startDetecting() { message = "Drag the box until it fits your object, then start." }
                        else { message = "No object found. Aim at its middle, on a surface with visible texture, or use freeform capture." }
                    }
                    if passes == 1 { Button("Freeform capture") { freeform = true; beginCapture(s) }.buttonStyle(.secondaryAction) }
                case .detecting:
                    Button("Start capture") { beginCapture(s) }
                    Button("Reset selection") { _ = s.resetDetection() }.buttonStyle(.secondaryAction)
                case .capturing:
                    HStack {
                        Button("Take photo") { s.requestImageCapture() }.buttonStyle(.secondaryAction).disabled(!s.canRequestImageCapture)
                        Button("Build model") { s.finish() }.disabled(s.numberOfShotsTaken == 0)
                    }
                case .finishing: ProgressView("Finishing…")
                default: EmptyView()
                }
            }
            .buttonStyle(.primaryAction)
        }
    }

    // MARK: Capture

    private func start() {
        guard session == nil else { return }
        guard ObjectCaptureSession.isSupported else { message = "Object Capture is not supported on this iPhone."; return }
        do {
            try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: checkpoint, withIntermediateDirectories: true)
        } catch { message = error.localizedDescription; return }
        var cfg = ObjectCaptureSession.Configuration()
        cfg.checkpointDirectory = checkpoint
        let s = ObjectCaptureSession()
        s.start(imagesDirectory: images, configuration: cfg)
        session = s
        message = "Put the object in soft, even light with space to walk around it. Shiny, transparent and very thin parts do not scan well."
    }

    private func beginCapture(_ session: ObjectCaptureSession) {
        if captureStarted == nil { captureStarted = Date() }
        message = freeform ? "Move slowly along the surface in rows, at more than one height. Photos must overlap."
            : "Walk slowly around the object until the circle is full. Keep the whole object in the picture."
        session.startCapturing()
    }

    private func nextRound(turned: Bool) {
        guard let session else { return }
        reviewing = false
        passes += 1
        if turned {
            // The session goes back to choosing the object: its box is new after turning.
            session.beginNewScanPassAfterFlip()
            message = "Turn the object over, then detect it again and fit the box."
        } else {
            session.beginNewScanPass()
            message = "Hold the phone clearly lower or higher than before and go around once more."
        }
        session.resume()
    }

    private func noteWarnings(_ now: Set<ObjectCaptureSession.Feedback>, before: Set<ObjectCaptureSession.Feedback>) {
        for f in now.subtracting(before) { warnings[ObjectHint.name(f), default: 0] += 1 }
        if now.contains(.objectNotFlippable) { hardToTurn = true }
    }

    // MARK: Model

    private var hasPhotos: Bool {
        !((try? FileManager.default.contentsOfDirectory(atPath: images.path)) ?? []).filter { !$0.hasPrefix(".") }.isEmpty
    }

    private func keepPhotos() {
        var r = record
        r.passCount = passes
        r.notes = "The 3D model was not built. The photos are kept in this scan, in the folder Images."
        done(r)
    }

    private func reconstruct() {
        guard !rebuilding else { return }
        rebuilding = true
        reconstructionError = false
        let shots = session?.numberOfShotsTaken
        session = nil
        progress = 0
        message = nil
        let images = images, checkpoint = checkpoint, dir = dir, masked = !freeform
        var fields: [String: Any] = ["rounds": passes, "freeform": freeform, "warnings": warnings]
        if let shots { fields["photos"] = shots }
        if let captureStarted { fields["seconds"] = Int(Date().timeIntervalSince(captureStarted)) }
        Diagnostics.log("object_capture", fields)
        Task { @MainActor in
            defer { rebuilding = false }
            do {
                guard PhotogrammetrySession.isSupported else { throw ExportError(message: "On-device reconstruction is unavailable on this device") }
                var cfg = PhotogrammetrySession.Configuration()
                cfg.checkpointDirectory = checkpoint
                // Freeform capture has no box: the whole area is wanted, not one object cut out of its background.
                cfg.isObjectMaskingEnabled = masked
                let ps = try PhotogrammetrySession(input: images, configuration: cfg)
                let model = dir.appendingPathComponent("model.usdz")
                try ps.process(requests: [.modelFile(url: model, detail: .reduced)])
                var unused = 0
                outputs: for try await out in ps.outputs {
                    switch out {
                    case .requestProgress(_, let f): progress = f
                    case .requestError(_, let e): throw e
                    case .invalidSample, .skippedSample: unused += 1
                    case .processingComplete: break outputs
                    case .processingCancelled: throw CancellationError()
                    default: break
                    }
                }
                let (points, check) = try await Task.detached { try ModelIOBridge.convert(usdz: model, dir: dir) }.value
                Diagnostics.log("object_model", ["points": points, "triangles": check.triangles, "unused_photos": unused, "closed": check.isClosed,
                                                 "holes": check.holes, "parts": check.parts, "size_m": [check.size.x, check.size.y, check.size.z]])
                var r = record
                r.passCount = passes
                r.pointCount = points
                r.triangleCount = check.triangles
                r.voxelSize = nil
                r.notes = check.summary
                done(r)
            } catch {
                progress = nil
                reconstructionError = true
                message = "Model failed: \(error.localizedDescription). Your photos are kept. Try again, or scan with more photos and even light."
                Diagnostics.log("object_failed", ["step": "model", "error": error.localizedDescription])
            }
        }
    }
}

/// Apple's live warnings during an object scan as plain instructions.
enum ObjectHint {
    /// The most important one, or nil when all is well.
    static func text(_ feedback: Set<ObjectCaptureSession.Feedback>, tracking: ObjectCaptureSession.Tracking) -> String? {
        if feedback.contains(.environmentTooDark) { return "Too dark: no photos are taken. Add soft light." }
        if case .limited(let reason) = tracking {
            switch reason {
            case .relocalizing: return "Position lost. Go back to where you were."
            case .insufficientFeatures: return "Too little detail to follow. Add light, or put the object on a patterned surface."
            case .excessiveMotion: return "Too fast. Move slowly and hold the phone steady."
            default: break // starting up; Apple shows its own coaching
            }
        }
        for (warning, advice) in order where feedback.contains(warning) { return advice }
        return nil
    }

    private static var order: [(ObjectCaptureSession.Feedback, String)] {
        var list: [(ObjectCaptureSession.Feedback, String)] = [
            (.movingTooFast, "Too fast. Move slowly, or the photos will be blurred."),
            (.objectTooClose, "Too close. Step back until the whole object is in the picture."),
            (.objectTooFar, "Too far. Move closer until the object fills most of the picture."),
            (.outOfFieldOfView, "The object is outside the picture. Aim at its middle."),
            (.environmentLowLight, "Low light lowers the quality. Add soft, even light.")
        ]
        if #available(iOS 17.4, *) {
            list.append((.objectNotDetected, "Object not found by itself. Drag the box until it fits your object."))
        }
        list.append((.overCapturing, "This iPhone cannot use more photos. Build the model now."))
        return list
    }

    /// What to do after a round. Apple advises three.
    static func nextRound(after rounds: Int, freeform: Bool, hardToTurn: Bool) -> String {
        if rounds >= 3 { return "Three rounds are done, which is enough for most objects." }
        if freeform { return "Go over the area again from another height if a side is thin." }
        if hardToTurn { return "This object has too little texture to be turned over. Do three rounds at different heights instead." }
        return "Three rounds are best: at different heights, or turned over if the object is solid and has texture."
    }

    static func name(_ f: ObjectCaptureSession.Feedback) -> String { String(describing: f) }
}

/// The points captured so far, with the places of the photos where the system can show them.
private struct CapturedPoints: View {
    let session: ObjectCaptureSession

    var body: some View {
        if #available(iOS 18.0, *) { ObjectCapturePointCloudView(session: session).showShotLocations(true) }
        else { ObjectCapturePointCloudView(session: session) }
    }
}
