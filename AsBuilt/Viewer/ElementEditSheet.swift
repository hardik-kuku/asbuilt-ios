import SwiftUI
import AsBuiltCore

/// Changes one element that was selected in the 3D view: name, type, sizes, place, direction.
/// Everything goes through `ElementEdits`, so every step can be undone and nothing is saved here.
struct ElementEditSheet: View {
    @Binding var edits: ElementEdits
    let id: UUID
    /// End of the length that was tapped: -1 start, 1 end.
    let end: Double
    @Environment(\.dismiss) private var dismiss
    @AppStorage("measurementUnits") private var units = "both"
    @State private var unit = LengthUnit.mm
    @State private var name = ""
    @State private var sizes: [ElementSize.Field: String] = [:]
    @State private var oneEnd = false
    @State private var distance = ""
    @State private var angle = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let e = edits[id] {
                    about(e)
                    size(e)
                    place(e)
                }
            }
            .premiumList()
            .navigationTitle("Edit element")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Undo") { edits.undo(); if edits[id] == nil { dismiss() } else { fill() } }.disabled(!edits.canUndo) }
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { if apply() { dismiss() } } }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            let choices = LengthUnit.choices(for: units)
            if !choices.contains(unit) { unit = choices[0] }
            fill()
        }
    }

    // MARK: Parts

    private func about(_ e: BoxElement) -> some View {
        Section {
            FieldBox(label: "Name", text: $name, oneLine: true).premiumRow(separator: .hidden)
            Picker("Type", selection: Binding(get: { ElementType.of(e) }, set: { if apply() { edits.setType(id, $0); fill() } })) {
                ForEach(ElementType.Discipline.allCases, id: \.self) { d in
                    Section(d.title) { ForEach(ElementType.all.filter { $0.discipline == d }) { Text($0.title).tag($0) } }
                }
            }
            .premiumRow(separator: .hidden)
            if let notes = e.confidence { Text(notes).font(.footnote).foregroundStyle(Theme.sub).premiumRow(separator: .hidden) }
        }
    }

    private func size(_ e: BoxElement) -> some View {
        Section {
            let choices = LengthUnit.choices(for: units)
            if choices.count > 1 {
                ChoiceBar(label: "Unit", options: choices.map { ($0, $0.rawValue) }, selection: Binding(get: { unit }, set: { if apply() { unit = $0; distance = ""; fill() } }))
                    .premiumRow(separator: .hidden)
            }
            ForEach(ElementSize.fields(for: e), id: \.field) { s in
                FieldBox(label: "\(s.title) (\(unit.rawValue))", text: Binding(get: { sizes[s.field] ?? "" }, set: { sizes[s.field] = $0; error = nil }), keyboard: .decimalPad)
                    .premiumRow(separator: .hidden)
            }
            if ElementSize.fields(for: e).contains(where: { $0.field == .length }) {
                ChoiceBar(label: "When the length changes", options: [(false, "Middle stays"), (true, "Tapped end moves")], selection: $oneEnd)
                    .premiumRow(separator: .hidden)
            }
            Button("Apply") { apply() }.buttonStyle(.primaryAction).premiumRow(separator: .hidden)
            if let error { Text(error).font(.footnote).foregroundStyle(Theme.redText).premiumRow(separator: .hidden) }
        } header: { SectionTitle("Size") } footer: {
            Text(e.kind == .wall ? "Type what you measured. The scanned face of a wall stays where it is when its thickness changes."
                                 : "Type what you measured. The scan points do not change.").font(.footnote).foregroundStyle(Theme.sub)
        }
    }

    private func place(_ e: BoxElement) -> some View {
        Section {
            FieldBox(label: "Move by (\(unit.rawValue))", text: $distance, keyboard: .decimalPad).premiumRow(separator: .hidden)
            HStack(spacing: 8) {
                step("Along", "arrow.right", .along, end, "Move toward the tapped end")
                step("Back", "arrow.left", .along, -end, "Move away from the tapped end")
                step("Up", "arrow.up", .up, 1, "Move up")
                step("Down", "arrow.down", .up, -1, "Move down")
            }
            .premiumRow(separator: .hidden)
            HStack(spacing: 8) {
                step("One side", "arrow.up.left", .across, 1, "Move sideways")
                step("Other side", "arrow.down.right", .across, -1, "Move to the other side")
            }
            .premiumRow(separator: .hidden)
            FieldBox(label: "Angle (degrees)", text: $angle, keyboard: .decimalPad).premiumRow(separator: .hidden)
            HStack(spacing: 8) {
                degrees("Turn left") { edits.turn(id, degrees: $0) }
                degrees("Turn right") { edits.turn(id, degrees: -$0) }
                if e.kind.isRun { degrees("Set slope") { edits.setSlope(id, degrees: $0 * end) } }
            }
            .premiumRow(separator: .hidden)
        } header: { SectionTitle("Place") } footer: {
            Text((e.kind.isRun ? "Slope: the end you tapped becomes the higher one. 0 is level, 90 is a riser. " : "")
                 + "The element moves in the 3D view behind this sheet.").font(.footnote).foregroundStyle(Theme.sub)
        }
    }

    private func step(_ title: String, _ icon: String, _ direction: ElementEdits.Direction, _ sign: Double, _ spoken: String) -> some View {
        Button {
            guard let v = TypedNumber.positive(distance) else { return }
            edits.move(id, direction, by: sign * v * unit.metres)
        } label: { Label(title, systemImage: icon).lineLimit(1).minimumScaleFactor(0.7) }
            .buttonStyle(.secondaryAction).disabled(TypedNumber.positive(distance) == nil).accessibilityLabel(spoken)
    }

    private func degrees(_ title: String, _ action: @escaping (Double) -> Void) -> some View {
        let value = TypedNumber.value(angle).flatMap { $0 <= 360 ? $0 : nil }
        return Button { if let value { action(value) } } label: { Text(title).lineLimit(1).minimumScaleFactor(0.7) }
            .buttonStyle(.secondaryAction).disabled(value == nil)
    }

    // MARK: Values

    private func text(_ metres: Double) -> String {
        String(format: unit == .m || unit == .ft ? "%.3f" : unit == .mm ? "%.1f" : "%.2f", metres / unit.metres)
    }

    private func fill() {
        guard let e = edits[id] else { return }
        name = e.name
        sizes = [:]
        for s in ElementSize.fields(for: e) { sizes[s.field] = text(e[s.field]) }
        error = nil
    }

    /// Takes over what was typed. False when a size is not a number.
    @discardableResult private func apply() -> Bool {
        guard let before = edits[id] else { return true }
        var new: [(ElementSize.Field, Double)] = []
        for s in ElementSize.fields(for: before) {
            let typed = sizes[s.field] ?? ""
            // The field shows a rounded number. Only one that a person changed may replace the scanned size.
            if typed == text(before[s.field]) { continue }
            guard let v = TypedNumber.positive(typed) else { error = "\(s.title): type a number above zero."; return false }
            new.append((s.field, v * unit.metres))
        }
        edits.rename(id, name)
        for (field, metres) in new { edits.resize(id, field, to: metres, moving: oneEnd ? end : nil) }
        fill()
        return true
    }
}
