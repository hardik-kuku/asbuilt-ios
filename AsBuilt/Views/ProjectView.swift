import SwiftUI
import AsBuiltCore

struct ProjectView: View {
    @EnvironmentObject var store: ProjectStore
    @Environment(\.dismiss) private var dismiss
    /// As it was when the screen opened; `current` has later edits.
    let project: ProjectRecord
    @State private var captureKind: ScanKind?
    @State private var deleting: [ScanRecord] = []
    @State private var editing = false
    @State private var confirmDelete = false
    /// Saved while the camera screen was still open; it is named when that screen has closed.
    @State private var justSaved: ScanRecord?
    @State private var naming: NameRequest?
    @State private var openNext: ScanRecord?
    @State private var opened: ScanRecord?
    /// Free space on the iPhone, in bytes.
    @State private var free: Int?
    @State private var help = false
    @State private var packing = false
    @State private var backup: SharedFiles?
    @State private var backupError: String?

    private struct NameRequest: Identifiable {
        let scan: ScanRecord
        let justSaved: Bool
        var id: UUID { scan.id }
    }

    var body: some View {
        let _ = store.revision
        let current = store.current(project)
        let refs = store.references(for: project)
        let scans = store.scans(in: project)
        List {
            Section {
                if let place = current.place { Text(place).foregroundStyle(Theme.sub).premiumRow(separator: .hidden) }
                if let notes = current.notes { Text(notes).font(.footnote).foregroundStyle(Theme.sub).premiumRow(separator: .hidden) }
                StatRow([("\(scans.count)", scans.count == 1 ? "Scan" : "Scans"),
                         ("\(refs.measuredItems.count)", "Measured by hand"),
                         (bestError(scans), "Error of newest checked scan")])
                    .premiumRow(separator: .hidden)
            }
            // Once there are scans, they are what the user comes back for.
            if !scans.isEmpty { savedScans(scans) }
            newScan
            Section {
                NavigationLink { ReferencesView(project: project) } label: {
                    RowLabel(icon: "ruler", title: "My measurements", detail: measurementsText(refs))
                }
                .premiumRow()
                if refs.measuredItems.count < 3 {
                    Notice("Measure 3 to 5 distances on site with a laser meter or a tape. Then the app can estimate the error of your scans.")
                        .premiumRow(separator: .hidden)
                }
            } header: { SectionTitle("Check the size") }
        }
        .premiumList()
        .navigationTitle(current.name)
        .onAppear { free = Diagnostics.freeBytes }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Edit details", systemImage: "pencil") { editing = true }
                    Button("Back up project", systemImage: "archivebox") { pack() }.disabled(packing)
                    Button("Delete project", systemImage: "trash", role: .destructive) { confirmDelete = true }
                } label: { Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44) }
                    .accessibilityLabel("Project options")
            }
        }
        .overlay { if packing { ProgressView("Making the backup").padding(24).background(Theme.bg, in: RoundedRectangle(cornerRadius: Theme.radius)) } }
        .sheet(item: $backup) { ShareSheet(items: $0.urls) }
        .alert("The backup was not made", isPresented: Binding(get: { backupError != nil }, set: { if !$0 { backupError = nil } })) {
            Button("OK") { backupError = nil }
        } message: { Text(backupError ?? "") }
        .navigationDestination(item: $opened) { ScanDetailView(project: project, scan: $0) }
        .fullScreenCover(item: $captureKind, onDismiss: {
            if let scan = justSaved { justSaved = nil; naming = NameRequest(scan: scan, justSaved: true) }
        }) { kind in CaptureHost(kind: kind, project: project) { justSaved = $0 } }
        .sheet(item: $naming, onDismiss: {
            if let scan = openNext { openNext = nil; opened = scan }
        }) { request in
            ScanNameForm(scan: request.scan, justSaved: request.justSaved) { name, open in
                guard store.update(request.scan, in: project, name: name) else { return store.takeError() }
                if open { openNext = request.scan }
                return nil
            }
        }
        .sheet(isPresented: $editing) {
            ProjectForm(title: "Project details", action: "Save", details: current.details) { store.update(project, $0) ? nil : store.takeError() }
        }
        .sheet(isPresented: $help) { HelpView(start: .scan) }
        .confirmationDialog(deleting.count == 1 ? "Delete \"\(deleting[0].title)\"?" : "Delete \(deleting.count) scans?",
                            isPresented: Binding(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) { deleting.forEach { _ = store.deleteScan($0, in: project) }; deleting = [] }
            Button("Cancel", role: .cancel) { deleting = [] }
        } message: { Text("The scan, its accuracy check and its exported files are deleted from this iPhone. You cannot get them back.") }
        .confirmationDialog("Delete \"\(current.name)\"?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete project and all scans", role: .destructive) { store.deleteProject(current); dismiss() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("All scans, measurements and exported files in this project are deleted from this iPhone. You cannot get them back.") }
    }

    private func pack() {
        packing = true
        Task { @MainActor in
            defer { packing = false }
            do { backup = SharedFiles(urls: [try await store.backup(project)]) } catch { backupError = error.localizedDescription }
        }
    }

    private func savedScans(_ scans: [ScanRecord]) -> some View {
        Section {
            ForEach(scans) { s in
                NavigationLink { ScanDetailView(project: project, scan: s) } label: { ScanRow(scan: s, checkup: store.checkup(for: s, in: project)) }
                    .swipeActions {
                        // Without the destructive role: the row must stay until the question is answered.
                        Button("Delete") { deleting = [s] }.tint(Theme.red)
                        Button("Name") { naming = NameRequest(scan: s, justSaved: false) }
                    }
                    .contextMenu {
                        Button("Change name", systemImage: "pencil") { naming = NameRequest(scan: s, justSaved: false) }
                        Button("Delete scan", systemImage: "trash", role: .destructive) { deleting = [s] }
                    }
                    .premiumRow()
            }
        } header: { SectionTitle("Saved scans", detail: "\(scans.count)") }
    }

    private var newScan: some View {
        Section {
            if let free, free < 5_000_000_000 {
                Notice("Only \(ByteCountFormatter.string(fromByteCount: Int64(free), countStyle: .file)) free on this iPhone. A long scan may not fit. Make space first.")
                    .premiumRow(separator: .hidden)
            }
            ForEach([ScanKind.room, .dense, .object]) { k in
                Button { captureKind = k } label: {
                    HStack {
                        RowLabel(icon: k.icon, title: k.title, detail: k.subtitle)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.sub)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!DeviceInfo.hasLiDAR)
                .premiumRow()
            }
            if !DeviceInfo.hasLiDAR {
                Notice("This iPhone cannot scan. You need an iPhone Pro (12 Pro or newer).").premiumRow(separator: .hidden)
            }
            Button("Which scan should I use?", systemImage: "questionmark.circle") { help = true }.buttonStyle(.secondaryAction).premiumRow(separator: .hidden)
        } header: { SectionTitle("New scan") }
    }

    private func measurementsText(_ refs: FieldReferences) -> String {
        let n = refs.measuredItems.count
        let count = n == 0 ? "No distances yet" : "\(n) \(n == 1 ? "distance" : "distances")"
        return refs.meter.map { "\(count) · \($0.name)" } ?? count
    }

    private func bestError(_ scans: [ScanRecord]) -> String {
        guard let r = scans.lazy.compactMap({ store.checkup(for: $0, in: project)?.result }).first else { return "–" }
        return r.shortText
    }
}

