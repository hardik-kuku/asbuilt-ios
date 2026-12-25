import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct ProfileView: View {
    @EnvironmentObject private var projects: ProjectStore
    @EnvironmentObject private var store: ProfileStore
    @AppStorage(Appearance.key) private var appearance = Appearance.automatic.rawValue
    @AppStorage("measurementUnits") private var units = "both"
    @State private var slot = ProfileStore.LogoSlot.standard
    @State private var photo: PhotosPickerItem?
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var confirmRemove = false
    @State private var preview: PreviewItem?
    @State private var diagnostics: SharedFiles?
    @State private var help = false
    @State private var privacy = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    logoBlock
                    SectionTitle("You")
                    FieldBox(label: "Name", text: $store.profile.name, content: .name)
                    FieldBox(label: "Role", prompt: "For example, Architect", text: $store.profile.role, content: .jobTitle)
                    SectionTitle("Company")
                    FieldBox(label: "Company name", text: $store.profile.company, content: .organizationName)
                    FieldBox(label: "Phone", text: $store.profile.phone, keyboard: .phonePad, content: .telephoneNumber)
                    FieldBox(label: "Email", text: $store.profile.email, keyboard: .emailAddress, content: .emailAddress)
                    FieldBox(label: "Address", text: $store.profile.address, content: .fullStreetAddress)
                    FieldBox(label: "GST or registration number", prompt: "Optional", text: $store.profile.registration)
                    SectionTitle("On reports")
                    toggle("Logo and company details", "Top and bottom of every page", $store.profile.showBranding)
                    toggle("Prepared by", "Your name and role", $store.profile.showPreparedBy)
                    toggle("Watermark on plans", "Light logo behind the floor plan", $store.profile.planWatermark)
                    Button("Preview report", systemImage: "doc.text") { previewReport() }.buttonStyle(.secondaryAction)
                    SectionTitle("App")
                    ChoiceBar(label: "Appearance", options: Appearance.allCases.map { ($0.rawValue, $0.title) }, selection: $appearance)
                    ChoiceBar(label: "Units", options: [("metric", "Metric"), ("imperial", "Imperial"), ("both", "Both")], selection: $units)
                    Button("How it works", systemImage: "questionmark.circle") { help = true }.buttonStyle(.secondaryAction)
                    Button("Privacy", systemImage: "hand.raised") { privacy = true }.buttonStyle(.secondaryAction)
                    SectionTitle("Field test")
                    Button("Look at and share diagnostics", systemImage: "stethoscope") {
                        diagnostics = SharedFiles(urls: Diagnostics.prepareShare(projectsRoot: projects.root))
                    }
                    .buttonStyle(.secondaryAction)
                    Text("Records app events, errors, file sizes, settings and check results on this iPhone, also some sizes such as wall lengths. It has no photos, 3D scans, project names, addresses or clients. Nothing is sent unless you share it.")
                        .font(.footnote).foregroundStyle(Theme.sub)
                    Divider().overlay(Theme.line)
                    VStack(alignment: .leading, spacing: 4) {
                        Label(DeviceInfo.hasLiDAR ? "\(DeviceInfo.marketingName) · LiDAR ready" : "\(DeviceInfo.marketingName) · no LiDAR",
                              systemImage: DeviceInfo.hasLiDAR ? "checkmark.circle" : "exclamationmark.triangle")
                        Text("AsBuilt \(version). No account needed: your profile and scans stay on this iPhone until you share them.")
                    }
                    .font(.footnote).foregroundStyle(Theme.sub)
                }
                .padding(.horizontal, 20).padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.bg)
            .navigationTitle("Profile")
            .photosPicker(isPresented: $showPhotos, selection: $photo, matching: .images)
            .onChange(of: photo) { _, item in
                guard let item else { return }
                photo = nil
                Task { @MainActor in
                    if let data = try? await item.loadTransferable(type: Data.self) { store.setLogo(data, slot: slot) }
                    else { store.error = "Couldn't open that photo." }
                }
            }
            .fileImporter(isPresented: $showFiles, allowedContentTypes: [.png, .jpeg, .heic, .tiff]) { result in
                guard case .success(let url) = result else { return }
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) { store.setLogo(data, slot: slot) } else { store.error = "Couldn't open that file." }
            }
            .sheet(item: $preview) { QuickLookView(url: $0.url).ignoresSafeArea() }
            .sheet(isPresented: $help) { HelpView() }
            .sheet(isPresented: $privacy) { HelpView(start: .privacy) }
            .sheet(item: $diagnostics) { DiagnosticsPreview(files: $0.urls) }
            .alert("Profile", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
                Button("OK") { store.error = nil }
            } message: { Text(store.error ?? "") }
            .confirmationDialog("Remove your logo?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remove logo", role: .destructive) { store.removeLogos() }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Reports will use the Enhcept logo.") }
        }
    }

    private var logoBlock: some View {
        VStack(spacing: 10) {
            BrandLogo().frame(maxWidth: 230, maxHeight: 64).padding(24)
                .frame(maxWidth: .infinity)
                .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
                .accessibilityLabel(store.logo == nil ? "Enhcept logo" : "Your logo")
            HStack(spacing: 8) {
                logoMenu(store.logo == nil ? "Add your logo" : "Replace logo", .standard)
                if store.logo != nil { logoMenu(store.darkLogo == nil ? "Logo for black" : "Replace for black", .dark) }
            }
            if store.logo != nil {
                Button("Remove logo") { confirmRemove = true }.font(.footnote).foregroundStyle(Theme.redText).frame(minHeight: 32)
            }
        }
    }

    private func logoMenu(_ title: String, _ target: ProfileStore.LogoSlot) -> some View {
        Menu {
            Button("Choose from Photos", systemImage: "photo") { slot = target; showPhotos = true }
            Button("Choose from Files", systemImage: "folder") { slot = target; showFiles = true }
        } label: {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity, minHeight: 44)
                .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
        }
    }

    private func toggle(_ title: String, _ detail: String, _ value: Binding<Bool>) -> some View {
        Toggle(isOn: value) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(detail).font(.footnote).foregroundStyle(Theme.sub)
            }
        }
        .toggleStyle(SquareToggleStyle())
    }

    private var version: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "") (\(i?["CFBundleVersion"] as? String ?? ""))"
    }

    /// Shows the first page layout with an empty, clearly labelled example.
    private func previewReport() {
        let scan = ScanRecord(id: UUID(), kind: .dense, createdAt: Date(), folderName: "", device: DeviceInfo.marketingName,
                              deviceModel: DeviceInfo.modelIdentifier, iosVersion: DeviceInfo.systemVersion, passCount: 0, pointCount: 0,
                              triangleCount: 0, voxelSize: nil, maxDepth: nil, notes: "Example page. It contains no scan data.")
        let context = ReportContext(projectName: "Example report", scan: scan, references: FieldReferences(), checkup: nil, branding: store.branding)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Example report.pdf")
        do {
            try ReportBuilder.pdf(context).write(to: url, options: .atomic)
            preview = PreviewItem(url: url)
        } catch { store.error = "Couldn't make the preview: \(error.localizedDescription)" }
    }
}
