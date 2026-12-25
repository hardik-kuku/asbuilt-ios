import SwiftUI
import AsBuiltCore

/// Full-screen 3D view of a saved scan: rotate, move, measure, elements, section cut, scan area and layers.
/// The scan files never change. Changed elements are saved beside the captured ones, only when the user taps Save.
struct ScanViewer: View {
    let dir: URL
    let kind: ScanKind
    let title: String
    var startTool: ViewerTool = .rotate
    @Environment(\.dismiss) private var dismiss
    @AppStorage("measurementUnits") private var units = "both"
    @AppStorage("viewerPhotoColour") private var photoColour = false
    @StateObject private var model = ViewerModel()
    @State private var error: String?
    /// Every point of the scan, loaded only when measuring.
    @State private var full: PointCloud?
    @State private var loadingFull = false
    @State private var picks: [PickResult] = []
    @State private var result: ScanDistance?
    @State private var busy = false
    @State private var note = ""
    @State private var surfaces = false
    @State private var picture: SharedImage?
    @State private var edits: ElementEdits?
    @State private var tapped: ElementEdits.Hit?
    @State private var editing = false
    @State private var confirmClose = false
    @State private var saveError: String?
    @State private var side = ScanArea.Side.left
    @State private var areaError: String?

    private var cloudURL: URL { dir.appendingPathComponent("fused.ply") }

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.data == nil {
                Group {
                    if let error { ContentUnavailableView("Unable to load scan", systemImage: "exclamationmark.triangle", description: Text(error)) }
                    else { ProgressView("Loading 3D scan") }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.scanBG)
            } else {
                ChoiceBar(label: "View direction", options: StandardView.allCases.map { (Optional($0), $0.rawValue) },
                          selection: Binding(get: { model.standard }, set: { if let v = $0 { model.go(to: v) } }))
                    .padding(.horizontal, 20).padding(.bottom, 10)
                ViewerCanvas(model: model, onTap: tap)
                    .overlay(alignment: .topTrailing) { zoomButtons }
                panel
                tools
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .task { await load() }
        .onChange(of: model.tool) { old, tool in
            if tool == .measure { loadFull() }
            if tool == .area { showSide(side) }
            // A box that was not saved is not kept.
            if old == .area { loadArea() }
        }
        // Every point is only needed for measuring, and can be read again.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            if model.tool != .measure, !loadingFull { full = nil }
        }
        .onChange(of: photoColour) { _, v in model.photoColour = v }
        .onChange(of: surfaces) { _, _ in clear() }
        .sheet(item: $picture) { ShareSheet(items: [$0.image]) }
        .sheet(isPresented: $editing) {
            if let tapped, edits != nil {
                ElementEditSheet(edits: Binding(get: { edits ?? ElementEdits([]) }, set: { edits = $0; show() }), id: tapped.id, end: tapped.end)
            }
        }
        .confirmationDialog("Save your changes?", isPresented: $confirmClose, titleVisibility: .visible) {
            Button("Save and close") { if save() { dismiss() } }
            Button("Discard changes", role: .destructive) { dismiss() }
            Button("Keep editing", role: .cancel) {}
        } message: { Text("You changed elements and did not save them.") }
    }

    private var header: some View {
        HStack {
            Button { if edits?.isChanged == true { confirmClose = true } else { dismiss() } } label: { Label("Scan", systemImage: "chevron.left").font(.body.weight(.medium)).frame(minHeight: 44) }
            Spacer()
            Button {
                guard let image = model.view?.snapshot() else { return }
                // The markers alone say nothing on a shared picture, so the measured value goes below it.
                let caption = model.tool == .measure ? result.map { "\(Fmt.measurement($0.value, units: units)), measured in the scan" } : nil
                picture = SharedImage(image: caption.map(image.captioned) ?? image)
            } label: { Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44) }
                .disabled(model.data == nil).accessibilityLabel("Share picture of this view")
        }
        .overlay { Text(title).font(.headline).lineLimit(1).padding(.horizontal, 90) }
        .foregroundStyle(Theme.ink)
        .padding(.leading, 14).padding(.trailing, 8)
    }

    private var zoomButtons: some View {
        VStack(spacing: 8) {
            Button { model.zoom(1.35, animated: true) } label: { Image(systemName: "plus").frame(width: 18) }.accessibilityLabel("Zoom in")
            Button { model.zoom(1 / 1.35, animated: true) } label: { Image(systemName: "minus").frame(width: 18) }.accessibilityLabel("Zoom out")
            Button { model.reset() } label: { Image(systemName: "viewfinder").frame(width: 18) }.accessibilityLabel("Show the whole scan")
        }
        .buttonStyle(.secondaryCompact)
        .padding(12)
    }

    private var tools: some View {
        HStack(spacing: 0) {
            ForEach(ViewerTool.allCases) { tool in
                Button { model.tool = tool } label: { ToolLabel(icon: tool.icon, title: tool.title, selected: model.tool == tool) }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(model.tool == tool ? .isSelected : [])
            }
        }
        .padding(.top, 6)
        .overlay(alignment: .top) { Theme.line.frame(height: 1) }
    }

    // MARK: Tool panel

    private var panel: some View {
        Group {
            switch model.tool {
            case .rotate:
                HStack {
                    Button { model.rotate(dx: -Double.pi / 12, dy: 0, animated: true) } label: { Image(systemName: "arrow.uturn.left") }
                        .buttonStyle(.secondaryCompact).accessibilityLabel("Turn left 15 degrees")
                    Spacer()
                    hint("Drag to rotate", "Or turn 15° with the arrows")
                    Spacer()
                    Button { model.rotate(dx: Double.pi / 12, dy: 0, animated: true) } label: { Image(systemName: "arrow.uturn.right") }
                        .buttonStyle(.secondaryCompact).accessibilityLabel("Turn right 15 degrees")
                }
            case .move: hint("Drag to move", "Pinch to zoom. Two fingers move in every tool.")
            case .measure: measurePanel
            case .elements: elementsPanel
            case .section: sectionPanel
            case .area: areaPanel
            case .layers: layersPanel
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 118)
        .overlay(alignment: .top) { Theme.line.frame(height: 1) }
    }

    private func hint(_ a: String, _ b: String) -> some View {
        VStack(spacing: 2) {
            Text(a).font(.headline).foregroundStyle(Theme.ink)
            Text(b).font(.footnote).foregroundStyle(Theme.sub)
        }
        .multilineTextAlignment(.center)
    }

    @ViewBuilder private var measurePanel: some View {
        if loadingFull { ProgressView("Loading every point for measuring") }
        else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        if let r = result {
                            Text(Fmt.measurement(r.value, units: units)).font(.title3.bold().monospacedDigit()).tracking(-0.5).foregroundStyle(Theme.ink)
                            Text(r.method.plain + (r.angleDeg.map { String(format: " · %.1f°", $0) } ?? "")).font(.footnote).foregroundStyle(Theme.sub)
                        } else {
                            Text(picks.isEmpty ? "Tap the first point" : "Tap the second point").font(.headline).foregroundStyle(Theme.ink)
                            Text(note.isEmpty ? "Drag still rotates the scan" : note).font(.footnote).foregroundStyle(note.isEmpty ? Theme.sub : Theme.warnText)
                        }
                    }
                    Spacer()
                    if busy { ProgressView() }
                    else if !picks.isEmpty { Button("Clear") { clear() }.buttonStyle(.secondaryCompact) }
                }
                ChoiceBar(label: "Measuring method", options: [(false, "Point to point"), (true, "Surface to surface")], selection: $surfaces)
            }
        }
    }

    @ViewBuilder private var elementsPanel: some View {
        if let edits {
            VStack(alignment: .leading, spacing: 10) {
                if edits.isFallback {
                    Notice("Your corrected elements could not be read. You see the ones from the scan. The damaged file is kept if you save.")
                }
                if let e = edits[tapped?.id], let id = e.id {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.name).font(.headline).foregroundStyle(Theme.ink).lineLimit(1)
                            Text(sizeText(e)).font(.footnote.monospacedDigit()).foregroundStyle(Theme.sub)
                            if ElementEdits.isUnchecked(e) {
                                Text("Found by the app. Not checked by a person yet.").font(.footnote).foregroundStyle(Theme.warnText)
                            }
                        }
                        Spacer()
                        if ElementEdits.isUnchecked(e) { Button("Correct") { change { $0.confirm(id) } }.buttonStyle(.secondaryCompact).accessibilityLabel("This element is correct") }
                    }
                    HStack(spacing: 8) {
                        Button("Edit", systemImage: "pencil") { editing = true }.buttonStyle(.secondaryAction)
                        Button("Delete", systemImage: "trash") { change { $0.delete(id) } }.buttonStyle(.secondaryAction)
                    }
                } else {
                    hint(edits.elements.isEmpty ? "No elements in this scan" : "Tap an element",
                         edits.elements.isEmpty ? "Add them under Elements on the scan page." : "Tap the same place again for the one behind it.")
                        .frame(maxWidth: .infinity)
                }
                if edits.canUndo || edits.isChanged {
                    HStack(spacing: 8) {
                        Button("Undo", systemImage: "arrow.uturn.backward") { change { $0.undo() } }.buttonStyle(.secondaryAction).disabled(!edits.canUndo)
                        Button("Save elements") { save() }.buttonStyle(.primaryAction).disabled(!edits.isChanged)
                    }
                }
                if let saveError { Text(saveError).font(.footnote).foregroundStyle(Theme.redText) }
            }
        } else {
            hint("No elements in this scan", "Room scans draw walls, doors and windows. You can add elements on the scan page.").frame(maxWidth: .infinity)
        }
    }

    private func sizeText(_ e: BoxElement) -> String {
        ([ElementType.of(e).title] + ElementSize.fields(for: e).map { "\($0.title) \(Fmt.measurement(e[$0.field], units: units == "imperial" ? "imperial" : "metric"))" })
            .joined(separator: " · ") + (e.kind == .wall && e.isThicknessAssumed ? " (assumed)" : "")
    }

    private func change(_ body: (inout ElementEdits) -> Void) {
        guard var e = edits else { return }
        body(&e)
        edits = e
        saveError = nil
        show()
    }

    private func show() {
        if edits?[tapped?.id] == nil { tapped = nil }
        model.setElements(edits?.elements ?? [], selected: tapped?.id)
    }

    @discardableResult private func save() -> Bool {
        do { try edits?.save(to: dir); saveError = nil; return true }
        catch { saveError = "The elements were not saved: \(error.localizedDescription)"; return false }
    }

    @ViewBuilder private var sectionPanel: some View {
        if let l = model.data?.layers {
            let lo = l.floorY + 0.05, hi = max(l.topY + 0.05, lo + 0.05)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Cut height").font(.headline)
                    Spacer()
                    Text(model.cutY.map { "\(Fmt.measurement($0 - l.floorY, units: units)) above \(l.floorFound ? "floor" : "lowest point")" } ?? "No cut")
                        .font(.subheadline.weight(.medium).monospacedDigit())
                }
                .foregroundStyle(Theme.ink)
                Slider(value: Binding(get: { model.cutY ?? hi }, set: { model.cutY = $0 >= hi - 0.005 ? nil : $0 }), in: lo...hi)
                    .tint(Theme.red).accessibilityLabel("Cut height")
                Text("Hides everything above the cut. The scan file does not change.").font(.footnote).foregroundStyle(Theme.sub)
            }
        }
    }

    // MARK: Area

    @ViewBuilder private var areaPanel: some View {
        if let area = model.area {
            let saved = area.region == model.region && areaError == nil
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(area.isWhole ? "Whole scan" : "Scan area").font(.headline)
                    Spacer()
                    Text(area.size.map { Fmt.measurement($0, units: units == "imperial" ? "imperial" : "metric") }.joined(separator: " × "))
                        .font(.footnote.weight(.medium).monospacedDigit())
                }
                .foregroundStyle(Theme.ink)
                ChoiceBar(label: "Side of the box", options: ScanArea.Side.allCases.map { ($0, $0.rawValue) },
                          selection: Binding(get: { side }, set: { side = $0; showSide($0) }))
                if let range = area.range(side) {
                    Slider(value: Binding(get: { min(range.upperBound, max(range.lowerBound, area[side])) }, set: { v in
                        var a = area
                        a.move(side, to: v)
                        model.setArea(a, moving: side)
                    }), in: range)
                    .tint(Theme.red).accessibilityLabel("\(side.rawValue) side")
                }
                HStack(spacing: 8) {
                    Button("Whole scan") {
                        var a = area
                        a.reset()
                        model.setArea(a, moving: side)
                    }
                    .buttonStyle(.secondaryAction).disabled(area.isWhole)
                    Button(saved ? "In use" : "Use this area") { saveArea(area) }.buttonStyle(.primaryAction).disabled(saved)
                }
                Text(areaError ?? "Move the sides to leave out what does not belong to the job, for example the next building. The scan itself stays complete."
                     + (ScanArea.limitsFiles ? "" : " Files that you export still contain everything."))
                    .font(.footnote).foregroundStyle(areaError == nil ? Theme.sub : Theme.redText)
            }
        } else { hint("No area can be set", "The scan has too few points.") }
    }

    /// Looks at the box from where the side moves left and right, or up and down.
    private func showSide(_ s: ScanArea.Side) {
        model.setArea(model.area, moving: s)
        model.go(to: s.axis == 2 ? .front : .top)
    }

    private func loadArea() {
        guard let d = model.data else { return }
        areaError = nil
        // A damaged area must not hide the scan here: this is where it is set again.
        let isDamaged = ScanArea.isUnreadable(in: dir)
        let region = isDamaged ? nil : ScanArea.region(in: dir)
        if isDamaged { areaError = "The saved area cannot be read. Set it again, or choose Whole scan and then Use this area." }
        if model.area == nil {
            let p = d.cloud.positions
            model.setArea(ScanArea(angle: -d.layers.yaw, points: (0..<d.cloud.count).lazy.map { Vec3(Double(p[3 * $0]), Double(p[3 * $0 + 1]), Double(p[3 * $0 + 2])).zUp }))
        }
        if var box = model.area {
            box.reset()
            if let region, !box.take(region) { areaError = "This scan has an area of another shape. A new box replaces it." }
            model.setArea(box)
        }
        model.use(region)
    }

    private func saveArea(_ a: ScanArea) {
        do {
            try a.save(to: dir)
            areaError = nil
            model.use(a.region)
        } catch { areaError = "The area was not saved: \(error.localizedDescription)" }
    }

    private var layersPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            if kind != .object {
                HStack(spacing: 8) {
                    layerButton("Walls", .upright)
                    layerButton("Ceiling", .ceiling).disabled(model.data?.layers.ceilingY == nil)
                    layerButton("Floor", .floor)
                    layerButton("Other", .other)
                }
            }
            ChoiceBar(label: "Point colour", options: [(true, "Photo colour"), (false, "Plain")], selection: $photoColour)
            if kind != .object {
                Text("\(model.hidden.contains(.ceiling) ? "Ceiling is hidden to show the inside. " : "")Sorted by position. Walls include columns; Other includes beams, services and furniture.")
                    .font(.footnote).foregroundStyle(Theme.sub)
            }
        }
    }

    private func layerButton(_ name: String, _ layer: CloudLayers.Layer) -> some View {
        let on = !model.hidden.contains(layer)
        return Button { if on { model.hidden.insert(layer) } else { model.hidden.remove(layer) } } label: { Text(name).lineLimit(1).minimumScaleFactor(0.8) }
            .buttonStyle(SecondaryButtonStyle(selected: on))
            .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: Data

    private func load() async {
        guard model.data == nil else { return }
        let url = cloudURL
        do {
            let d = try await Task.detached { () -> ViewerCloud in
                let c = try PLY.readPointCloud(Data(contentsOf: url, options: .mappedIfSafe), maxPoints: 400_000)
                guard let d = ViewerCloud(c) else { throw ExportError(message: "The scan has too few points to show") }
                return d
            }.value
            model.photoColour = photoColour
            model.show(d)
            loadArea()
            edits = ElementEdits.load(dir)
            show()
            model.tool = startTool
            // The view gets its size after the first layout; fit again then.
            try? await Task.sleep(for: .milliseconds(80))
            model.go(to: .threeD, animated: false)
        } catch { self.error = error.localizedDescription }
    }

    private func loadFull() {
        guard full == nil, !loadingFull else { return }
        loadingFull = true
        let url = cloudURL
        Task { @MainActor in
            defer { loadingFull = false }
            do { full = try await Task.detached { try PLY.readPointCloud(Data(contentsOf: url, options: .mappedIfSafe)) }.value }
            catch { note = error.localizedDescription }
        }
    }

    private func clear() { picks = []; result = nil; note = ""; model.setMarkers([]) }

    private func tap(origin: Vec3, direction: Vec3) {
        if model.tool == .elements {
            // Elements are in project coordinates (Z up), the 3D view has Y up.
            let hits = edits?.hits(origin: origin.zUp, direction: direction.zUp, pad: model.touchSize, top: model.cutY) ?? []
            tapped = ElementEdits.next(hits, after: tapped?.id)
            show()
            return
        }
        guard model.tool == .measure, let cloud = full, let layers = model.data?.layers, !busy, picks.count < 2 else { return }
        busy = true
        note = ""
        let radius = kind.patchRadius, first = picks.first, planes = surfaces, hidden = model.hidden, cutY = model.cutY, region = model.region
        Task { @MainActor in
            let out = await Task.detached { () -> (PickResult, ScanDistance?)? in
                guard let hit = PointPicker.pick(in: cloud, origin: origin, direction: direction,
                                                 isVisible: { x, y, z in
                                                     layers.isVisible(x: x, y: y, z: z, hidden: hidden, cutY: cutY)
                                                         && region?.contains(Vec3(Double(x), Double(y), Double(z)).zUp) ?? true
                                                 }) else { return nil }
                let pick = Measurer.pick(at: hit, in: cloud, radius: radius)
                return (pick, first.map { Measurer.distance($0, pick, allowPlanes: planes) })
            }.value
            busy = false
            // The method may have been changed while the points were being read.
            guard planes == surfaces, picks.count == (first == nil ? 0 : 1) else { return }
            guard let out else { note = "No surface there. Tap on points."; return }
            picks.append(out.0)
            result = out.1
            model.setMarkers(picks.map(\.point))
        }
    }
}

struct SharedImage: Identifiable {
    let id = UUID()
    let image: UIImage
}

private extension UIImage {
    /// The same picture with one line of text in a white strip below it.
    func captioned(_ text: String) -> UIImage {
        let strip = max(36, size.width * 0.09)
        let font = UIFont.systemFont(ofSize: strip * 0.42, weight: .semibold)
        return UIGraphicsImageRenderer(size: CGSize(width: size.width, height: size.height + strip)).image { context in
            draw(at: .zero)
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: size.height, width: size.width, height: strip))
            (text as NSString).draw(at: CGPoint(x: strip * 0.35, y: size.height + (strip - font.lineHeight) / 2),
                                    withAttributes: [.font: font, .foregroundColor: UIColor.black])
        }
    }
}
