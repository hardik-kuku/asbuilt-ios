import SwiftUI

/// Name, address, client and notes of a project. Used for a new project and for editing one.
struct ProjectForm: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let action: String
    @State var details = ProjectDetails()
    /// Saves the details. Gives back what went wrong, or nil when they are saved.
    let save: (ProjectDetails) -> String?
    @State private var original: ProjectDetails?
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    FieldBox(label: "Project name", prompt: "For example, Office survey", text: $details.name, oneLine: true).focused($focused)
                    FieldBox(label: "Site address (optional)", text: $details.address, content: .fullStreetAddress)
                    FieldBox(label: "Client (optional)", text: $details.client, content: .organizationName)
                    FieldBox(label: "Notes (optional)", prompt: "Floor, access, contact…", text: $details.notes)
                    if let error { Notice("Not saved. \(error)") }
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 10) {
                    Button("Cancel") { dismiss() }.buttonStyle(.secondaryAction)
                    Button(action) {
                        // The form stays open when the save failed, so nothing typed is lost.
                        error = save(details)
                        if error == nil { dismiss() }
                    }
                    .buttonStyle(.primaryAction).disabled(details.cleaned.name.isEmpty)
                }
                .padding(.horizontal, 20).padding(.vertical, 10)
                .background(Theme.bg)
                .overlay(alignment: .top) { Theme.line.frame(height: 1) }
            }
            .background(Theme.bg)
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .onAppear {
                guard original == nil else { return }
                original = details
                focused = details.name.isEmpty
            }
            // Pulling the sheet down must not throw away what was typed.
            .interactiveDismissDisabled(original != nil && details != original)
        }
    }
}

/// Asks what was scanned, so that ten rooms do not look the same in the list.
struct ScanNameForm: View {
    @Environment(\.dismiss) private var dismiss
    let scan: ScanRecord
    /// Right after a scan: says that it is saved and what comes next.
    let justSaved: Bool
    /// Saves the name; an empty name removes it. `open` asks to show the scan next.
    /// Gives back what went wrong, or nil when the name is saved.
    let save: (_ name: String, _ open: Bool) -> String?
    @State private var name: String
    @State private var error: String?

    init(scan: ScanRecord, justSaved: Bool, save: @escaping (_ name: String, _ open: Bool) -> String?) {
        self.scan = scan
        self.justSaved = justSaved
        self.save = save
        _name = State(initialValue: scan.name ?? "")
    }

    private var choices: [String] {
        scan.kind == .object ? [] : ["Living room", "Bedroom", "Kitchen", "Bathroom", "Office", "Meeting room", "Corridor", "Stairs", "Plant room"]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if justSaved {
                        Label("Your scan is saved on this iPhone.", systemImage: "checkmark").font(.body.weight(.medium)).foregroundStyle(Theme.ink)
                    }
                    FieldBox(label: scan.kind == .object ? "What did you scan?" : "Which room or place is it?",
                             prompt: scan.kind == .object ? "For example, Water pump" : "For example, Office 2", text: $name, oneLine: true)
                    if !choices.isEmpty {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                            ForEach(choices, id: \.self) { choice in
                                Button { name = choice } label: { Text(choice).lineLimit(1).minimumScaleFactor(0.7) }
                                    .buttonStyle(SecondaryButtonStyle(selected: name == choice))
                                    .accessibilityAddTraits(name == choice ? .isSelected : [])
                            }
                        }
                    }
                    if let error { Notice("The name is not saved. \(error)") }
                    if justSaved {
                        VStack(alignment: .leading, spacing: 10) {
                            SectionTitle("What to do next")
                            step(1, "Look at it in 3D. Is everything there?")
                            step(2, "Check the accuracy with distances you measured by hand.")
                            step(3, "Export and share: a report, a plan or a 3D model.")
                        }
                    }
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 10) {
                    Button(!justSaved ? "Cancel" : error == nil ? "Not now" : "Close") {
                        // After a scan, a name that is already typed is kept. A second tap always closes.
                        if justSaved, error == nil, let problem = save(name, false) { error = problem; return }
                        dismiss()
                    }
                    .buttonStyle(.secondaryAction)
                    Button(justSaved ? "Open the scan" : "Save name") {
                        error = save(name, justSaved)
                        if error == nil { dismiss() }
                    }
                    .buttonStyle(.primaryAction)
                }
                .padding(.horizontal, 20).padding(.vertical, 10)
                .background(Theme.bg)
                .overlay(alignment: .top) { Theme.line.frame(height: 1) }
            }
            .background(Theme.bg)
            .navigationTitle(justSaved ? "Scan saved" : "Name this scan").navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(name != (scan.name ?? ""))
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)").font(.body.bold().monospacedDigit()).foregroundStyle(Theme.ink)
            Text(text).foregroundStyle(Theme.sub)
        }
        .accessibilityElement(children: .combine)
    }
}
