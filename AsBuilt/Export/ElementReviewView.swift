import SwiftUI
import AsBuiltCore

/// Editable BIM interpretation. Original capture files remain available for comparison.
struct ElementReviewView: View {
    private struct Draft: Identifiable, Equatable {
        let id = UUID()
        var element: BoxElement
    }
    let dir: URL
    @AppStorage("measurementUnits") private var units = "both"
    @State private var drafts: [Draft] = []
    @State private var selected: UUID?
    private var elements: [BoxElement] { drafts.map(\.element) }
    @State private var saved = false
    /// The layout as last loaded or saved; edits differ from it until saved.
    @State private var original: [BoxElement] = []
    @State private var loaded = false
    @State private var confirmLeave = false
    @Environment(\.dismiss) private var dismiss
    private var dirty: Bool { elements != original }
    @State private var error: String?
    /// What the LiDAR saw, for room scans that recorded it.
    @State private var surface: ScannedSurface?
    /// What it shows at each wall, and the layout this belongs to.
    @State private var findings: [UUID: WallFinding] = [:]
    @State private var compared: [BoxElement] = []

    var body: some View {
        List {
            Section {
                if elements.isEmpty {
                    Text("Add geometry using measured dimensions and project coordinates.").foregroundStyle(Theme.sub).premiumRow(separator: .hidden)
                } else {
                    plan.frame(height: 240).premiumRow(separator: .hidden)
                }
                Text("Select a footprint to review or correct it. The edited layout is used for CAD and BIM export; the captured mesh remains as evidence.")
                    .font(.footnote).foregroundStyle(Theme.sub).premiumRow(separator: .hidden)
                let open = drafts.filter { WallReview.needsLook($0.element, findings[$0.id]) }.count
                if open > 0 {
                    Notice("Walls that do not clearly match the LiDAR scan: \(open). Select one to see why.").premiumRow(separator: .hidden)
                }
            }
            Section {
                ForEach(drafts) { draft in
                    Button { selected = draft.id } label: {
                        HStack {
                            RowLabel(icon: draft.element.kind == .wall ? "square.split.bottomrightquarter" : "cube", title: draft.element.name,
                                     detail: detail(draft))
                            Spacer()
                            if selected == draft.id { Rectangle().fill(Theme.red).frame(width: 10, height: 10) }
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(selected == draft.id ? .isSelected : []).premiumRow()
                }
                .onDelete { indices in
                    let removed = Set(indices.compactMap { drafts.indices.contains($0) ? drafts[$0].id : nil })
                    drafts.removeAll { removed.contains($0.id) }
                    if let selected, removed.contains(selected) { self.selected = nil }
                    saved = false
                }
                Button("Add element", systemImage: "plus") {
                    let draft = Draft(element: BoxElement(kind: .beam, name: "New element", center: .zero, xAxis: Vec3(1, 0, 0),
                                                        length: 0, height: 0, thickness: 0, confidence: "Manual entry"))
                    drafts.append(draft)
                    selected = draft.id
                    saved = false
                }
                .buttonStyle(.secondaryAction).premiumRow(separator: .hidden)
            } header: { SectionTitle("All elements", detail: "\(drafts.count)") }
            if let selected, let draft = drafts.first(where: { $0.id == selected }) {
                let element = Binding<BoxElement>(get: { drafts.first(where: { $0.id == selected })?.element ?? draft.element },
                                                  set: { value in
                    if let index = drafts.firstIndex(where: { $0.id == selected }) {
                        drafts[index].element = Self.typed(value, over: drafts[index].element)
                    }
                })
                if let finding = findings[selected] { comparison(finding, draft) }
                Section {
                    Group {
                    TextField("Name", text: element.name)
                    Picker("Category", selection: element.kind) {
                        ForEach(BoxElement.Kind.allCases, id: \.self) { kind in
                            Text(Self.title(kind)).tag(kind)
                        }
                    }
                    dimension("Length", element.length)
                    dimension("Height / depth", element.height)
                    dimension("Width / thickness", Binding(get: { element.wrappedValue.thickness }, set: { value in
                        // The scanned face stays in place; the wall grows on the side that was not seen.
                        element.wrappedValue = PlanTools.withThickness(value, element.wrappedValue, among: elements)
                    }))
                    dimension("Center X", element.center.x)
                    dimension("Center Y", element.center.y)
                    dimension("Center elevation", element.center.z)
                    HStack {
                        Text("Rotation (degrees)")
                        Spacer()
                        TextField("Angle", value: Binding(get: {
                            atan2(element.wrappedValue.xAxis.y, element.wrappedValue.xAxis.x) * 180 / Double.pi
                        }, set: { degrees in
                            guard degrees.isFinite else { return }
                            let radians = degrees * Double.pi / 180
                            element.wrappedValue.xAxis = Vec3(cos(radians), sin(radians), 0)
                        }), format: .number.precision(.fractionLength(1)))
                        .keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing)
                    }
                    if let confidence = draft.element.confidence {
                        Text(confidence).font(.footnote).foregroundStyle(Theme.sub)
                    }
                    if draft.element.kind == .wall, draft.element.thickness > 0.005,
                       draft.element.confidence?.contains(PlanTools.assumedThicknessNote) == true {
                        Button("Confirm independently measured thickness") {
                            var measured = element.wrappedValue
                            let kept = (measured.confidence ?? "").components(separatedBy: "; ").filter { !$0.contains(PlanTools.assumedThicknessNote) }
                            measured.confidence = (kept + ["Wall thickness independently measured by operator"]).joined(separator: "; ")
                            element.wrappedValue = measured
                        }.buttonStyle(.secondaryAction)
                    }
                    }
                    .premiumRow()
                } header: { SectionTitle("Edit \(draft.element.name)") }
            }
            Section {
                Button(dirty ? "Save corrected layout" : saved ? "Saved" : "No changes") { save() }
                    .buttonStyle(.primaryAction).disabled(!dirty).premiumRow(separator: .hidden)
                if let error { Text(error).font(.footnote).foregroundStyle(Theme.redText).premiumRow(separator: .hidden) }
            }
        }
        .premiumList()
        .navigationTitle("Elements")
        .onAppear {
            guard !loaded else { return }
            loaded = true
            let stored = BoxElement.layout(in: dir) ?? []
            drafts = stored.map { Draft(element: $0) }
            original = stored
        }
        .navigationBarBackButtonHidden(dirty)
        .toolbar {
            if dirty {
                ToolbarItem(placement: .topBarLeading) {
                    Button { confirmLeave = true } label: { Label("Back", systemImage: "chevron.left") }
                }
            }
        }
        .confirmationDialog("Save your changes?", isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("Save and go back") { save(); if !dirty { dismiss() } }
            Button("Discard changes", role: .destructive) { dismiss() }
            Button("Keep editing", role: .cancel) {}
        } message: { Text("Element edits have not been saved.") }
        .onChange(of: elements) { _, _ in saved = false }
        .task(id: elements) { await compare() }
    }

    private func detail(_ draft: Draft) -> String {
        let e = draft.element
        var parts = [Fmt.measurement(e.length, units: units), Self.title(e.kind)]
        if e.kind == .wall, e.isThicknessAssumed { parts.append("thickness assumed") }
        if let f = findings[draft.id] { parts.append(WallReview.status(e, f)) }
        return parts.joined(separator: " · ")
    }

    // MARK: Comparison with the LiDAR surface

    @MainActor private func compare() async {
        try? await Task.sleep(nanoseconds: 400_000_000) // a pause in typing
        let layout = elements, ids = drafts.map(\.id), known = surface, folder = dir
        guard !Task.isCancelled, layout.contains(where: { $0.kind == .wall }) else { return }
        let result = await Task.detached(priority: .userInitiated) { () -> (surface: ScannedSurface, findings: [WallFinding?])? in
            guard let s = known ?? WallReview.surface(in: folder) else { return nil }
            return (surface: s, findings: WallCheck.findings(layout, surface: s))
        }.value
        guard let result, !Task.isCancelled else { return }
        var found: [UUID: WallFinding] = [:]
        for (id, finding) in zip(ids, result.findings) { found[id] = finding }
        surface = result.surface
        findings = found
        compared = layout
    }

    /// What the LiDAR saw at this wall, and what the user can do about it. Nothing changes without a tap.
    @ViewBuilder private func comparison(_ f: WallFinding, _ draft: Draft) -> some View {
        let open = WallReview.needsLook(draft.element, f), upToDate = compared == elements
        Section {
            Group {
                Text(WallReview.text(f, units: units)).font(.footnote).foregroundStyle(open ? Theme.warnText : Theme.sub)
                if let length = f.scannedLength { scanned("Length between the scanned walls", length) }
                if let height = f.scannedHeight { scanned("Scanned height", height) }
                if f.offset != nil, f.distance > WallCheck.tolerance {
                    Button("Move wall to the scanned position") { move(draft, to: f) }
                        .buttonStyle(.secondaryAction).disabled(!upToDate)
                }
                if let height = f.scannedHeight, abs(height - draft.element.height) > WallCheck.tolerance, !f.endsBelowCeiling {
                    Button("Use the scanned height") { replace(draft, with: WallCheck.withScannedHeight(draft.element, f)) }
                        .buttonStyle(.secondaryAction).disabled(!upToDate)
                }
                if open {
                    Button("I checked this wall on site") {
                        var e = draft.element
                        e.confidence = [e.confidence, WallReview.checkedNote].compactMap { $0 }.joined(separator: "; ")
                        replace(draft, with: e)
                    }.buttonStyle(.secondaryAction)
                }
            }
            .premiumRow()
        } header: { SectionTitle("LiDAR scan of \(draft.element.name)") }
    }

    private func scanned(_ title: String, _ metres: Double) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(Fmt.measurement(metres, units: units)).foregroundStyle(Theme.sub).multilineTextAlignment(.trailing)
        }
    }

    private func replace(_ draft: Draft, with e: BoxElement) {
        if let i = drafts.firstIndex(where: { $0.id == draft.id }) { drafts[i].element = e }
    }

    private func move(_ draft: Draft, to f: WallFinding) {
        guard let i = drafts.firstIndex(where: { $0.id == draft.id }) else { return }
        let before = elements, after = WallCheck.moved(before, wall: i, to: f)
        guard after != before, after.count == drafts.count else {
            error = "This wall cannot be moved without breaking a corner. Correct it by hand."
            return
        }
        for k in drafts.indices { drafts[k].element = after[k] }
        error = nil
    }

    /// Notes on an element that its size or place was typed in, so that reports and BIM files say so.
    private static func typed(_ new: BoxElement, over old: BoxElement) -> BoxElement {
        let note = "Edited by operator", notes = new.confidence ?? ""
        let change = max((new.center - old.center).length, (new.xAxis - old.xAxis).length,
                         max(abs(new.length - old.length), abs(new.height - old.height), abs(new.thickness - old.thickness)))
        // The fields themselves round to 1 mm and 0.1 degrees.
        guard change > 0.001, !notes.contains(note), !notes.contains("Manual entry") else { return new }
        var out = new
        out.confidence = [new.confidence, note].compactMap { $0 }.joined(separator: "; ")
        return out
    }

    private static func title(_ kind: BoxElement.Kind) -> String {
        switch kind {
        case .cableTray: return "Cable tray"
        case .fireProtection: return "Fire protection"
        default: return kind.rawValue.capitalized
        }
    }

    private func dimension(_ title: String, _ metres: Binding<Double>) -> some View {
        let imperial = units == "imperial"
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Text(imperial ? "in" : "m").font(.footnote).foregroundStyle(Theme.sub)
                Spacer()
                TextField(title, value: Binding(get: { imperial ? metres.wrappedValue / 0.0254 : metres.wrappedValue },
                                                set: { metres.wrappedValue = imperial ? $0 * 0.0254 : $0 }),
                          format: .number.precision(.fractionLength(3)))
                    .keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing)
            }
            if units == "both" { Text(Fmt.measurement(metres.wrappedValue, units: units)).font(.footnote).foregroundStyle(Theme.sub) }
        }
    }

    private var plan: some View {
        GeometryReader { geometry in
            let points = elements.flatMap { [$0.planStart + $0.planNormal * ($0.thickness / 2), $0.planEnd - $0.planNormal * ($0.thickness / 2), $0.planStart - $0.planNormal * ($0.thickness / 2), $0.planEnd + $0.planNormal * ($0.thickness / 2)] }
            let minX = points.map(\.x).min() ?? 0, maxX = points.map(\.x).max() ?? 1
            let minY = points.map(\.y).min() ?? 0, maxY = points.map(\.y).max() ?? 1
            let scale = min(max(1, geometry.size.width - 56) / max(0.25, maxX - minX), max(1, geometry.size.height - 56) / max(0.25, maxY - minY))
            let screen: (Vec3) -> CGPoint = { p in CGPoint(x: geometry.size.width / 2 + (p.x - (minX + maxX) / 2) * scale, y: geometry.size.height / 2 - (p.y - (minY + maxY) / 2) * scale) }
            Canvas { context, _ in
                for draft in drafts {
                    let e = draft.element, offset = e.planNormal * (max(e.thickness, 0.01) / 2)
                    var path = Path()
                    path.move(to: screen(e.planStart + offset))
                    for p in [e.planEnd + offset, e.planEnd - offset, e.planStart - offset] { path.addLine(to: screen(p)) }
                    path.closeSubpath()
                    let finding = findings[draft.id]
                    let color: Color = selected == draft.id ? Theme.red : WallReview.needsLook(e, finding) ? Theme.warnText : e.kind == .wall ? Theme.ink : Theme.dots
                    context.fill(path, with: .color(color.opacity(0.15)))
                    context.stroke(path, with: .color(color), lineWidth: selected == draft.id ? 3 : 1.5)
                    for part in finding?.unseen ?? [] { // broken line: hidden from the scanner
                        var gap = Path()
                        gap.move(to: screen(e.planStart + e.xAxis * part.lowerBound))
                        gap.addLine(to: screen(e.planStart + e.xAxis * part.upperBound))
                        context.stroke(gap, with: .color(Theme.scanBG), style: StrokeStyle(lineWidth: max(e.thickness, 0.01) * scale + 4, dash: [4, 4]))
                    }
                    if e.kind == .wall || selected == draft.id {
                        // Along the element, on the outside of the plan.
                        let p = screen(e.center), a = screen(e.planStart), b = screen(e.planEnd)
                        var angle = atan2(b.y - a.y, b.x - a.x)
                        if angle > .pi / 2 + 0.01 { angle -= .pi } else if angle <= -.pi / 2 + 0.01 { angle += .pi }
                        let outward = (p.x - geometry.size.width / 2) * sin(angle) - (p.y - geometry.size.height / 2) * cos(angle)
                        let gap = max(e.thickness, 0.01) * scale / 2 + 9
                        var label = context
                        label.translateBy(x: p.x, y: p.y)
                        label.rotate(by: .radians(angle))
                        label.draw(Text(Fmt.measurement(e.length, units: units == "imperial" ? "imperial" : "metric")).font(.system(size: 11, weight: .medium)).foregroundStyle(color),
                                   at: CGPoint(x: 0, y: e.kind == .wall && outward < 0 ? gap : -gap))
                    }
                }
            }
            .onTapGesture { location in
                let nearest = drafts.min(by: { a, b in
                    let p = screen(a.element.center), q = screen(b.element.center)
                    return hypot(p.x - location.x, p.y - location.y) < hypot(q.x - location.x, q.y - location.y)
                })
                selected = nearest?.id
            }
        }
        .background(Theme.scanBG, in: RoundedRectangle(cornerRadius: Theme.radius))
        .accessibilityLabel("Plan preview. Select an element from the list to edit its dimensions.")
    }

    private func save() {
        guard !elements.isEmpty, elements.allSatisfy({
            $0.length.isFinite && $0.height.isFinite && $0.thickness.isFinite && $0.length > 0 && $0.height > 0
                && $0.thickness >= 0 && $0.center.x.isFinite && $0.center.y.isFinite && $0.center.z.isFinite
        }) else { error = "Enter valid measured coordinates and positive length and height for every element."; return }
        do {
            try JSONIO.write(elements, to: dir.appendingPathComponent("elements-edited.json"))
            saved = true
            original = elements
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
