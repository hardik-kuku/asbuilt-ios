import SwiftUI
import ARKit
import AVFoundation
import simd
import AsBuiltCore

/// One observed endpoint, retained in the local AR world coordinate system.
private struct SpanEndpoint: Codable {
    let session: UUID
    let capturedAt: Date
    let frameTimestamp: TimeInterval
    let point: Vec3
    let cameraPosition: Vec3
    let cameraTransform: [Float]
    let depthX: Int
    let depthY: Int
    let depthWidth: Int
    let depthHeight: Int
    let imageWidth: Int
    let imageHeight: Int
    let intrinsics: [Float]
    let depth: Float
    let depthPatch: [Float]
}

private struct MarkedSpanRecord: Codable {
    let id: UUID
    let date: Date
    let label: String
    let device: String
    let os: String
    let endpoints: [SpanEndpoint]
    let firstMetres: Double?
    let secondMetres: Double?
    let referenceMetres: Double?
    let toleranceMetres: Double?
    let repeatLimitMetres: Double?
    let marksConfirmed: Bool
    let result: SpanCheck
}

@MainActor
private final class MarkedSpanCapture: NSObject, ObservableObject, ARSessionDelegate {
    let view = ARSCNView(frame: .zero)
    @Published private(set) var endpoints: [SpanEndpoint] = []
    @Published private(set) var ready = false
    @Published var confirmed = false
    @Published private(set) var note = "Start an independent measurement."
    private var running = false
    private var sessionID = UUID()
    private var requestID = UUID()
    private var lastTimestamp = -1.0

    var distances: [Double] {
        stride(from: 0, to: endpoints.count - endpoints.count % 2, by: 2).map { index in
            (endpoints[index + 1].point - endpoints[index].point).length
        }
    }

    override init() {
        super.init()
        view.session.delegate = self
        view.session.delegateQueue = .main
    }

