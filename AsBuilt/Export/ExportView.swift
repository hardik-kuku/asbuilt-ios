import SwiftUI
import AsBuiltCore

/// Asks what the file is for. The full list of file types is one switch away.
struct ExportView: View {
    @EnvironmentObject var store: ProjectStore
    @EnvironmentObject var profile: ProfileStore
    let project: ProjectRecord
    let scan: ScanRecord
    @State private var selected: Set<ExportFormat> = [.pdf]
    @State private var showAll = false
    @State private var help = false
    @State private var busy = false
    @State private var files: [URL] = []
    @State private var errors: [String] = []
    @State private var preview: PreviewItem?
    @State private var shareFiles = false

    private struct Purpose: Identifiable {
        let format: ExportFormat
        let icon: String
        let title: String
        let detail: String
        /// Why it cannot be made from this scan, or nil when it can.
        let missing: String?
        var id: String { format.rawValue }
    }

    private func purposes(_ available: Set<ExportFormat>, dir: URL) -> [Purpose] {
        let elements = BoxElement.layout(in: dir)?.isEmpty == false
        let noElements: String
        switch scan.kind {
        case .object: noElements = "Not for an Object scan."
        case .dense: noElements = "A Detailed scan does not draw walls. Make a Room scan for this, or add walls and beams by hand in Elements and dimensions."
        case .room: noElements = "No walls in this scan. Add them in Elements and dimensions."
        }
        let noPoints = "This scan has no points. It was not saved completely."
        // A round that did not fit leaves the surface unchecked. It is then only under "Not checked".
        let noSurface = available.contains(.unreviewedOBJ)
            ? "A part of this scan did not fit, so its 3D surface is not checked. Look under Show all file types, Not checked."
            : "This scan has no 3D surface."
        let apple: ExportFormat = available.contains(.usdzModel) && ScanArea.region(in: dir) == nil ? .usdzModel : .usdzMesh
        func item(_ f: ExportFormat, _ icon: String, _ title: String, _ detail: String, _ missing: String, needs: Bool = true) -> Purpose {
            Purpose(format: f, icon: icon, title: title, detail: detail, missing: available.contains(f) && needs ? nil : missing)
        }
        return [item(.pdf, "doc.text", "Report for my client", "PDF with your logo and the accuracy", ""),
                item(.dxf, "square.split.bottomrightquarter", "Floor plan for AutoCAD", "DXF", noElements, needs: elements),
                item(.ifc, "building.2", "Model for Revit or ArchiCAD", "IFC", noElements, needs: elements),
                item(.tables, "tablecells", "Lists of rooms and elements", "Excel", noElements, needs: elements),
                item(.e57, "circle.grid.3x3", "Point cloud for ReCap or CloudCompare", "E57", noPoints),
                item(.obj, "cube", "3D model for Blender or Rhino", "OBJ", noSurface),
                item(apple, "iphone", "3D model for iPhone or Mac", "USDZ", noSurface),
                item(.stl, "cube.transparent", "3D printing", "STL", noSurface)]
    }

