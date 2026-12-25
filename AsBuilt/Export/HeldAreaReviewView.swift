import SwiftUI
import SceneKit
import AsBuiltCore

/// Shows what a pass held back over the merged model, as recorded or at the proposed correction, and lets the user
/// align and merge it, keep it out, add it as recorded, or undo. Files: see `HeldReview`.
struct HeldAreaReviewView: View {
    @EnvironmentObject private var store: ProjectStore
    let dir: URL
    @AppStorage("measurementUnits") private var units = "both"

    @State private var content: HeldReview.Content?
    @State private var ledger = HeldAreaLedger()
    @State private var selected: String?
    @State private var hiddenPasses: Set<Int> = []
    @State private var showsHeld = true
    @State private var showsCorrected = false
    @State private var saving = false
    @State private var error: String?

    private var items: [HeldItem] { content?.items ?? [] }
    private var passes: [HeldReview.PassCloud] { content?.passes ?? [] }
    private var openCorrections: [HeldItem] { items.filter { $0.isCertain && decision($0) == nil } }

    var body: some View {
        Group {
            if content == nil {
                if let error { ContentUnavailableView("Unable to load review", systemImage: "exclamationmark.triangle", description: Text(error)) }
                else { ProgressView("Loading passes") }
            } else if items.isEmpty {
                ContentUnavailableView("Nothing held for review", systemImage: "checkmark.seal",
                                       description: Text("Every pass of this scan fits the passes before it, or only added new surfaces."))
            } else {
                VStack(spacing: 0) {
                    PassLayersView(layers: layers)
                        .frame(minHeight: 260)
                        .overlay(alignment: .topLeading) { legend }
                        .overlay { if saving { ProgressView("Rebuilding the model…").capturePanel() } }
                    list
                }
            }
        }
        .navigationTitle("Held parts")
        .task { await load() }
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label("Not decided", systemImage: "circle.fill").foregroundStyle(.orange)
            Label("In the model", systemImage: "plus.circle.fill").foregroundStyle(.green)
            Label("Kept out", systemImage: "minus.circle.fill").foregroundStyle(.red)
            Label("Selected", systemImage: "scope").foregroundStyle(.cyan)
        }
        .font(.caption2).padding(6)
        .background(Color(uiColor: Theme.hex(0x0B0C11)).opacity(0.85), in: RoundedRectangle(cornerRadius: Theme.radius))
        .padding(8)
    }

    // MARK: 3D view

    private var layers: [PassLayersView.Layer] {
        var out: [PassLayersView.Layer] = passes.map { pass in
            PassLayersView.Layer(id: "pass \(pass.number)", cloud: pass.cloud, tint: .white,
                                 isVisible: !hiddenPasses.contains(pass.number))
        }
        for item in items {
            let d = decision(item)
            // What is in the model is always shown where the model has it.
            let isCorrected = d == .alignAndAdd || (d != .addToModel && showsCorrected && item.corrected != nil)
            out.append(PassLayersView.Layer(id: item.id + " recorded", cloud: item.recorded, tint: tint(item, d),
                                            isVisible: showsHeld && !isCorrected))
            if let corrected = item.corrected {
                out.append(PassLayersView.Layer(id: item.id + " corrected", cloud: corrected, tint: tint(item, d),
                                                isVisible: showsHeld && isCorrected))
            }
        }
        return out
    }

    private func tint(_ item: HeldItem, _ d: HeldAreaLedger.Decision?) -> UIColor {
        if selected == item.id { return .systemCyan }
        switch d {
        case .alignAndAdd, .addToModel: return .systemGreen
        case .keepOut: return .systemRed
        case nil: return .systemOrange
        }
    }

    // MARK: List

    private var list: some View {
        List {
            Section {
                if items.contains(where: { $0.corrected != nil }) {
                    ChoiceBar(label: "Position of the held parts", options: [(false, "As recorded"), (true, "Corrected")],
                              selection: $showsCorrected)
                        .premiumRow(separator: .hidden)
                }
                if openCorrections.count > 1 {
                    Button("Align and merge all \(openCorrections.count) shifted parts") { decide(openCorrections, .alignAndAdd) }
                        .buttonStyle(.primaryAction).premiumRow(separator: .hidden)
                }
                Text("These parts did not match the earlier passes, so they are not in the model yet. Compare “As recorded” with “Corrected”: a correction is right when walls and beams fall on each other.")
                    .font(.footnote).foregroundStyle(Theme.sub).premiumRow(separator: .hidden)
            }
            Section {
                ForEach(items) { item in row(item).premiumRow(background: selected == item.id ? Theme.panel : Theme.bg) }
            } header: { SectionTitle("Held parts", detail: "\(items.count)") }
            if let error { Section { Text(error).foregroundStyle(Theme.redText).font(.footnote).premiumRow() } }
            Section {
                Toggle("Held parts", isOn: $showsHeld).toggleStyle(SquareToggleStyle()).premiumRow()
                ForEach(passes) { pass in
                    Toggle("Pass \(pass.number), merged part", isOn: isShown(pass.number)).toggleStyle(SquareToggleStyle()).premiumRow()
                }
                Notice("The 3D mesh of this capture stays marked unreviewed: it contains every pass as recorded. Use the point cloud for reviewed geometry.")
                    .premiumRow(separator: .hidden)
            } header: { SectionTitle("Show in 3D") }
        }
        .premiumList()
        .disabled(saving)
    }

    private func isShown(_ pass: Int) -> Binding<Bool> {
        Binding(get: { !hiddenPasses.contains(pass) },
                set: { if $0 { hiddenPasses.remove(pass) } else { hiddenPasses.insert(pass) } })
    }

    private func row(_ item: HeldItem) -> some View {
        let d = decision(item)
        return VStack(alignment: .leading, spacing: 6) {
            Button { selected = selected == item.id ? nil : item.id } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pass \(item.pass) · \(title(item))").font(.body.weight(.medium)).foregroundStyle(Theme.ink)
                    if let shift = item.shift, shift > 0 {
                        Text("Shift: \(Fmt.measurement(shift, units: units))").font(.footnote).foregroundStyle(Theme.ink)
                    }
                    Text("\(scanTime(item))\(item.pointCount.formatted()) points · \(status(d))").font(.footnote).foregroundStyle(Theme.sub)
                    Text(advice(item)).font(.footnote).foregroundStyle(Theme.sub)
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Highlights this part in the 3D view")
            HStack {
                if item.corrected != nil { choice(item.isCertain ? "Align and merge" : "Align anyway", .alignAndAdd, item, d) }
                choice("Keep out", .keepOut, item, d)
                if item.corrected != nil {
                    Menu {
                        Button("Add as recorded: it is a separate real element") { decide([item], .addToModel) }.disabled(d == .addToModel)
                    } label: { Image(systemName: "ellipsis").frame(width: 18) }
                    .menuStyle(.button).buttonStyle(.secondaryCompact).accessibilityLabel("More choices")
                } else {
                    choice("Add to model", .addToModel, item, d)
                }
                Button("Undo", systemImage: "arrow.uturn.backward") { undo(item) }
                    .buttonStyle(.secondaryCompact).labelStyle(.iconOnly).disabled(d == nil)
                    .accessibilityLabel("Undo the last decision for this part")
            }
        }
    }

    private func choice(_ title: String, _ value: HeldAreaLedger.Decision, _ item: HeldItem, _ current: HeldAreaLedger.Decision?) -> some View {
        Button(title) { decide([item], value) }
            .buttonStyle(SecondaryButtonStyle(selected: current == value)).disabled(current == value)
    }

    private func title(_ item: HeldItem) -> String {
        switch item.kind {
        case .part(let p):
            switch p.kind {
            case .shifted: return "same surfaces, shifted"
            case .uncertain: return "position not certain"
            case .changed: return "changed place"
            }
        case .area(let r):
            return r.kind == .possibleDuplicate ? "possible double geometry" : "differs from the earlier pass"
        }
    }

    private func advice(_ item: HeldItem) -> String {
        switch item.kind {
        case .part(let p):
            switch p.kind {
            case .shifted: return "Check “Corrected” in 3D, then align and merge."
            case .uncertain: return "No correction is certain. Keep it out and scan this area again, starting at a surface you already scanned."
            case .changed: return "Furniture that was moved, a person, or a small double. Add it only if it is a real element."
            }
        case .area:
            return "Usually the same beam or wall with a small offset: keep it out. Add it only if you checked on site that it is a separate element."
        }
    }

    /// When a part was recorded, from the start of its pass, followed by a separator.
    private func scanTime(_ item: HeldItem) -> String {
        guard case .part(let p) = item.kind, let start = p.start, let end = p.end else { return "" }
        func clock(_ seconds: Double) -> String { String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60) }
        return "\(clock(start))–\(clock(end)) · "
    }

    private func status(_ d: HeldAreaLedger.Decision?) -> String {
        switch d {
        case .alignAndAdd: return "aligned and merged"
        case .addToModel: return "added as recorded"
        case .keepOut: return "kept out"
        case nil: return "not decided"
        }
    }

    // MARK: Decisions

    private func decision(_ item: HeldItem) -> HeldAreaLedger.Decision? { ledger.decision(pass: item.pass, region: item.region) }

    private func load() async {
        guard content == nil else { return }
        let dir = dir
        do {
            let loaded = try await Task.detached { try HeldReview.load(dir) }.value
            ledger = loaded.ledger
            content = loaded
        } catch { self.error = error.localizedDescription }
    }

    private func decide(_ list: [HeldItem], _ d: HeldAreaLedger.Decision) {
        var next = ledger
        for item in list { next.decide(pass: item.pass, region: item.region, d) }
        apply(next)
    }

    private func undo(_ item: HeldItem) {
        var next = ledger
        guard next.undo(pass: item.pass, region: item.region) else { return }
        apply(next)
    }

    /// Rebuilds the model from the untouched original and saves the decisions.
    private func apply(_ next: HeldAreaLedger) {
        guard !saving else { return }
        saving = true
        error = nil
        let dir = dir
        let added = next.history.dropFirst(ledger.history.count).map { "\($0.pass):\($0.region):\($0.decision?.rawValue ?? "undo")" }
        Task { @MainActor in
            defer { saving = false }
            do {
                let points = try await Task.detached { try HeldReview.apply(next, in: dir) }.value
                ledger = next
                store.reload() // point counts and previews
                Diagnostics.log("held_decision", ["decisions": added, "points": points])
            } catch {
                self.error = "Decision not saved: \(error.localizedDescription). The original cloud is unchanged."
            }
        }
    }
}

/// Several point clouds in one 3D view. Layers can be shown, hidden and tinted without moving the camera.
private struct PassLayersView: UIViewRepresentable {
    struct Layer {
        let id: String
        let cloud: PointCloud
        let tint: UIColor
        let isVisible: Bool
    }

    let layers: [Layer]

    func makeUIView(context: Context) -> SCNView {
        let v = SCNView()
        v.backgroundColor = Theme.hex(0x0B0C11)
        v.allowsCameraControl = true
        v.defaultCameraController.interactionMode = .orbitTurntable
        let scene = SCNScene()
        for layer in layers where !layer.cloud.isEmpty {
            let node = PointCloudSceneView.node(for: layer.cloud)
            node.name = layer.id
            scene.rootNode.addChildNode(node)
        }
        v.scene = scene
        return v
    }

    func updateUIView(_ v: SCNView, context: Context) {
        for layer in layers {
            guard let node = v.scene?.rootNode.childNode(withName: layer.id, recursively: false) else { continue }
            node.isHidden = !layer.isVisible
            node.geometry?.firstMaterial?.multiply.contents = layer.tint
        }
    }
}
