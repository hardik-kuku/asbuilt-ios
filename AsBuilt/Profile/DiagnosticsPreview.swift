import SwiftUI

/// Shows exactly what is in the diagnostics files before anything can leave the iPhone.
struct DiagnosticsPreview: View {
    let files: [URL]
    @Environment(\.dismiss) private var dismiss
    @State private var texts: [(name: String, size: Int, text: String)] = []
    @State private var sharing: SharedFiles?

    /// Long logs would make the screen slow. The files themselves are complete and can be opened from the share sheet.
    private static let shownBytes = 20_000

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("This is what the files contain. Look through them, then share them yourself. Nothing is sent before that.")
                        .font(.footnote).foregroundStyle(Theme.sub)
                    ForEach(texts, id: \.name) { file in
                        SectionTitle(file.name, detail: ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file))
                        if file.size > Self.shownBytes { Text("Only the newest part is shown here.").font(.footnote).foregroundStyle(Theme.sub) }
                        Text(file.text).font(.system(.caption2, design: .monospaced)).foregroundStyle(Theme.ink)
                    }
                    if texts.isEmpty { Text("There is nothing to share yet.").foregroundStyle(Theme.sub) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.vertical, 12)
            }
            .background(Theme.bg)
            .navigationTitle("Diagnostics").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) { Button("Share") { sharing = SharedFiles(urls: files) }.disabled(files.isEmpty) }
            }
        }
        .onAppear {
            guard texts.isEmpty else { return }
            texts = files.compactMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return (name: url.lastPathComponent, size: data.count, text: String(decoding: data.suffix(Self.shownBytes), as: UTF8.self))
            }
        }
        .sheet(item: $sharing) { ShareSheet(items: $0.urls) }
    }
}
