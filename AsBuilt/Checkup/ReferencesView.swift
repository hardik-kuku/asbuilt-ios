import SwiftUI
import AsBuiltCore

/// Distances measured by hand on site. Every scan of the project is compared with them.
struct ReferencesView: View {
    @EnvironmentObject var store: ProjectStore
    @Environment(\.scenePhase) private var phase
    let project: ProjectRecord
    @StateObject private var meter = LaserMeterManager()
    @State private var refs = FieldReferences()
    @State private var loaded = false
    /// The saved file is there but cannot be read.
    @State private var unreadable = false
    @State private var changed = false
    @State private var target: Target?
    /// Sent by the laser meter before a distance was chosen.
    @State private var waiting: Double?
    @State private var ownAccuracy = ""
    @State private var deleting: ReferenceItem?
    @State private var clearing: Target?
    /// The number being typed. It is kept here, so that it is not lost when its box closes.
    @State private var typed = ""
    @State private var notANumber = false
    @State private var odd: Double?
    @AppStorage("measurementUnits") private var units = "both"
    @AppStorage("readingUnit") private var savedUnit = LengthUnit.mm.rawValue
    @FocusState private var focus: Field?

    enum Target: Hashable { case selfTest, item(UUID) }
    enum Field: Hashable { case reading, name(UUID) }

    static let presets: [MeterInfo] = [
        MeterInfo(name: "Leica DISTO D2", accuracyMM: 1.5, bluetooth: true),
        MeterInfo(name: "Leica DISTO X3 / X4", accuracyMM: 1.0, bluetooth: true),
        MeterInfo(name: "Bosch GLM 50-27 C", accuracyMM: 1.5, bluetooth: true),
        MeterInfo(name: "Digital caliper", accuracyMM: 0.05, bluetooth: false)
    ]
    /// The user types the accuracy from the manual. 3 mm is used until then.
    static let ownTools: [MeterInfo] = [
        MeterInfo(name: "Other laser meter", accuracyMM: 3, bluetooth: false),
        MeterInfo(name: "Steel tape", accuracyMM: 3, bluetooth: false)
    ]

    static let templates: [(String, Bool, String)] = [
        ("Room length", false, "Wall to wall along the longest wall, with the tool flat on the wall"),
        ("Room width", false, "Wall to wall, straight across the room"),
        ("Room height", false, "Floor to ceiling"),
        ("Diagonal", true, "Corner to corner"),
        ("Door width", true, "Between the two sides of the door opening"),
        ("Window width", true, "Between the two sides of the window opening"),
        ("Long run", false, "The longest clear distance you can measure, more than 5 m"),
        ("Object length", true, "One end to the other"),
        ("Object width", true, "One side to the other"),
        ("Object height", true, "Bottom to top")
    ]

    private var isOwnTool: Bool { Self.ownTools.contains { $0.name == refs.meter?.name } }
    private var isCaliper: Bool { refs.meter?.name == "Digital caliper" }

