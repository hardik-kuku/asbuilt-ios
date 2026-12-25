import SwiftUI
import SceneKit
import AsBuiltCore

/// Finds every meter reference in the scan, then grades the scan (LOA) with AccuracyAnalyzer.
struct CheckupView: View {
    @EnvironmentObject var store: ProjectStore
    let project: ProjectRecord
    let scan: ScanRecord
    @State private var cloud: PointCloud?
    @State private var display = PointCloud()
    @State private var passes: [PointCloud] = []
    @State private var checkup = ScanCheckup()
    @State private var matchRef: ReferenceItem?
    @State private var loadError: String?
    @State private var help = false
    @State private var unmatching: ReferenceItem?
    /// Which points `cloud` holds.
    @State private var points: String?
    @State private var rereading = false
    @State private var unread = 0

    var body: some View {
        let refs = store.references(for: project)
        List {
            Section {
                Group {
                    if let r = checkup.result {
                        LOABadge(result: r, report: AccuracyReport(checkup, refs))
                        Text("Difference between the scan and your measurements").font(.footnote).foregroundStyle(Theme.sub)
                        StatRow([(Fmt.signedMM(r.bias), "Average"), (Fmt.mm(r.rmsRaw), "Typical"), (Fmt.mm(r.maxAbsRaw), "Largest")]
                                + (r.repeatability.map { [("±\(Fmt.mm($0))", "Between rounds")] } ?? []))
                        ForEach(r.holds ?? [], id: \.self) { Label($0, systemImage: "hand.raised").font(.footnote).foregroundStyle(Theme.redText) }
                        ForEach(r.warnings, id: \.self) { Notice($0) }
                        if checkup.matches.contains(where: { $0.outdated == true }) {
                            Button(rereading ? "Reading…" : "Read the changed scan at the same places") { reread(refs) }
                                .buttonStyle(.secondaryAction).disabled(cloud == nil || rereading)
                        }
                        if unread > 0 {
                            Notice("\(unread) \(unread == 1 ? "distance" : "distances") could not be read at the same places. Tap them again in 3D.")
                        }
                    } else {
                        Text("Show the app where you measured at least 3 distances. It compares them with the scan and estimates how big the error of the scan is.")
                            .foregroundStyle(Theme.sub)
                    }
                    Button("What do these numbers mean?", systemImage: "questionmark.circle") { help = true }.buttonStyle(.secondaryAction)
                }
                .premiumRow(separator: .hidden)
            }
            Section {
                if refs.measuredItems.isEmpty {
                    Text("First measure 3 distances on site with your laser meter or tape.").foregroundStyle(Theme.sub).premiumRow(separator: .hidden)
                }
                ForEach(refs.measuredItems) { item in
                    let m = checkup.matches.first { $0.referenceID == item.id }
                    Button { matchRef = item } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name).font(.body.weight(.medium)).foregroundStyle(Theme.ink)
                                Text("Measured \(Fmt.m(item.value ?? 0))" + (m.map { " · scan \(Fmt.m($0.distance.value))" } ?? ""))
                                    .font(.footnote.monospacedDigit()).foregroundStyle(Theme.sub)
                            }
                            Spacer()
                            if let m, let v = item.value {
                                Text(Fmt.signedMM(m.distance.value - v)).font(.body.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(abs(m.distance.value - v) < 0.01 ? Theme.ink : Theme.warnText)
                            } else {
                                Text(cloud == nil ? "Loading…" : "Show in 3D").font(.subheadline.weight(.semibold)).foregroundStyle(cloud == nil ? Theme.sub : Theme.ink)
                            }
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.sub)
                        }
                        .padding(.vertical, 5).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(cloud == nil)
                    .swipeActions(allowsFullSwipe: false) { if m != nil { Button("Remove match") { unmatching = item }.tint(Theme.red) } }
                    .premiumRow()
                }
                // Always there: a link that goes away while its page is open would close that page.
                NavigationLink { ReferencesView(project: project) } label: {
                    RowLabel(icon: refs.measuredItems.isEmpty ? "plus" : "ruler", title: refs.measuredItems.isEmpty ? "Add my measurements" : "My measurements",
                             detail: refs.measuredItems.isEmpty ? nil : "Add or change the distances you measured by hand")
                }
                .premiumRow()
            } header: { SectionTitle("Your distances") }
            Toggle(isOn: $checkup.applyScale) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Try a size correction").font(.body.weight(.medium))
                    Text("Shows what the error would be if the whole scan was made a little bigger or smaller. Your scan and files are not corrected.").font(.footnote).foregroundStyle(Theme.sub)
                }
            }
            .toggleStyle(SquareToggleStyle())
            .onChange(of: checkup.applyScale) { _, _ in recompute(refs) }
            .premiumRow(separator: .hidden)
            if let loadError { Text(loadError).foregroundStyle(Theme.redText).premiumRow(separator: .hidden) }
        }
        .premiumList()
        .navigationTitle("Check the accuracy")
        .sheet(isPresented: $help) { HelpView(start: .accuracy) }
        .onAppear {
            // Back from My measurements: the distances may have changed.
            if cloud != nil, checkup.grade(with: store.references(for: project)) { store.save(checkup, for: scan, in: project) }
        }
        .confirmationDialog("Remove the match for \"\(unmatching?.name ?? "")\"?", isPresented: Binding(get: { unmatching != nil }, set: { if !$0 { unmatching = nil } }),
                            titleVisibility: .visible) {
            Button("Remove match", role: .destructive) {
                if let id = unmatching?.id { checkup.matches.removeAll { $0.referenceID == id }; recompute(refs) }
                unmatching = nil
            }
            Button("Cancel", role: .cancel) { unmatching = nil }
        } message: { Text("The two places you tapped in 3D are forgotten. Your measurement stays.") }
        .task { await load() }
        .fullScreenCover(item: $matchRef) { item in
            if let cloud {
                MatchSheet(reference: item, cloud: cloud, display: display, passes: passes, radius: scan.kind.patchRadius) { read in
                    var match = read
                    match.points = points
                    checkup.matches.removeAll { $0.referenceID == match.referenceID }
                    checkup.matches.append(match)
                    recompute(refs)
                }
            }
        }
    }

    @MainActor private func load() async {
        guard cloud == nil else { return }
        checkup = store.checkup(for: scan, in: project) ?? ScanCheckup()
        let dir = store.url(for: scan, in: project)
        let result = await Task.detached { () -> (PointCloud?, [PointCloud], String?) in
            let stamp = ScanStamp.ofScan(in: dir)
            let fused = (try? Data(contentsOf: dir.appendingPathComponent("fused.ply"))).flatMap { try? PLY.readPointCloud($0) }
            var passes: [PointCloud] = []
            var i = 1
            while let d = try? Data(contentsOf: dir.appendingPathComponent("pass\(i).ply")) {
                if let c = try? PLY.readPointCloud(d) { passes.append(c) }
                i += 1
            }
            return (fused, passes, stamp)
        }.value
        guard let fused = result.0, !fused.isEmpty else { loadError = "No point cloud in this scan."; return }
        // The distances may have changed since this check was saved.
        if !checkup.matches.isEmpty, checkup.grade(with: store.references(for: project)) { store.save(checkup, for: scan, in: project) }
        display = fused.subsampled(maxPoints: 400_000)
        passes = result.1
        points = result.2
        cloud = fused
    }

    /// Measures the outdated distances again in the points as they are now, where they were tapped before.
    private func reread(_ refs: FieldReferences) {
        guard let cloud, !rereading else { return }
        rereading = true
        let old = checkup.matches.filter { $0.outdated == true }, radius = scan.kind.patchRadius, stamp = points
        Task { @MainActor in
            let new = await Task.detached { () -> [ReferenceMatch] in
                old.compactMap { m in
                    let a = Measurer.pick(at: m.pickA.point, in: cloud, radius: radius), b = Measurer.pick(at: m.pickB.point, in: cloud, radius: radius)
                    guard let value = Measurer.remeasure(m.pickA.point, m.pickB.point, in: cloud, method: m.distance.method, radius: radius) else { return nil }
                    var out = m
                    out.pickA = a
                    out.pickB = b
                    out.distance.value = value
                    out.points = stamp
                    out.outdated = nil
                    return out
                }
            }.value
            rereading = false
            unread = old.count - new.count
            for m in new {
                if let i = checkup.matches.firstIndex(where: { $0.referenceID == m.referenceID }) { checkup.matches[i] = m }
            }
            recompute(refs)
        }
    }

    private func recompute(_ refs: FieldReferences) {
        checkup.grade(with: refs)
        store.save(checkup, for: scan, in: project)
    }
}