    func begin() {
        stop()
        guard ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) else {
            note = "Scene depth is unavailable on this device. Use an independent manual measurement."
            return
        }
        let request = requestID
        note = "Checking camera access…"
        Task { @MainActor in
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            guard request == self.requestID else { return }
            guard granted else { self.note = "Camera access is required. Enable it in Settings."; return }
            let configuration = ARWorldTrackingConfiguration()
            configuration.frameSemantics = [.sceneDepth]
            self.sessionID = UUID()
            self.running = true
            self.lastTimestamp = -1
            self.view.session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
            self.note = "Move slowly until tracking is ready."
        }
    }

    func clear(_ reason: String) {
        endpoints.removeAll()
        confirmed = false
        note = reason
    }

    func stop() {
        requestID = UUID()
        running = false
        ready = false
        view.session.pause()
        clear("Measurement paused. Restart to capture a new span.")
    }

    nonisolated func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        let normal: Bool
        if case .normal = camera.trackingState { normal = true } else { normal = false }
        MainActor.assumeIsolated {
            guard running else { return }
            ready = normal
            if !normal { clear("Tracking lost. Both observed spans must be repeated.") }
            else if endpoints.isEmpty { note = "Aim at visible mark A." }
        }
    }

    nonisolated func sessionWasInterrupted(_ session: ARSession) {
        MainActor.assumeIsolated { stop() }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        MainActor.assumeIsolated { stop(); note = "Camera session failed. Restart measurement." }
    }

    func mark() {
        guard running, ready, endpoints.count < 4,
              let frame = view.session.currentFrame, case .normal = frame.camera.trackingState,
              frame.timestamp > lastTimestamp,
              abs(ProcessInfo.processInfo.systemUptime - frame.timestamp) < 0.5,
              let endpoint = endpoint(in: frame) else {
            clear("Unknown depth at the requested mark. Show both marks and capture again.")
            return
        }
        lastTimestamp = frame.timestamp
        endpoints.append(endpoint)
        if endpoints.count % 2 == 0, let distance = distances.last, !(distance.isFinite && distance > 0) {
            clear("Invalid span. Capture two distinct marks.")
            return
        }
        switch endpoints.count {
        case 1, 3: note = "Aim at visible mark B."
        case 2: note = "Move slightly, then repeat the same marks A and B."
        default: note = "Compare both measurements against your independent reference."
        }
    }

    private func endpoint(in frame: ARFrame) -> SpanEndpoint? {
        guard let sceneDepth = frame.sceneDepth, let confidence = sceneDepth.confidenceMap else { return nil }
        let map = sceneDepth.depthMap
        let width = CVPixelBufferGetWidth(map), height = CVPixelBufferGetHeight(map)
        guard width >= 3, height >= 3, view.bounds.width > 0, view.bounds.height > 0,
              CVPixelBufferGetWidth(confidence) == width, CVPixelBufferGetHeight(confidence) == height,
              CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_DepthFloat32,
              CVPixelBufferGetPixelFormatType(confidence) == kCVPixelFormatType_OneComponent8 else { return nil }
        let orientation = view.window?.windowScene?.interfaceOrientation ?? .portrait
        let sensor = CGPoint(x: 0.5, y: 0.5).applying(frame.displayTransform(for: orientation, viewportSize: view.bounds.size).inverted())
        guard sensor.x.isFinite, sensor.y.isFinite, sensor.x >= 0, sensor.x < 1, sensor.y >= 0, sensor.y < 1 else { return nil }
        let x = Int(sensor.x * CGFloat(width)), y = Int(sensor.y * CGFloat(height))
        guard x >= 1, x < width - 1, y >= 1, y < height - 1,
              CVPixelBufferLockBaseAddress(map, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        guard CVPixelBufferLockBaseAddress(confidence, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(confidence, .readOnly) }
        guard let depthBase = CVPixelBufferGetBaseAddress(map), let confidenceBase = CVPixelBufferGetBaseAddress(confidence) else { return nil }
        var patch: [Float] = [], high: [Bool] = []
        for row in (y - 1)...(y + 1) {
            let depthRow = depthBase.advanced(by: row * CVPixelBufferGetBytesPerRow(map)).assumingMemoryBound(to: Float.self)
            let confidenceRow = confidenceBase.advanced(by: row * CVPixelBufferGetBytesPerRow(confidence)).assumingMemoryBound(to: UInt8.self)
            for column in (x - 1)...(x + 1) {
                patch.append(depthRow[column])
                high.append(Int(confidenceRow[column]) == ARConfidenceLevel.high.rawValue)
            }
        }
        guard let depth = SpanCheck.centerDepth(patch, confidence: high) else { return nil }
        let k = frame.camera.intrinsics, size = frame.camera.imageResolution
        let u = (Float(x) + 0.5) * Float(size.width) / Float(width) - 0.5
        let v = (Float(y) + 0.5) * Float(size.height) / Float(height) - 0.5
        let cameraPoint = SIMD4<Float>((u - k[2].x) * depth / k[0].x, -(v - k[2].y) * depth / k[1].y, -depth, 1)
        let transform = frame.camera.transform
        let world = transform * cameraPoint
        guard world.x.isFinite, world.y.isFinite, world.z.isFinite else { return nil }
        let camera = transform.columns.3
        let columns = [transform.columns.0, transform.columns.1, transform.columns.2, camera]
        return SpanEndpoint(session: sessionID, capturedAt: Date(), frameTimestamp: frame.timestamp,
                            point: Vec3(Double(world.x), Double(world.y), Double(world.z)),
                            cameraPosition: Vec3(Double(camera.x), Double(camera.y), Double(camera.z)),
                            cameraTransform: columns.flatMap { [$0.x, $0.y, $0.z, $0.w] }, depthX: x, depthY: y,
                            depthWidth: width, depthHeight: height, imageWidth: Int(size.width), imageHeight: Int(size.height),
                            intrinsics: [k[0].x, k[1].y, k[2].x, k[2].y],
                            depth: depth, depthPatch: patch)
    }
}

private struct SpanCameraPreview: UIViewRepresentable {
    let view: ARSCNView
    func makeUIView(context: Context) -> ARSCNView { view }
    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}

/// Field check independent of a generated model, with explicit unknown and hold states.
struct MarkedSpanView: View {
    @StateObject private var capture = MarkedSpanCapture()
    @Environment(\.scenePhase) private var phase
    @AppStorage("measurementUnits") private var units = "both"
    @State private var feature = ""
    @State private var reference = ""
    @State private var tolerance = ""
    @State private var repeatLimit = ""
    @State private var saved: URL?
    @State private var error: String?
    @FocusState private var typing: Bool

    private var inputUnit: String { units == "imperial" ? "in" : "mm" }
    private func metres(_ text: String) -> Double? {
        TypedNumber.positive(text).map { $0 * (units == "imperial" ? 0.0254 : 0.001) }
    }
    private var result: SpanCheck {
        SpanCheck.evaluate(first: capture.distances.first, second: capture.distances.dropFirst().first,
                           reference: metres(reference), tolerance: metres(tolerance), repeatLimit: metres(repeatLimit),
                           confirmed: capture.confirmed, metric: true, stable: capture.ready)
    }

