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
    /// Earlier states of the list, for Undo.
    @State private var history: [[Draft]] = []
    @State private var lastChange = Date.distantPast
    @State private var confirmReset = false
    /// What the LiDAR saw, for room scans that recorded it.
    @State private var surface: ScannedSurface?
    /// What it shows at each wall, and the layout this belongs to.
    @State private var findings: [UUID: WallFinding] = [:]
    @State private var compared: [BoxElement] = []

    // The page is in small parts on purpose: Xcode could not type-check it as one expression in time.
    var body: some View {
        page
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
            .confirmationDialog("Go back to what the scan found?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Start over", role: .destructive) { startOver() }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Your corrections on this screen are replaced by the original elements. Undo brings them back until you leave. Nothing changes in the files until you save.") }
            .onChange(of: elements) { _, _ in saved = false }
            .task(id: elements) { await compare() }
    }

    private var page: some View {
        List {
            introSection
            listSection
            if let selected, let draft = drafts.first(where: { $0.id == selected }) {
                let element = binding(for: draft)
                if let finding = findings[selected] { comparison(finding, draft) }
                editSection(draft, element)
                detailsSection(draft, element)
            }
            saveSection
        }
        .premiumList()
        .navigationTitle("Elements")
        .onAppear { load() }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        keepUnreadableEdits()
        let stored = BoxElement.withIDs(BoxElement.layout(in: dir) ?? []).map { $0.asRiser }
        drafts = stored.map { Draft(element: $0) }
        original = stored
    }

    private var introSection: some View {
        Section {
            if elements.isEmpty {
                Text("Add geometry using measured dimensions and project coordinates.").foregroundStyle(Theme.sub).premiumRow(separator: .hidden)
            } else {
                plan.frame(height: 240).premiumRow(separator: .hidden)
            }
            Text("Tap an element to check or correct it. Your corrections go into the CAD, BIM and report files. The scan itself never changes.")
                .font(.footnote).foregroundStyle(Theme.sub).premiumRow(separator: .hidden)
            let open = drafts.filter { WallReview.needsLook($0.element, findings[$0.id]) }.count
            if open > 0 {
                Notice("Walls that do not clearly match the LiDAR scan: \(open). Select one to see why.").premiumRow(separator: .hidden)
            }
        }
    }

    private var listSection: some View {
        Section {
            ForEach(drafts) { draft in row(draft) }
                .onDelete { indices in delete(indices) }
            HStack {
                Button("Undo", systemImage: "arrow.uturn.backward") { undo() }.buttonStyle(.secondaryAction).disabled(history.isEmpty)
                if hasAutomaticLayout {
                    Button("Start over", systemImage: "arrow.counterclockwise") { confirmReset = true }.buttonStyle(.secondaryAction)
                }
            }
            .premiumRow(separator: .hidden)
            Button("Add element", systemImage: "plus") { add() }
                .buttonStyle(.secondaryAction).premiumRow(separator: .hidden)
        } header: { SectionTitle("All elements", detail: "\(drafts.count)") }
    }

    private func row(_ draft: Draft) -> some View {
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

    private func delete(_ indices: IndexSet) {
        remember()
        let removed = Set(indices.compactMap { drafts.indices.contains($0) ? drafts[$0].id : nil })
        drafts.removeAll { removed.contains($0.id) }
        if let selected, removed.contains(selected) { self.selected = nil }
        saved = false
    }

    private func add() {
        remember()
        let draft = Draft(element: BoxElement(kind: .beam, name: "New element", center: newPlace, xAxis: Vec3(1, 0, 0),
                                            length: 0, height: 0, thickness: 0, confidence: "Manual entry", id: UUID(), origin: .manual))
        drafts.append(draft)
        selected = draft.id
        saved = false
    }

    private func binding(for draft: Draft) -> Binding<BoxElement> {
        let id = draft.id
        return Binding<BoxElement>(get: { drafts.first(where: { $0.id == id })?.element ?? draft.element }, set: { value in
            if let index = drafts.firstIndex(where: { $0.id == id }) {
                remember(typing: true)
                drafts[index].element = Self.typed(value, over: drafts[index].element)
            }
        })
    }

    private func editSection(_ draft: Draft, _ element: Binding<BoxElement>) -> some View {
        Section {
            Group {
                nameFields(element)
                roundField(draft, element)
                sizeFields(draft, element)
                riseField(draft, element)
                placeFields(element)
                rotationField(element)
                noteFields(draft, element)
            }
            .premiumRow()
        } header: { SectionTitle("Edit \(draft.element.name)") }
    }

    @ViewBuilder private func nameFields(_ element: Binding<BoxElement>) -> some View {
        TextField("Name", text: element.name)
        Picker("Type", selection: Binding(get: { ElementType.of(element.wrappedValue).key }, set: { key in
            if let type = ElementType.all.first(where: { $0.key == key }) { element.wrappedValue = element.wrappedValue.changed(to: type) }
        })) {
            ForEach(ElementType.Discipline.allCases, id: \.self) { group in
                Section(group.title) {
                    ForEach(ElementType.all.filter { $0.discipline == group }) { Text($0.title).tag($0.key) }
                }
            }
        }
    }

    @ViewBuilder private func roundField(_ draft: Draft, _ element: Binding<BoxElement>) -> some View {
        if draft.element.kind == .column || draft.element.kind.isRun {
            Toggle("Round", isOn: Binding(get: { element.wrappedValue.isRound }, set: { round in
                var e = element.wrappedValue
                e.section = round ? .round : .rectangular
                if round { e[.diameter] = e.thickness > 0 ? e.thickness : max(e.length, e.height) }
                element.wrappedValue = e
            }))
            .toggleStyle(SquareToggleStyle())
        }
    }

    @ViewBuilder private func sizeFields(_ draft: Draft, _ element: Binding<BoxElement>) -> some View {
        ForEach(ElementSize.fields(for: draft.element), id: \.field) { size in
            dimension(size.title, Binding(get: { element.wrappedValue[size.field] }, set: { value in
                element.wrappedValue = resized(element.wrappedValue, size.field, to: value)
            }))
        }
    }

    @ViewBuilder private func riseField(_ draft: Draft, _ element: Binding<BoxElement>) -> some View {
        if draft.element.kind.isRun {
            HStack {
                Text("Rise (degrees, 90 = straight up)")
                Spacer()
                TextField("Rise", value: Binding(get: { element.wrappedValue.pitch ?? 0 }, set: { v in
                    if v.isFinite, abs(v) <= 90 { element.wrappedValue.pitch = v == 0 ? nil : v }
                }), format: .number.precision(.fractionLength(0...2)))
                .keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing)
            }
        }
    }

    @ViewBuilder private func placeFields(_ element: Binding<BoxElement>) -> some View {
        dimension("Center X", element.center.x)
        dimension("Center Y", element.center.y)
        dimension(floor == nil ? "Bottom (0 = phone height at the start)" : "Bottom above the floor",
                  Binding(get: { element.wrappedValue.bottom - (floor ?? 0) }, set: { value in
            element.wrappedValue.center.z += value + (floor ?? 0) - element.wrappedValue.bottom
        }))
    }

    @ViewBuilder private func rotationField(_ element: Binding<BoxElement>) -> some View {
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
    }

    @ViewBuilder private func noteFields(_ draft: Draft, _ element: Binding<BoxElement>) -> some View {
        if let confidence = draft.element.confidence {
            Text(confidence).font(.footnote).foregroundStyle(Theme.sub)
        }
        if draft.element.kind == .wall, draft.element.thickness > 0.005,
           draft.element.confidence?.contains(PlanTools.assumedThicknessNote) == true {
            Button("Confirm independently measured thickness") {
                element.wrappedValue = withMeasuredThickness(element.wrappedValue)
            }.buttonStyle(.secondaryAction)
        }
    }

    /// Replaces the note about an assumed wall thickness.
    private func withMeasuredThickness(_ element: BoxElement) -> BoxElement {
        var measured = element
        let notes: [String] = (element.confidence ?? "").components(separatedBy: "; ")
        var kept: [String] = notes.filter { (note: String) -> Bool in !note.contains(PlanTools.assumedThicknessNote) }
        kept.append("Wall thickness independently measured by operator")
        measured.confidence = kept.joined(separator: "; ")
        return measured
    }

    private func detailsSection(_ draft: Draft, _ element: Binding<BoxElement>) -> some View {
        Section {
            Group {
                detailField("Mark, for example B1", element, \.mark)
                detailField("Level or floor", element, \.level)
                detailField("Material", element, \.material)
                if [.duct, .pipe, .cableTray, .equipment, .fireProtection].contains(draft.element.kind) {
                    detailField("System, for example chilled water", element, \.system)
                }
                detailField("Condition", element, \.condition)
                detailField("Note", element, \.note)
            }
            .premiumRow()
            HStack {
                reviewButton("Confirmed", .confirmed, element)
                reviewButton("Leave out", .leftOut, element)
            }
            .premiumRow(separator: .hidden)
            Text(draft.element.isLeftOut ? "Left out of drawings, BIM and reports. It stays in this list."
                 : draft.element.isWaiting ? "The app found this element. It is not used in drawings, BIM or reports until you tap Confirmed."
                 : "Confirm what you checked on site. An element you leave out can come back at any time.")
                .font(.footnote).foregroundStyle(Theme.sub).premiumRow(separator: .hidden)
            Button("Make a copy", systemImage: "plus.square.on.square") { duplicate(draft) }
                .buttonStyle(.secondaryAction).premiumRow(separator: .hidden)
        } header: { SectionTitle("Details") }
    }

    private var saveSection: some View {
        Section {
            Button(dirty ? "Save corrected layout" : saved ? "Saved" : "No changes") { save() }
                .buttonStyle(.primaryAction).disabled(!dirty).premiumRow(separator: .hidden)
            if let error { Text(error).font(.footnote).foregroundStyle(Theme.redText).premiumRow(separator: .hidden) }
        }
    }

    private func detail(_ draft: Draft) -> String {
        let e = draft.element
        var parts = [ElementType.of(e).title]
        parts += ElementSize.fields(for: e).filter { $0.field != .thickness || !e.isThicknessAssumed }.prefix(3).map { Fmt.measurement(e[$0.field], units: units) }
        if e.isLeftOut { parts.append("left out") } else if e.isWaiting { parts.append("not checked") }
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

    /// Lowest wall foot: the floor, when there are walls.
    private var floor: Double? { elements.filter { $0.kind == .wall && $0.isValid }.map(\.bottom).min() }

    /// A new element starts in the middle of the plan, on the floor, not at the place where the phone was switched on.
    private var newPlace: Vec3 {
        let known = elements.filter(\.isValid)
        guard !known.isEmpty else { return .zero }
        let sum = known.reduce(Vec3.zero) { $0 + $1.center } / Double(known.count)
        return Vec3(sum.x, sum.y, floor ?? sum.z)
    }

    private var hasAutomaticLayout: Bool { FileManager.default.fileExists(atPath: dir.appendingPathComponent("elements.json").path) }

    /// Walls, doors and columns keep their foot when the height is typed; a wall keeps its scanned face when the thickness is.
    private func resized(_ e: BoxElement, _ field: ElementSize.Field, to value: Double) -> BoxElement {
        guard value.isFinite, value >= 0 else { return e }
        var out = e
        if e.kind == .wall, field == .thickness {
            out = PlanTools.withThickness(value, e, among: elements)
            // The typed value replaces the assumed one, and the note about it.
            let kept = (out.confidence ?? "").components(separatedBy: "; ").filter { !$0.isEmpty && !$0.contains(PlanTools.assumedThicknessNote) }
            out.confidence = (kept + (value > 0 ? ["Wall thickness typed in by operator"] : [])).joined(separator: "; ")
            return out
        }
        let foot = e.bottom
        out[field] = value
        if !e.kind.isRun, field == .height { out.center.z += foot - out.bottom }
        return out
    }

    private func detailField(_ title: String, _ element: Binding<BoxElement>, _ key: WritableKeyPath<ElementDetails, String?>) -> some View {
        TextField(title, text: Binding(get: { element.wrappedValue.details?[keyPath: key] ?? "" }, set: { text in
            var details = element.wrappedValue.details ?? ElementDetails()
            details[keyPath: key] = text.isEmpty ? nil : text
            element.wrappedValue.details = details.isEmpty ? nil : details
        }))
    }

    private func reviewButton(_ title: String, _ value: BoxElement.Review, _ element: Binding<BoxElement>) -> some View {
        let on = element.wrappedValue.review == value
        return Button(title) { element.wrappedValue.review = on ? nil : value }
            .buttonStyle(SecondaryButtonStyle(selected: on)).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func duplicate(_ draft: Draft) {
        remember()
        var e = draft.element
        e.id = UUID()
        e.name += " copy"
        e.origin = .manual
        e.confidence = "Manual entry"
        e.review = nil
        e.center = e.center + e.planNormal * max(0.5, e.thickness * 2)
        let copy = Draft(element: e)
        drafts.append(copy)
        selected = copy.id
    }

    // MARK: Undo

    /// Keeps the present state. Letters and digits typed one after the other count as one change.
    private func remember(typing: Bool = false) {
        let now = Date()
        defer { lastChange = now }
        if typing && now.timeIntervalSince(lastChange) < 1.5 { return }
        history.append(drafts)
        if history.count > 50 { history.removeFirst() }
    }

    private func undo() {
        guard let before = history.popLast() else { return }
        drafts = before
        if let selected, !before.contains(where: { $0.id == selected }) { self.selected = nil }
        lastChange = .distantPast
        error = nil
    }

    private func startOver() {
        guard let found = JSONIO.read([BoxElement].self, from: dir.appendingPathComponent("elements.json")) else {
            error = "The original elements could not be read."
            return
        }
        remember()
        drafts = BoxElement.withIDs(found).map { Draft(element: $0.asRiser) }
        selected = nil
    }

    /// A damaged file with corrections must not be replaced silently by the next save.
    private func keepUnreadableEdits() {
        let url = dir.appendingPathComponent("elements-edited.json"), fm = FileManager.default
        guard fm.fileExists(atPath: url.path), JSONIO.read([BoxElement].self, from: url) == nil else { return }
        let copy = dir.appendingPathComponent("elements-edited.unreadable-\(FileNames.stamp()).json")
        try? fm.copyItem(at: url, to: copy)
        error = "Your earlier corrections could not be read. A copy was kept. Shown here is what the scan found."
    }

    private func replace(_ draft: Draft, with e: BoxElement) {
        remember()
        if let i = drafts.firstIndex(where: { $0.id == draft.id }) { drafts[i].element = e }
    }

    private func move(_ draft: Draft, to f: WallFinding) {
        guard let i = drafts.firstIndex(where: { $0.id == draft.id }) else { return }
        let before = elements, after = WallCheck.moved(before, wall: i, to: f)
        guard after != before, after.count == drafts.count else {
            error = "This wall cannot be moved without breaking a corner. Correct it by hand."
            return
        }
        remember()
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

    /// Fits the outlines of all elements into the plan drawing.
    private struct PlanView {
        var middle = Vec3(0.5, 0.5, 0), scale = 1.0, size: CGSize

        init(_ elements: [BoxElement], size: CGSize) {
            self.size = size
            var low = Vec3(Double.infinity, Double.infinity, 0), high = Vec3(-Double.infinity, -Double.infinity, 0)
            for e in elements {
                let half: Vec3 = e.planNormal * (e.thickness / 2)
                for p in [e.planStart + half, e.planStart - half, e.planEnd + half, e.planEnd - half] as [Vec3] {
                    low.x = min(low.x, p.x)
                    low.y = min(low.y, p.y)
                    high.x = max(high.x, p.x)
                    high.y = max(high.y, p.y)
                }
            }
            if elements.isEmpty {
                low = Vec3(0, 0, 0)
                high = Vec3(1, 1, 0)
            }
            middle = Vec3((low.x + high.x) / 2, (low.y + high.y) / 2, 0)
            let width: Double = max(1, Double(size.width) - 56), height: Double = max(1, Double(size.height) - 56)
            scale = min(width / max(0.25, high.x - low.x), height / max(0.25, high.y - low.y))
        }

        func screen(_ p: Vec3) -> CGPoint {
            let x: Double = Double(size.width) / 2 + (p.x - middle.x) * scale
            let y: Double = Double(size.height) / 2 - (p.y - middle.y) * scale
            return CGPoint(x: x, y: y)
        }
    }

    private var plan: some View {
        GeometryReader { geometry in
            let view = PlanView(elements, size: geometry.size)
            let scale: Double = view.scale
            let screen: (Vec3) -> CGPoint = { (p: Vec3) -> CGPoint in view.screen(p) }
            Canvas { context, _ in
                for draft in drafts {
                    let e = draft.element, outline = e.planOutline(minimumWidth: 0.01)
                    var path = Path()
                    for (k, p) in outline.enumerated() { if k == 0 { path.move(to: screen(p)) } else { path.addLine(to: screen(p)) } }
                    path.closeSubpath()
                    let finding = findings[draft.id]
                    let color: Color = selected == draft.id ? Theme.red : WallReview.needsLook(e, finding) ? Theme.warnText : e.kind == .wall ? Theme.ink : Theme.dots
                    context.fill(path, with: .color(color.opacity(e.isLeftOut ? 0 : 0.15)))
                    context.stroke(path, with: .color(color), lineWidth: selected == draft.id ? 3 : 1.5)
                    for part in finding?.unseen ?? [] { // broken line: hidden from the scanner
                        var gap = Path()
                        gap.move(to: screen(e.planStart + e.xAxis * part.lowerBound))
                        gap.addLine(to: screen(e.planStart + e.xAxis * part.upperBound))
                        context.stroke(gap, with: .color(Theme.scanBG), style: StrokeStyle(lineWidth: max(e.thickness, 0.01) * scale + 4, dash: [4, 4]))
                    }
                    if e.kind == .wall || selected == draft.id {
                        // Along the element, on the outside of the plan.
                        let p: CGPoint = screen(e.center), a: CGPoint = screen(e.planStart), b: CGPoint = screen(e.planEnd)
                        var angle: Double = atan2(Double(b.y - a.y), Double(b.x - a.x))
                        if angle > Double.pi / 2 + 0.01 { angle -= Double.pi } else if angle <= -Double.pi / 2 + 0.01 { angle += Double.pi }
                        let across: Double = Double(p.x - geometry.size.width / 2) * sin(angle)
                        let down: Double = Double(p.y - geometry.size.height / 2) * cos(angle)
                        let outward: Double = across - down
                        let gap: Double = max(e.thickness, 0.01) * scale / 2 + 9
                        var label = context
                        label.translateBy(x: p.x, y: p.y)
                        label.rotate(by: .radians(angle))
                        label.draw(Text(Fmt.measurement(e.length, units: units == "imperial" ? "imperial" : "metric")).font(.system(size: 11, weight: .medium)).foregroundStyle(color),
                                   at: CGPoint(x: 0, y: e.kind == .wall && outward < 0 ? gap : -gap))
                    }
                }
            }
            .onTapGesture { location in
                // The element under the finger; a small one wins over the wall or slab it lies on.
                var nearest: Draft?, best = Double.infinity
                for draft in drafts {
                    let outline = draft.element.planOutline(minimumWidth: 0.01).map(screen)
                    let gap = Self.distance(from: location, to: outline)
                    guard gap <= 22 else { continue }
                    let score = gap * 1000 + draft.element.length * max(draft.element.thickness, 0.01)
                    if score < best {
                        best = score
                        nearest = draft
                    }
                }
                selected = nearest?.id
            }
        }
        .background(Theme.scanBG, in: RoundedRectangle(cornerRadius: Theme.radius))
        .accessibilityLabel("Plan preview. Select an element from the list to edit its dimensions.")
    }

    /// Points on the screen between a tap and an outline; 0 inside it.
    private static func distance(from p: CGPoint, to outline: [CGPoint]) -> Double {
        let corners = outline.map { PlanPoint(Double($0.x), Double($0.y)) }, x = Double(p.x), y = Double(p.y)
        if PlanPolygon.contains(corners, x, y) { return 0 }
        var least = Double.infinity
        for i in corners.indices {
            let a = corners[i], b = corners[(i + 1) % corners.count]
            let dx = b.x - a.x, dy = b.y - a.y, square = dx * dx + dy * dy
            let t = square > 0 ? max(0, min(1, ((x - a.x) * dx + (y - a.y) * dy) / square)) : 0
            least = min(least, hypot(x - a.x - t * dx, y - a.y - t * dy))
        }
        return least
    }

    private func save() {
        // An empty list is a valid result: everything the scan found may have been wrong.
        if let open = drafts.first(where: { !$0.element.isValid }) {
            selected = open.id
            error = "\(open.element.name) has no complete size yet. Type its sizes, or delete it from the list."
            return
        }
        do {
            try JSONIO.write(elements, to: dir.appendingPathComponent("elements-edited.json"))
            saved = true
            original = elements
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
