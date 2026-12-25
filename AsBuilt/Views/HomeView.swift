import SwiftUI

enum ProjectSort: String, CaseIterable {
    case recent, name, created
    var title: String {
        switch self {
        case .recent: return "Last used"
        case .name: return "Name"
        case .created: return "Date created"
        }
    }
}

struct HomeView: View {
    @EnvironmentObject var store: ProjectStore
    @State var path: [ProjectRecord] = []
    @State private var showNew = false
    @State private var editing: ProjectRecord?
    @State private var search = ""
    @State private var deleting: [ProjectRecord] = []
    @State private var choosing = false
    @State private var restoring = false
    @State private var restored: String?
    @AppStorage("projectSort") private var sort = ProjectSort.recent.rawValue

    private struct Entry: Identifiable {
        let project: ProjectRecord
        let scans: [ScanRecord]
        var id: UUID { project.id }
        var lastUsed: Date { max(project.createdAt, scans.first?.createdAt ?? .distantPast) }

        func matches(_ text: String) -> Bool {
            let words = [project.name, project.address, project.client].compactMap { $0 } + scans.compactMap(\.name)
            return words.contains { $0.localizedCaseInsensitiveContains(text) }
        }

        var detail: String {
            [project.place, "\(scans.count) \(scans.count == 1 ? "scan" : "scans")", lastUsed.formatted(date: .abbreviated, time: .omitted)]
                .compactMap { $0 }.joined(separator: " · ")
        }
    }

    private var entries: [Entry] {
        let all = store.projects.map { Entry(project: $0, scans: store.scans(in: $0)) }
        switch ProjectSort(rawValue: sort) ?? .recent {
        case .recent: return all.sorted { $0.lastUsed > $1.lastUsed }
        case .name: return all.sorted { $0.project.name.localizedStandardCompare($1.project.name) == .orderedAscending }
        case .created: return all
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            let all = entries
            let visible = all.filter { search.isEmpty || $0.matches(search) }
            List {
                Section {
                    if search.isEmpty, let latest = all.max(by: { $0.lastUsed < $1.lastUsed }) {
                        LatestProject(project: latest.project, scans: latest.scans) { path.append(latest.project) }.premiumRow(separator: .hidden)
                    }
                    if !DeviceInfo.hasLiDAR {
                        Notice("This iPhone has no LiDAR sensor. Scanning needs an iPhone Pro (12 Pro or newer).").premiumRow(separator: .hidden)
                    }
                    Button { showNew = true } label: { Label("New project", systemImage: "plus") }
                        .buttonStyle(.primaryAction).premiumRow(separator: .hidden)
                }
                Section {
                    if all.isEmpty {
                        ContentUnavailableView("Start your first project", systemImage: "building.2",
                                               description: Text("Tap New project, give it a name, then scan the first room."))
                            .premiumRow(separator: .hidden)
                    } else if visible.isEmpty {
                        ContentUnavailableView.search(text: search).premiumRow(separator: .hidden)
                    }
                    ForEach(visible) { entry in
                        NavigationLink(value: entry.project) { RowLabel(icon: "building.2", title: entry.project.name, detail: entry.detail) }
                            .swipeActions {
                                // Without the destructive role: the row must stay until the question is answered.
                                Button("Delete") { deleting = [entry.project] }.tint(Theme.red)
                                Button("Edit") { editing = entry.project }
                            }
                            .contextMenu {
                                Button("Edit details", systemImage: "pencil") { editing = entry.project }
                                Button("Delete project", systemImage: "trash", role: .destructive) { deleting = [entry.project] }
                            }
                            .premiumRow()
                    }
                } header: {
                    if !all.isEmpty { SectionTitle("All projects", detail: "\(visible.count)") }
                }
            }
            .premiumList()
            .navigationTitle("Projects")
            .searchable(text: $search, prompt: "Name, address, client or room")
            .navigationDestination(for: ProjectRecord.self) { ProjectView(project: $0) }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Image("EnhceptLogo").resizable().scaledToFit().frame(height: 20).accessibilityLabel("Enhcept")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if store.projects.count > 1 {
                            Picker("Sort by", selection: $sort) { ForEach(ProjectSort.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) } }
                        }
                        Button("Add a backup", systemImage: "square.and.arrow.down") { choosing = true }.disabled(restoring)
                    } label: { Image(systemName: "arrow.up.arrow.down").frame(minWidth: 44, minHeight: 44) }
                        .accessibilityLabel("Sort projects or add a backup")
                }
            }
            .overlay { if restoring { ProgressView("Adding the backup").padding(24).background(Theme.bg, in: RoundedRectangle(cornerRadius: Theme.radius)) } }
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.zip, .folder]) { result in
                switch result {
                case .success(let folder): restore(folder)
                case .failure(let error): restored = error.localizedDescription
                }
            }
            .alert("Add a backup", isPresented: Binding(get: { restored != nil }, set: { if !$0 { restored = nil } })) {
                Button("OK") { restored = nil }
            } message: { Text(restored ?? "") }
            .sheet(isPresented: $showNew) {
                ProjectForm(title: "New project", action: "Create project") { details in
                    guard let p = store.createProject(details) else { return store.takeError() }
                    path = [p]
                    return nil
                }
            }
            .sheet(item: $editing) { project in
                ProjectForm(title: "Project details", action: "Save", details: project.details) { store.update(project, $0) ? nil : store.takeError() }
            }
            .confirmationDialog(deleting.count == 1 ? "Delete \"\(deleting[0].name)\"?" : "Delete \(deleting.count) projects?",
                                isPresented: Binding(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } }),
                                titleVisibility: .visible) {
                Button("Delete project and all scans", role: .destructive) { deleting.forEach(store.deleteProject); deleting = [] }
                Button("Cancel", role: .cancel) { deleting = [] }
            } message: { Text("All scans, measurements and exported files in this project are deleted from this iPhone. You cannot get them back.") }
        }
    }

    private func restore(_ folder: URL) {
        restoring = true
        Task { @MainActor in
            let access = folder.startAccessingSecurityScopedResource()
            defer { if access { folder.stopAccessingSecurityScopedResource() }; restoring = false }
            do {
                let done = try await store.restore(from: folder)
                restored = done.isComplete ? "\"\(done.record.name)\" was added. All its files are complete."
                    : "\"\(done.record.name)\" was added. This backup has no list of its files, so the app cannot tell if something is missing."
            } catch { restored = error.localizedDescription }
        }
    }
}

/// The project used last, with a picture of its newest scan.
private struct LatestProject: View {
    @EnvironmentObject var store: ProjectStore
    let project: ProjectRecord
    let scans: [ScanRecord]
    let open: () -> Void

    var body: some View {
        let latest = scans.first
        Button(action: open) {
            VStack(alignment: .leading, spacing: 10) {
                ScanPicture(dir: latest.map { store.url(for: $0, in: project) }, token: store.revision)
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Continue").font(.footnote).foregroundStyle(Theme.sub)
                        Text(project.name).font(.headline).foregroundStyle(Theme.ink)
                        Text(latest.map { "\($0.title) · \($0.createdAt.formatted(date: .abbreviated, time: .shortened))" } ?? "No scans yet")
                            .font(.footnote).foregroundStyle(Theme.sub)
                    }
                    Spacer()
                    if let latest { GradeTag(result: store.checkup(for: latest, in: project)?.result) }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct SharedFiles: Identifiable {
    let id = UUID()
    let urls: [URL]
}