/// Tap A then B on the point cloud; planes are fitted around each tap like a laser meter would see them.
struct MatchSheet: View {
    @Environment(\.dismiss) private var dismiss
    let reference: ReferenceItem
    let cloud: PointCloud
    let display: PointCloud
    let passes: [PointCloud]
    let radius: Double
    let onSave: (ReferenceMatch) -> Void
    @State private var picks: [PickResult] = []
    @State private var result: (ScanDistance, [Double])?
    @State private var busy = false
    @State private var note = ""
    @AppStorage("measurementUnits") private var units = "both"

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                PointCloudSceneView(cloud: display, markers: picks.map(\.point), markerRadius: max(0.003, radius / 5), onTap: tap)
                    .ignoresSafeArea(edges: .bottom)
                VStack(spacing: 6) {
                    Text(instruction).font(.callout)
                    if !note.isEmpty { Text(note).font(.caption).foregroundStyle(Theme.warnText) }
                    if let r = result {
                        let d = r.0, p = r.1
                        Text(Fmt.measurement(d.value, units: units)).font(.title2.bold().monospacedDigit()).tracking(-0.5)
                        if let v = reference.value {
                            Text("Measured by hand \(Fmt.measurement(v, units: units)) · \(Fmt.signedMM(d.value - v))").font(.caption.monospacedDigit())
                        }
                        Text("\(d.method.plain)\(d.angleDeg.map { String(format: " · %.1f°", $0) } ?? "")\(p.isEmpty ? "" : " · measured again in \(p.count) \(p.count == 1 ? "round" : "rounds")")")
                            .font(.caption)
                    }
                    if busy { ProgressView() }
                    if !picks.isEmpty { Button("Start again") { picks = []; result = nil; note = "" }.buttonStyle(.secondaryAction) }
                }
                .foregroundStyle(Theme.ink)
                .padding().frame(maxWidth: .infinity).background(Theme.bg.ignoresSafeArea(edges: .bottom))
                .overlay(alignment: .top) { Theme.line.frame(height: 1) }
            }
            .navigationTitle(reference.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button(reference.value == nil ? "Done" : "Save") {
                        if let r = result, picks.count == 2 {
                            onSave(ReferenceMatch(referenceID: reference.id, pickA: picks[0], pickB: picks[1], distance: r.0, passDistances: r.1))
                        }
                        dismiss()
                    }
                    .disabled(result == nil)
                }
            }
        }
    }

    private var instruction: String {
        let what = reference.pointToPoint ? "edge or corner" : "surface"
        switch picks.count {
        case 0: return "Drag to turn, pinch to zoom. Then tap the first \(what). \(reference.hint.isEmpty ? reference.name : reference.hint)"
        case 1: return "Tap the second \(what)"
        default: return "Turn the scan to see if both points are right. Then tap Save."
        }
    }

    private func tap(origin: Vec3, direction: Vec3) {
        guard !busy, picks.count < 2 else { return }
        busy = true
        note = ""
        let cloud = cloud, passes = passes, radius = radius, p2p = reference.pointToPoint, prior = picks
        Task { @MainActor in
            let out = await Task.detached { () -> (PickResult, (ScanDistance, [Double])?)? in
                guard let hit = PointPicker.pick(in: cloud, origin: origin, direction: direction) else { return nil }
                let pick = Measurer.pick(at: hit, in: cloud, radius: radius)
                guard let a = prior.first else { return (pick, nil) }
                let d = Measurer.distance(a, pick, allowPlanes: !p2p)
                let pd = passes.compactMap { Measurer.remeasure(a.point, pick.point, in: $0, method: d.method, radius: radius) }
                return (pick, (d, pd))
            }.value
            busy = false
            guard let out else { note = "No surface there. Tap on points."; return }
            picks.append(out.0)
            result = out.1
            if out.0.plane == nil && !p2p { note = "No flat surface here, so the point itself is used." }
        }
    }
}