    var body: some View {
        List {
            Text("Measure 3 to 5 distances by hand, two or three times each. The app compares them with your scan and estimates how big the error of the scan is.")
                .foregroundStyle(Theme.sub).premiumRow(separator: .hidden)
            if unreadable {
                Notice("The saved measurements could not be read, so this list is empty. When you add something, the old file is kept as a copy in the project folder.")
                    .premiumRow(separator: .hidden)
            }
            Section { toolRows } header: { SectionTitle("1. Your measuring tool") }
            Section { testRows } header: { SectionTitle("2. Test your tool") }
            Section { distanceRows } header: { SectionTitle("3. Your distances", detail: "\(refs.measuredItems.count) measured") }
        }
        .premiumList()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("My measurements")
        .onAppear {
            guard !loaded else { return }
            refs = store.references(for: project)
            unreadable = store.referencesUnreadable(for: project)
            ownAccuracy = refs.meter.map { String(format: "%g", $0.accuracyMM) } ?? ""
            loaded = true
        }
        .onChange(of: refs) { _, new in
            guard loaded, new != store.references(for: project) else { return }
            store.save(new, for: project)
            changed = true
        }
        .onDisappear(perform: regrade)
        .onChange(of: phase) { _, now in if now != .active { regrade() } }
        .onChange(of: meter.lastReading) { _, r in
            guard let r else { return }
            if target == nil { waiting = r.metres } else { add(r.metres) }
        }
        .confirmationDialog("Delete \"\(deleting?.name ?? "")\"?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete distance", role: .destructive) {
                if let id = deleting?.id { delete(id) }
                deleting = nil
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: { Text("Its readings are deleted, and scans are no longer compared with it.") }
        .confirmationDialog("Remove all readings?", isPresented: Binding(get: { clearing != nil }, set: { if !$0 { clearing = nil } }),
                            titleVisibility: .visible) {
            Button("Remove all readings", role: .destructive) {
                if let t = clearing { removeReadings(t, all: true) }
                clearing = nil
            }
            Button("Cancel", role: .cancel) { clearing = nil }
        } message: { Text("You cannot get them back.") }
    }

    /// A changed distance also changes the results of the scans that were checked with it.
    private func regrade() {
        guard changed else { return }
        changed = false
        store.regrade(project)
    }

    // MARK: 1. Tool

    @ViewBuilder private var toolRows: some View {
        Picker("Tool", selection: Binding(get: { refs.meter?.name ?? "" }, set: choose)) {
            Text("Choose…").tag("")
            ForEach(Self.presets + Self.ownTools, id: \.name) { Text($0.name).tag($0.name) }
        }
        .foregroundStyle(Theme.ink).premiumRow(separator: .hidden)
        if isOwnTool {
            VStack(alignment: .leading, spacing: 6) {
                FieldBox(label: "Accuracy of your tool in mm. Look for ± in its manual.", prompt: "For example, 2", text: $ownAccuracy, keyboard: .decimalPad)
                    .onChange(of: ownAccuracy) { _, text in if let v = Self.accuracy(text), var tool = refs.meter, tool.accuracyMM != v { tool.accuracyMM = v; refs.choose(tool) } }
                if Self.accuracy(ownAccuracy) == nil {
                    Text("Type a number from 0.01 to 50. Until then the app uses ±\(String(format: "%g", refs.meter?.accuracyMM ?? 3)) mm.")
                        .font(.footnote).foregroundStyle(Theme.redText)
                }
            }
            .premiumRow(separator: .hidden)
        } else if let m = refs.meter {
            Text("The maker states ±\(String(format: "%g", m.accuracyMM)) mm.").font(.footnote).foregroundStyle(Theme.sub).premiumRow(separator: .hidden)
        } else {
            Text("Choose your tool. The report shows it with its accuracy. Until you choose, the app counts with ±\(String(format: "%g", ScanCheckup.unknownToolMM)) mm.")
                .font(.footnote).foregroundStyle(Theme.sub).premiumRow(separator: .hidden)
        }
        if refs.meter?.bluetooth == true { bluetooth.premiumRow(separator: .hidden) }
    }

    private func choose(_ name: String) {
        guard name != refs.meter?.name ?? "" else { return }
        refs.choose((Self.presets + Self.ownTools).first { $0.name == name })
        ownAccuracy = refs.meter.map { String(format: "%g", $0.accuracyMM) } ?? ""
    }

    private static func accuracy(_ text: String) -> Double? { TypedNumber.positive(text).flatMap { (0.01...50).contains($0) ? $0 : nil } }

    @ViewBuilder private var bluetooth: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("With Bluetooth the readings come in by themselves. You can also type them.").font(.footnote).foregroundStyle(Theme.sub)
            HStack(spacing: 10) {
                Button(meter.scanning ? "Searching…" : "Find my laser meter") { meter.startScan() }.buttonStyle(.secondaryCompact).disabled(meter.scanning)
                if meter.connected != nil { Button("Disconnect", role: .destructive) { meter.disconnect() }.buttonStyle(.secondaryCompact) }
            }
            Text(meter.status).font(.footnote).foregroundStyle(Theme.sub)
            ForEach(meter.devices, id: \.identifier) { p in
                Button { meter.connect(p) } label: {
                    HStack {
                        Text(p.name ?? "Device").foregroundStyle(Theme.ink)
                        Spacer()
                        if meter.connected?.identifier == p.identifier { Image(systemName: "checkmark").accessibilityLabel("Connected") }
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
            }
            if let r = meter.lastReading { Text("Last reading: \(length(r.metres))").font(.headline.monospacedDigit()).foregroundStyle(Theme.ink) }
            if !meter.log.isEmpty {
                DisclosureGroup("Bluetooth log (\(meter.log.count))") {
                    ForEach(Array(meter.log.suffix(60).enumerated()), id: \.offset) { Text($0.element).font(.caption2.monospaced()) }
                }
                .font(.footnote).foregroundStyle(Theme.sub)
            }
        }
    }

    // MARK: 2. Test

    @ViewBuilder private var testRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Hold the tool still and measure one distance 3 times. The readings must be within 3 mm. If you skip this test, the report says so.")
                .font(.footnote).foregroundStyle(Theme.sub)
            if refs.selfTestIsForThisTool { readings(refs.selfTest) }
            else if let old = refs.selfTestTool, !refs.selfTest.isEmpty {
                Text("The saved test was made with \(old)\(refs.selfTestToolMM.map { ", ±\(String(format: "%g", $0)) mm" } ?? ""). Test this tool too.").font(.footnote).foregroundStyle(Theme.warnText)
            }
            if refs.selfTestIsForThisTool, refs.selfTest.count >= 3 {
                Label(refs.selfTestPassed ? "Your tool is steady" : "The readings are too different. Remove them and test again.",
                      systemImage: refs.selfTestPassed ? "checkmark.circle" : "xmark.circle")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(refs.selfTestPassed ? Theme.ink : Theme.redText)
            }
            controls(.selfTest, count: refs.selfTestIsForThisTool ? refs.selfTest.count : 0)
        }
        .premiumRow(separator: .hidden)
    }

    // MARK: 3. Distances

    @ViewBuilder private var distanceRows: some View {
        ForEach(refs.items) { row in
            // Found by its id every time: a row that was just deleted must not be read by its place in the list.
            let item = binding(row.id)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    TextField("Name", text: item.name).font(.body.weight(.medium)).foregroundStyle(Theme.ink)
                        .focused($focus, equals: .name(row.id))
                    Button { deleting = row } label: { Image(systemName: "trash").foregroundStyle(Theme.sub).frame(width: 44, height: 44) }
                        .buttonStyle(.borderless).accessibilityLabel("Delete \(row.name)")
                }
                if !row.hint.isEmpty { Text(row.hint).font(.footnote).foregroundStyle(Theme.sub) }
                readings(row.readings)
                if let s = row.spread, s > 0.002 {
                    Text("The readings are \(Fmt.mm(s)) apart. Measure again, and remove a wrong one.").font(.footnote).foregroundStyle(Theme.warnText)
                }
                controls(.item(row.id), count: row.readings.count)
                Toggle(isOn: item.pointToPoint) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Between two edges or corners").font(.subheadline)
                        Text("Off: between two flat surfaces, for example wall to wall").font(.footnote).foregroundStyle(Theme.sub)
                    }
                }
                .toggleStyle(SquareToggleStyle())
            }
            .padding(.vertical, 4).premiumRow()
        }
        Menu {
            ForEach(Self.templates, id: \.0) { t in
                Button(t.0) { addItem(ReferenceItem(name: t.0, pointToPoint: t.1, hint: t.2)) }
            }
            Button("Another distance") { addItem(ReferenceItem(name: "Distance \(refs.items.count + 1)")) }
        } label: {
            Label("Add a distance", systemImage: "plus").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity, minHeight: 48)
                .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.fieldLine))
        }
        .premiumRow(separator: .hidden)
    }

    private func binding(_ id: UUID) -> Binding<ReferenceItem> {
        Binding(get: { refs.items.first { $0.id == id } ?? ReferenceItem(name: "") },
                set: { new in if let i = refs.items.firstIndex(where: { $0.id == id }) { refs.items[i] = new } })
    }

    private func delete(_ id: UUID) {
        focus = nil
        if target == .item(id) { target = nil; typed = ""; notANumber = false }
        refs.items.removeAll { $0.id == id }
    }

    // MARK: Readings

    private var unit: LengthUnit {
        let choices = LengthUnit.choices(for: units)
        return LengthUnit(rawValue: savedUnit).flatMap { choices.contains($0) ? $0 : nil } ?? choices[0]
    }

    /// Measure button, and the number box right below it while this distance is active.
    @ViewBuilder private func controls(_ t: Target, count: Int) -> some View {
        HStack {
            Button(target == t ? "Done" : count == 0 ? "Measure" : "Add a reading") { choose(t) }
                .buttonStyle(SecondaryButtonStyle(fill: false, selected: target == t))
            Spacer()
            if count > 0 {
                Menu {
                    Button("Remove last reading") { removeReadings(t, all: false) }
                    Button("Remove all readings", role: .destructive) { clearing = t }
                } label: { Text("Remove").font(.subheadline).foregroundStyle(Theme.redText).frame(minWidth: 44, minHeight: 44) }
            }
        }
        if target == t { entry }
    }

    /// Opens the number box of a distance, or closes it when it is open.
    private func choose(_ t: Target) {
        // A number that is typed but not added yet must not get lost.
        guard typed.isEmpty || read() else { return }
        notANumber = false
        target = target == t ? nil : t
        if target == nil { focus = nil }
    }

    @ViewBuilder private var entry: some View {
        if let w = waiting {
            Button("Use the last reading, \(length(w))") { add(w) }.buttonStyle(.secondaryAction)
        }
        VStack(alignment: .leading, spacing: 8) {
            Text(meter.connected != nil ? "Press the button on your laser meter, or type the number." : "Type the number from your tool.")
                .font(.footnote).foregroundStyle(Theme.sub)
            ChoiceBar(label: "Unit", options: LengthUnit.choices(for: units).map { ($0, $0.rawValue) },
                      selection: Binding(get: { unit }, set: { savedUnit = $0.rawValue }))
            HStack {
                TextField("", text: $typed, prompt: Text("Reading in \(unit.rawValue)").foregroundStyle(Theme.sub))
                    .keyboardType(.decimalPad).focused($focus, equals: .reading).foregroundStyle(Theme.ink).fieldPanel()
                    .accessibilityLabel("Reading in \(unit.rawValue)")
                    .onChange(of: typed) { _, _ in notANumber = false }
                Button("Add") { _ = read() }.buttonStyle(.primaryCompact).disabled(typed.isEmpty)
            }
            if notANumber {
                Text("This is not a clear number. Type it like 12.5 or 12,5.").font(.footnote).foregroundStyle(Theme.redText)
            }
        }
        // With a connected laser meter the keyboard stays closed.
        .onAppear { if meter.connected == nil { focus = .reading } }
        .confirmationDialog("Is \(typed) \(unit.rawValue) right?", isPresented: Binding(get: { odd != nil }, set: { if !$0 { odd = nil } }),
                            titleVisibility: .visible) {
            Button("Yes, add it") {
                if let odd { add(odd); typed = "" }
                odd = nil
            }
            Button("Change it", role: .cancel) { odd = nil }
        } message: { Text("That is \(Fmt.measurement(odd ?? 0, units: units)). Please check the unit.") }
    }

    /// Adds the typed number to the active distance. False when it cannot be read or looks like the wrong unit;
    /// then the box stays open and says why.
    private func read() -> Bool {
        guard let v = TypedNumber.positive(typed) else { notANumber = true; return false }
        let metres = v * unit.metres
        if LengthUnit.looksWrong(metres, caliper: isCaliper) { odd = metres; return false }
        add(metres)
        typed = ""
        return true
    }

    private func readings(_ r: [Double]) -> some View {
        Text(r.isEmpty ? "No readings yet" : r.map(length).joined(separator: " · "))
            .font(.subheadline.weight(.medium).monospacedDigit()).foregroundStyle(r.isEmpty ? Theme.sub : Theme.ink)
    }

    /// One unit only, so that several readings fit on a line.
    private func length(_ metres: Double) -> String { units == "imperial" ? Fmt.measurement(metres, units: units) : Fmt.mm(metres) }

    private func addItem(_ item: ReferenceItem) {
        guard typed.isEmpty || read() else { return }
        refs.items.append(item)
        target = .item(item.id)
    }

    private func add(_ metres: Double) {
        // An older reading must not be offered as "the last reading" later.
        waiting = nil
        switch target {
        case .selfTest: refs.addSelfTest(metres)
        case .item(let id): if let i = refs.items.firstIndex(where: { $0.id == id }) { refs.items[i].readings.append(metres) }
        case nil: break
        }
    }

    private func removeReadings(_ t: Target, all: Bool) {
        switch t {
        case .selfTest:
            if all { refs.selfTest = [] } else { _ = refs.selfTest.popLast() }
        case .item(let id):
            guard let i = refs.items.firstIndex(where: { $0.id == id }) else { return }
            if all { refs.items[i].readings = [] } else { _ = refs.items[i].readings.popLast() }
        }
    }
}
