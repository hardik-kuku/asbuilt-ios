import SwiftUI
import AsBuiltCore

struct ScanDetailView: View {
    @EnvironmentObject var store: ProjectStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let project: ProjectRecord
    /// As it was when the screen opened; the body reads the saved record.
    let scan: ScanRecord
    @State private var name = ""
    @State private var technical = false
    @State private var notes = ""
    @State private var preview: PreviewItem?
    @State private var confirmDelete = false
    @State private var viewer = false
    @AppStorage("measurementUnits") private var units = "both"

    var body: some View {
        let _ = store.revision
        let scan = store.current(scan, in: project)
        let checkup = store.checkup(for: scan, in: project)
        let report = AccuracyReport(checkup, store.references(for: project))
        let dir = store.url(for: scan, in: project)
        let model = ["room.usdz", "model.usdz"].map { dir.appendingPathComponent($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
        let reviews = JSONIO.read([DenseIntegrator.PassReview].self, from: dir.appendingPathComponent("pass-review.json")) ?? []
        let hasCloud = FileManager.default.fileExists(atPath: dir.appendingPathComponent("fused.ply").path)
        List {
            Section {
                if hasCloud {
                    Button { viewer = true } label: {
                        ScanPicture(dir: dir, height: 210, token: store.revision)
                            .overlay(alignment: .bottomTrailing) {
                                Label("Open in 3D", systemImage: "rotate.3d").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.onPrimary)
                                    .padding(.horizontal, 14).frame(minHeight: 44)
                                    .background(Theme.primary, in: RoundedRectangle(cornerRadius: Theme.radius)).padding(10)
                            }
                    }
                    .buttonStyle(.plain).accessibilityLabel("Open in 3D: rotate, measure, section and layers")
                    .premiumRow(separator: .hidden)
                }
                StatRow([(report.shortText, "Estimated error"),
                         ("\(checkup?.result?.count ?? 0)", "Checked distances"),
                         (scan.pointCount.formatted(.number.notation(.compactName)), "Points")])
                    .premiumRow(separator: .hidden)
                NavigationLink { CheckupView(project: project, scan: scan) } label: {
                    HStack {
                        RowLabel(icon: "ruler", title: "Check the accuracy",
                                 detail: checkup?.result.map { "\($0.count) \($0.count == 1 ? "distance" : "distances") compared with your measurements" } ?? "Compare the scan with distances you measured by hand")
                        Spacer()
                        if checkup?.result != nil { GradeTag(report: report) }
                    }
                }
                .premiumRow()
                if scan.kind != .object {
                    NavigationLink { ElementReviewView(dir: dir) } label: {
                        RowLabel(icon: "square.split.bottomrightquarter", title: "Elements and dimensions", 
                                 detail: BoxElement.layout(in: dir)?.isEmpty == false ? "Walls, beams, columns and openings" : "None yet. Open to add walls or beams.")
                    }
                    .premiumRow()
                }
                if let model {
                    Button { preview = PreviewItem(url: model) } label: {
                        RowLabel(icon: "arkit", title: "View in AR", detail: "Place the model in front of you").frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).premiumRow()
                }
                NavigationLink { ExportView(project: project, scan: scan) } label: {
                    RowLabel(icon: "square.and.arrow.up", title: "Export and share", detail: "Report, plan, Revit model, points or 3D model")
                }
                .premiumRow()
            }
            if !reviews.isEmpty {
                Section {
                    if HeldReview.hasItems(in: dir, reviews: reviews) {
                        NavigationLink { HeldAreaReviewView(dir: dir) } label: {
                            RowLabel(icon: "square.stack.3d.up", title: "Review held parts", detail: "Align and merge, or keep out what did not match")
                        }
                        .premiumRow()
                    }
                    ForEach(reviews, id: \.number) { review in
                        let text = "Pass \(review.number) · \(review.message)\(review.overlap.map { " (\(Int($0 * 100))% sampled overlap)" } ?? "")"
                        Group {
                            if review.needsReview { Notice(text) } else { Text(text).font(.footnote).foregroundStyle(Theme.sub) }
                        }
                        .premiumRow(separator: .hidden)
                    }
                    if reviews.contains(where: { $0.needsReview }) {
                        Text("Held point clouds and the unreviewed mesh can be exported separately for alignment inspection. Review before accepting the survey.")
                            .font(.footnote).foregroundStyle(Theme.sub).premiumRow(separator: .hidden)
                    }
                } header: { SectionTitle("Repeat passes") }
            }
            Section {
                FieldBox(label: "Scan name", prompt: scan.kind == .object ? "For example, Water pump" : "For example, Office 2", text: $name, oneLine: true)
                    .onSubmit(saveTexts).premiumRow(separator: .hidden)
                FieldBox(label: "Notes", prompt: "Level, access, conditions…", text: $notes)
                    .onSubmit(saveTexts).premiumRow(separator: .hidden)
            } header: { SectionTitle("Name and notes") }
            Section {
                Button { technical.toggle() } label: {
                    HStack {
                        Text("Technical details").font(.body.weight(.medium))
                        Spacer()
                        Image(systemName: technical ? "chevron.up" : "chevron.down").font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(Theme.ink).frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityValue(technical ? "Open" : "Closed").premiumRow()
                if technical {
                Group {
                    row("Type", scan.kind.title)
                    row("Device", "\(scan.device) · iOS \(scan.iosVersion)")
                    row("Date", scan.createdAt.formatted(date: .abbreviated, time: .shortened))
                    row("Rounds", "\(scan.passCount)")
                    row("Points", scan.pointCount.formatted())
                    row("Triangles", scan.triangleCount.formatted())
                    if let v = scan.voxelSize { row("Point spacing", Fmt.measurement(v, units: units)) }
                    if let d = scan.maxDepth { row("Range limit", Fmt.measurement(d, units: units)) }
                }
                .premiumRow()
                }
                Button("Delete scan", role: .destructive) { confirmDelete = true }
                    .foregroundStyle(Theme.redText).frame(minHeight: 44).premiumRow(separator: .hidden)
            }
        }
        .premiumList()
        .fullScreenCover(isPresented: $viewer) { ScanViewer(dir: dir, kind: scan.kind, title: "3D view") }
        .navigationTitle(scan.title)
        .onAppear { name = scan.name ?? ""; notes = scan.notes }
        .onDisappear(perform: saveTexts)
        // Also when the app goes to the background, so that the text is not lost if iOS closes the app there.
        .onChange(of: phase) { _, now in if now != .active { saveTexts() } }
        .sheet(item: $preview) { QuickLookView(url: $0.url).ignoresSafeArea() }
        .confirmationDialog("Delete \"\(scan.title)\"?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if store.deleteScan(scan, in: project) { dismiss() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The scan, its accuracy check and its exported files are deleted from this iPhone. You cannot get them back.") }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k).foregroundStyle(Theme.sub); Spacer(); Text(v).foregroundStyle(Theme.ink).multilineTextAlignment(.trailing) }
    }

    private func saveTexts() { store.update(scan, in: project, name: name, notes: notes) }
}