struct ScanRow: View {
    let scan: ScanRecord
    let checkup: ScanCheckup?

    var body: some View {
        let date = scan.createdAt.formatted(date: .abbreviated, time: .shortened)
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                RowLabel(icon: scan.kind.icon, title: scan.title, detail: scan.title == scan.kind.title ? date : "\(scan.kind.title) · \(date)")
                if scan.isRecovered {
                    Label("Recovered. Open it and check what is there.", systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Theme.warnText)
                }
            }
            Spacer()
            GradeTag(result: checkup?.result)
        }
    }
}

/// Creates the scan folder, shows the right capture screen, saves or discards the result.
struct CaptureHost: View {
    @EnvironmentObject var store: ProjectStore
    @Environment(\.dismiss) private var dismiss
    let kind: ScanKind
    let project: ProjectRecord
    /// Called once the scan record is on disk.
    var saved: (ScanRecord) -> Void = { _ in }
    @State private var scan: (ScanRecord, URL)?
    @State private var pendingSave: ScanRecord?
    @State private var saveError: String?

    var body: some View {
        Group {
            if let pendingSave {
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.circle").font(.largeTitle).foregroundStyle(Theme.warnText)
                    Text("The scan is not saved yet").font(.title2.bold())
                    Text(saveError ?? "Saving…").foregroundStyle(Theme.sub).multilineTextAlignment(.center)
                    Button("Try again") { finish(pendingSave) }.buttonStyle(.primaryAction)
                    Button("Close and keep files") { dismiss() }.buttonStyle(.secondaryAction)
                    Text("If you close, the scan stays in the project marked \"Recovered\".").font(.footnote).foregroundStyle(Theme.sub).multilineTextAlignment(.center)
                }.padding()
            } else if let s = scan {
                switch kind {
                case .dense: DenseCaptureView(record: s.0, dir: s.1, done: finish)
                case .room: RoomCaptureScreen(record: s.0, dir: s.1, done: finish)
                case .object: ObjectCaptureScreen(record: s.0, dir: s.1, done: finish)
                }
            } else if let saveError {
                VStack(spacing: 16) {
                    Text("The scan could not start").font(.title2.bold())
                    Text(saveError).foregroundStyle(Theme.sub).multilineTextAlignment(.center)
                    Button("Try again") { prepare() }.buttonStyle(.primaryAction)
                    Button("Close") { dismiss() }.buttonStyle(.secondaryAction)
                }.padding()
            } else { ProgressView() }
        }
        .onAppear {
            // Scanning, saving and building a model need no touch: without this the iPhone locks itself and stops them.
            UIApplication.shared.isIdleTimerDisabled = true
            if scan == nil { prepare() }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            if let s = scan { store.endCapture(s.0) }
        }
    }

    private func prepare() {
        do { scan = try store.newScan(kind: kind, in: project); saveError = nil }
        catch {
            saveError = error.localizedDescription
            Diagnostics.log("scan_start_failed", ["kind": kind.shortName, "error": error.localizedDescription])
        }
    }

    private func finish(_ result: ScanRecord?) {
        if let result {
            do { try store.persistScan(result, in: project); saved(result) }
            catch { pendingSave = result; saveError = error.localizedDescription; return }
        }
        else if let dir = scan?.1 {
            Diagnostics.log("scan_discarded", ["kind": kind.shortName, "scan": Diagnostics.shortID(dir.lastPathComponent)])
            // Capture screens request explicit confirmation before discarding captured data.
            do { try FileManager.default.removeItem(at: dir) }
            catch { store.storageError = "Couldn't discard scan. Files have been kept: \(error.localizedDescription)" }
        }
        dismiss()
    }
}