/// SceneKit point cloud with tap → world ray, used for matching and held-area review.
struct PointCloudSceneView: UIViewRepresentable {
    let cloud: PointCloud
    let markers: [Vec3]
    let markerRadius: Double
    let onTap: (Vec3, Vec3) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        let v = SCNView()
        // White walls and ceilings would not show on the white look, so this view stays dark in both looks.
        v.backgroundColor = Theme.hex(0x0B0C11)
        v.isAccessibilityElement = true
        v.accessibilityLabel = "3D scan"
        v.allowsCameraControl = true
        v.defaultCameraController.interactionMode = .orbitTurntable
        let scene = SCNScene()
        scene.rootNode.addChildNode(Self.node(for: cloud))
        let m = SCNNode(); m.name = "markers"
        scene.rootNode.addChildNode(m)
        v.scene = scene
        v.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:))))
        context.coordinator.view = v
        return v
    }

    func updateUIView(_ v: SCNView, context: Context) {
        context.coordinator.onTap = onTap
        guard let m = v.scene?.rootNode.childNode(withName: "markers", recursively: false) else { return }
        m.childNodes.forEach { $0.removeFromParentNode() }
        for p in markers {
            let s = SCNNode(geometry: SCNSphere(radius: markerRadius))
            s.geometry?.firstMaterial?.diffuse.contents = Theme.hex(0xDA483B)
            s.geometry?.firstMaterial?.lightingModel = .constant
            s.position = SCNVector3(Float(p.x), Float(p.y), Float(p.z))
            m.addChildNode(s)
        }
    }

    static func node(for c: PointCloud) -> SCNNode {
        let n = c.count
        let pos = c.positions.withUnsafeBytes { Data($0) }
        let idx = (0..<UInt32(n)).map { $0 }.withUnsafeBytes { Data($0) }
        let vs = SCNGeometrySource(data: pos, semantic: .vertex, vectorCount: n, usesFloatComponents: true,
                                   componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        let cs = CloudColours.source(c.colors)
        let el = SCNGeometryElement(data: idx, primitiveType: .point, primitiveCount: n, bytesPerIndex: 4)
        el.pointSize = 3
        el.minimumPointScreenSpaceRadius = 1
        el.maximumPointScreenSpaceRadius = 2
        let g = SCNGeometry(sources: [vs, cs], elements: [el])
        g.firstMaterial?.lightingModel = .constant
        return SCNNode(geometry: g)
    }

    @MainActor
    final class Coordinator: NSObject {
        weak var view: SCNView?
        var onTap: ((Vec3, Vec3) -> Void)?

        @objc func tap(_ g: UITapGestureRecognizer) {
            guard let v = view else { return }
            let p = g.location(in: v)
            let a = v.unprojectPoint(SCNVector3(Float(p.x), Float(p.y), 0))
            let b = v.unprojectPoint(SCNVector3(Float(p.x), Float(p.y), 1))
            let o = Vec3(Double(a.x), Double(a.y), Double(a.z))
            onTap?(o, Vec3(Double(b.x), Double(b.y), Double(b.z)) - o)
        }
    }
}