    private var resultText: String {
        switch result {
        case .withinLimits: return "Within entered limits for these two visible marks only."
        case .missingEvidence: return "Unknown · two observations and confirmation required."
        case .unknownScale: return "Unknown · scale unavailable."
        case .trackingUnstable: return "Hold · tracking not stable. Restart."
        case .invalidInput: return "Hold · enter a positive reference and limits."
        case .repeatDisagreement: return "Hold · repeat measurements disagree. Recapture."
        case .referenceDisagreement: return "Hold · measured span exceeds the entered tolerance."
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    SpanCameraPreview(view: capture.view)
                        .frame(height: 260)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .overlay { Image(systemName: "plus.circle").font(.largeTitle).foregroundStyle(.white).shadow(radius: 3).allowsHitTesting(false) }
                    Text(capture.note).font(.headline)
                    HStack {
                        Button("Mark \(capture.endpoints.count % 2 == 0 ? "A" : "B")", systemImage: "scope") { typing = false; saved = nil; capture.mark() }
                            .buttonStyle(.borderedProminent).disabled(!capture.ready || capture.endpoints.count == 4)
                        Button(capture.ready ? "Restart" : "Start camera") { typing = false; saved = nil; capture.begin() }.buttonStyle(.bordered)
                    }
                    HStack {
                        reading("Pass 1", capture.distances.first)
                        reading("Pass 2", capture.distances.dropFirst().first)
                    }
                    Text("Use the same two visible marks on a rigid opaque surface for both passes. If either mark is hidden or ambiguous, leave the span unknown.")
                        .font(.caption).foregroundStyle(.secondary)
                    TextField("Feature / room label", text: $feature).focused($typing)
                    Group {
                        TextField("Independent reference (\(inputUnit))", text: $reference)
                        TextField("Allowed error (\(inputUnit))", text: $tolerance)
                        TextField("Allowed repeat difference (\(inputUnit))", text: $repeatLimit)
                    }.keyboardType(.decimalPad).focused($typing)
                    if [reference, tolerance, repeatLimit].contains(where: { !$0.isEmpty && metres($0) == nil }) {
                        Text("One of these is not a number. Type it like 12.5 or 12,5.").font(.caption).foregroundStyle(Theme.redText)
                    }
                    Button("Done entering numbers") { typing = false }.font(.caption)
                    Toggle("I observed the same two marks in both passes and measured their separation independently.", isOn: $capture.confirmed)
                        .disabled(capture.endpoints.count != 4)
                    Label(resultText, systemImage: result == .withinLimits ? "checkmark.circle" : "exclamationmark.circle")
                        .font(.headline).foregroundStyle(result == .withinLimits ? Color.green : Color.orange)
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                    if let first = capture.distances.first, let second = capture.distances.dropFirst().first {
                        Text("Repeat difference \(Fmt.measurement(abs(first - second), units: units))").font(.caption)
                    }
                    Button("Missing or hidden — clear observation") { saved = nil; capture.clear("Unknown span. Capture both marks or record a manual measurement.") }
                        .buttonStyle(.bordered)
                    Button("Save evidence locally", systemImage: "square.and.arrow.down") { save() }
                        .buttonStyle(.borderedProminent).disabled(feature.trimmingCharacters(in: .whitespaces).isEmpty || saved != nil)
                    if let saved { ShareLink(item: saved) { Label("Share measurement record", systemImage: "square.and.arrow.up") } }
                    if let error { Text(error).font(.caption).foregroundStyle(.red) }
                }
                .textFieldStyle(.roundedBorder)
                .padding()
            }
            .navigationTitle("Measure & verify")
            .onChange(of: reference) { _, _ in invalidateConfirmation() }
            .onChange(of: tolerance) { _, _ in invalidateConfirmation() }
            .onChange(of: repeatLimit) { _, _ in invalidateConfirmation() }
            .onChange(of: feature) { _, _ in saved = nil }
            .onChange(of: units) { _, _ in reference = ""; tolerance = ""; repeatLimit = ""; invalidateConfirmation() }
            .onChange(of: capture.confirmed) { _, _ in saved = nil }
            .onDisappear { capture.stop() }
            .onChange(of: phase) { _, newPhase in if newPhase == .background { capture.stop() } }
        }
    }

    private func reading(_ name: String, _ value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value.map { Fmt.measurement($0, units: units) } ?? "Unknown").font(.subheadline.bold())
        }.frame(maxWidth: .infinity, alignment: .leading).padding(10).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private func invalidateConfirmation() { capture.confirmed = false; saved = nil }

    private func save() {
        typing = false
        do {
            let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("SpanChecks", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let id = UUID()
            let record = MarkedSpanRecord(id: id, date: Date(), label: feature, device: DeviceInfo.marketingName,
                                          os: DeviceInfo.systemVersion, endpoints: capture.endpoints,
                                          firstMetres: capture.distances.first, secondMetres: capture.distances.dropFirst().first,
                                          referenceMetres: metres(reference), toleranceMetres: metres(tolerance), repeatLimitMetres: metres(repeatLimit),
                                          marksConfirmed: capture.confirmed, result: result)
            let url = root.appendingPathComponent("span-\(id.uuidString).json")
            try JSONIO.write(record, to: url)
            saved = url
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