    var body: some View {
        let dir = store.url(for: scan, in: project)
        // Apple's model is one piece that cannot be cut, so it is not offered while a scan area is set.
        let hasArea = ScanArea.region(in: dir) != nil
        let available = ExportFormat.allCases.filter { $0.isAvailable(in: dir) && !(hasArea && $0 == .usdzModel) }
        let purposes = purposes(Set(available), dir: dir)
        // Without the full list, only what is visible on the screen is exported.
        let possible = showAll ? available : purposes.filter { $0.missing == nil }.map(\.format)
        let count = selected.intersection(possible).count
        ScrollViewReader { reader in
            List {
                if !files.isEmpty || !errors.isEmpty { results }
                if hasArea {
                    Notice(ScanArea.isUnreadable(in: dir) ? ScanArea.unreadable
                           : "A scan area is set. The files leave out what lies outside it. To change that, open the 3D view and choose Area."
                           + (ReportBuilder.edgeLine(in: dir).map { " " + $0 } ?? ""))
                        .premiumRow(separator: .hidden)
                }
                Section {
                    ForEach(purposes) { p in
                        row(p.format, icon: p.icon, title: p.title, detail: p.missing ?? p.detail, enabled: p.missing == nil)
                    }
                    if selected.contains(.pdf), let warning = reportWarning { Notice(warning).premiumRow(separator: .hidden) }
                    Text("The report uses the logo and details from your Profile.").font(.footnote).foregroundStyle(Theme.sub).premiumRow(separator: .hidden)
                    Button("Which file do I need?", systemImage: "questionmark.circle") { help = true }.buttonStyle(.secondaryAction).premiumRow(separator: .hidden)
                } header: { SectionTitle("What do you need?") }
                Toggle(isOn: $showAll.animation()) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Show all file types").font(.body.weight(.medium))
                        Text("LAS, PTS, PLY, GLB, CSV, JSON and more").font(.footnote).foregroundStyle(Theme.sub)
                    }
                }
                .toggleStyle(SquareToggleStyle()).premiumRow(separator: .hidden)
                if showAll { allTypes(available) }
                if available.count <= 2 {
                    Notice("Only reports can be made: this scan has no points and no 3D surface. Scan again and save it at the end.").premiumRow(separator: .hidden)
                }
                Text("The files are also in the Files app: On My iPhone, AsBuilt, Projects, your project, Scans, the date of the scan, Exports.")
                    .font(.footnote).foregroundStyle(Theme.sub).premiumRow(separator: .hidden)
            }
            .premiumList()
            .onChange(of: busy) { _, now in
                guard !now, let first = files.isEmpty ? errors.first : "files" else { return }
                // One turn later, when the list has the new rows.
                Task { @MainActor in withAnimation { reader.scrollTo(first, anchor: .top) } }
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button { run(possible, dir: dir) } label: {
                HStack {
                    if busy { ProgressView() }
                    Text(busy ? "Making the files…" : count == 0 ? "Choose what you need" : "Make \(count) \(count == 1 ? "file" : "files")")
                }
            }
            .buttonStyle(.primaryAction)
            .disabled(busy || count == 0)
            .padding(.horizontal, 20).padding(.vertical, 10)
            .background(Theme.bg)
            .overlay(alignment: .top) { Theme.line.frame(height: 1) }
        }
        .navigationTitle("Export and share")
        .sheet(isPresented: $help) { HelpView(start: .files) }
        .sheet(item: $preview) { QuickLookView(url: $0.url).ignoresSafeArea() }
        .sheet(isPresented: $shareFiles) { ShareSheet(items: files.map { $0 as Any }) }
    }

    /// What the report will say when the scan is not checked well enough. The rules are those of the report.
    private var reportWarning: String? {
        let check = store.checkup(for: scan, in: project), refs = store.references(for: project)
        switch CheckStatus.of(check, refs) {
        case .notChecked: return "This scan is not checked yet. The report will say that its accuracy is not known. Use Check the accuracy first."
        case .hold: return "Some distances do not match. The report will say so and give no accuracy."
        case .preliminary: return "The check is not complete, so the report gives no accuracy. To change that: \(CheckStatus.missing(check, refs).joined(separator: ", "))."
        case .checked: return nil
        }
    }

    // MARK: Parts

    @ViewBuilder private var results: some View {
        if !files.isEmpty {
            Section {
                Button { shareFiles = true } label: { Label(files.count == 1 ? "Share it" : "Share all", systemImage: "square.and.arrow.up") }
                    .buttonStyle(.primaryAction).premiumRow(separator: .hidden).id("files")
                ForEach(files, id: \.self) { u in
                    HStack {
                        Button { preview = PreviewItem(url: u) } label: {
                            RowLabel(icon: "doc", title: u.lastPathComponent, detail: size(u)).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        ShareLink(item: u) { Image(systemName: "square.and.arrow.up").foregroundStyle(Theme.ink).frame(width: 44, height: 44) }
                            .accessibilityLabel("Share \(u.lastPathComponent)")
                    }
                    .buttonStyle(.borderless).premiumRow()
                }
            } header: { SectionTitle("\(files.count) \(files.count == 1 ? "file" : "files") ready") }
        }
        if !errors.isEmpty {
            Section {
                ForEach(errors, id: \.self) { Text($0).font(.footnote).foregroundStyle(Theme.redText).premiumRow() }
            } header: { SectionTitle("Could not be made") }
        }
    }

    private func allTypes(_ available: [ExportFormat]) -> some View {
        ForEach(["Report", "BIM / CAD", "Point cloud", "Mesh / model", "Unreviewed capture"], id: \.self) { g in
            let items = available.filter { $0.group == g }
            if !items.isEmpty {
                Section {
                    if g == "Unreviewed capture" {
                        Notice("These files also contain parts that did not fit and were not checked. Use them only to look for the problem.").premiumRow(separator: .hidden)
                    }
                    ForEach(items) { f in
                        let parts = f.title.components(separatedBy: " · ")
                        row(f, icon: nil, title: parts[0], detail: parts.count > 1 ? parts[1] : nil, enabled: true)
                    }
                } header: { SectionTitle(Self.groupTitle(g)) }
            }
        }
    }

    private static func groupTitle(_ group: String) -> String {
        switch group {
        case "Report": return "Reports"
        case "BIM / CAD": return "Plan and building model"
        case "Mesh / model": return "3D surface"
        case "Unreviewed capture": return "Not checked"
        default: return group
        }
    }

    private func row(_ f: ExportFormat, icon: String?, title: String, detail: String?, enabled: Bool) -> some View {
        let on = enabled && selected.contains(f)
        return Button { if on { selected.remove(f) } else { selected.insert(f) } } label: {
            HStack(spacing: 14) {
                if let icon { Image(systemName: icon).font(.system(size: 19)).foregroundStyle(enabled ? Theme.ink : Theme.sub).frame(width: 26).accessibilityHidden(true) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.medium)).foregroundStyle(enabled ? Theme.ink : Theme.sub)
                    if let detail { Text(detail).font(.footnote).foregroundStyle(Theme.sub) }
                }
                Spacer()
                if enabled {
                    ZStack {
                        RoundedRectangle(cornerRadius: 3).strokeBorder(on ? Theme.ink : Theme.sub, lineWidth: 1.5)
                        if on { Rectangle().fill(Theme.red).frame(width: 12, height: 12) }
                    }
                    .frame(width: 22, height: 22)
                }
            }
            .frame(minHeight: 48).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled).accessibilityAddTraits(on ? .isSelected : []).premiumRow()
    }

    private func size(_ u: URL) -> String {
        let b = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(b), countStyle: .file)
    }

    private func run(_ possible: [ExportFormat], dir: URL) {
        busy = true
        errors = []
        files = []
        let formats = possible.filter(selected.contains)
        let project = store.current(project), scan = store.current(scan, in: project)
        let refs = store.references(for: project)
        var check = store.checkup(for: scan, in: project)
        // The measured distances may have changed since this check was saved.
        if var c = check, !c.matches.isEmpty, c.grade(with: refs) { store.save(c, for: scan, in: project); check = c }
        let ctx = ReportContext(projectName: project.name, scan: scan, references: refs, checkup: check, scanDir: dir, branding: profile.branding)
        Task { @MainActor in
            do {
                let r = try await Task.detached { try Exporter.export(formats, scanDir: dir, context: ctx) }.value
                files = r.urls
                errors = r.errors
            } catch {
                errors = [error.localizedDescription]
            }
            busy = false
        }
    }
}
