import SwiftUI

/// Short help in plain words. Opened from Profile, the export screen and the accuracy check.
struct HelpView: View {
    enum Topic: String, CaseIterable { case scan = "Scan", accuracy = "Accuracy", files = "Files", words = "Words", privacy = "Privacy" }

    @Environment(\.dismiss) private var dismiss
    @State private var topic: Topic

    init(start: Topic = .scan) { _topic = State(initialValue: start) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ChoiceBar(label: "Help topic", options: Topic.allCases.map { ($0, $0.rawValue) }, selection: $topic)
                    .padding(.horizontal, 20).padding(.vertical, 12)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        switch topic {
                        case .scan: scanning
                        case .accuracy: accuracy
                        case .files: files
                        case .words: words
                        case .privacy: privacy
                        }
                    }
                    .padding(.horizontal, 20).padding(.bottom, 24)
                }
                // Every topic starts at the top.
                .id(topic)
            }
            .background(Theme.bg)
            .navigationTitle("How it works").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    // MARK: Topics

    @ViewBuilder private var scanning: some View {
        SectionTitle("Which scan should I use?")
        ForEach([ScanKind.room, .dense, .object]) { RowLabel(icon: $0.icon, title: $0.title, detail: $0.subtitle) }
        SectionTitle("Before you scan")
        steps(["Turn on all lights and open the inside doors.",
               "Clean the camera and the LiDAR sensor on the back of the iPhone.",
               "Measure 3 to 5 distances by hand. You need them to check the scan."])
        SectionTitle("While you scan")
        steps(["Hold the iPhone with both hands and walk slowly.",
               "Stay 1 to 2 m from walls, beams and pipes. A Detailed scan records nothing farther away than 2 m (Fine), 3 m (Standard) or 4.5 m (Large). Choose this before you start.",
               "Look at every side. The app cannot know what the camera did not see.",
               "Finish at the place where you started.",
               "Glass, mirrors, water and shiny or black surfaces can be wrong or missing. Measure them by hand."])
        SectionTitle("To save the scan")
        word("Detailed scan", "Tap Finish.")
        word("Room scan", "Tap Done, look at the room, then tap Save.")
        word("Object scan", "Tap Build the model and keep the app open until it is ready.")
        SectionTitle("After the scan")
        steps(["Open it in 3D and look for holes. You cannot add to a saved scan. If something is missing, scan again.",
               "Check the accuracy with your distances.", "Export and share."])
        Notice("Scan one room or area at a time. Do not use a scan alone for work where a wrong size is dangerous or expensive.")
    }

    @ViewBuilder private var accuracy: some View {
        paragraph("A scan can look perfect and still have a wrong size. So the app compares it with distances you measured by hand.")
        SectionTitle("How to check")
        steps(["Measure at least 3 distances by hand. 5 are better. Use long and short ones, in different directions.",
               "Open the scan, then Check the accuracy.",
               "For each distance, tap in 3D the two places where you measured."])
        SectionTitle("What the numbers mean")
        word("Estimated error", "About how wrong a distance in this scan is. Most distances are better, a few can be worse. It comes only from the distances you checked, so check more of them, in all parts of the scan. With fewer than 3 the app gives no estimate.")
        word("Average", "Plus means the scan is too big. Minus means it is too small.")
        word("Typical", "The usual size of the difference.")
        word("Largest", "The biggest difference that was found.")
        word("Between rounds", "How much the scan rounds differ from each other.")
        word("5–15 mm, LOA30", "The range the estimated error falls in. LOA is a scale used by surveyors: LOA10 is over 50 mm, LOA20 is 15–50 mm, LOA30 is 5–15 mm, LOA40 is 1–5 mm.")
        word("Check again", "Some numbers do not match. The reason is often a wrong unit, a wrong place or a scan that moved. Measure again before you use the scan.")
        Notice("This is an estimate, not a certificate. For legal or structural work, ask a surveyor.")
    }

    @ViewBuilder private var files: some View {
        word("PDF", "A report to read and print, with your logo, the plan and the accuracy.")
        word("DXF", "A flat floor plan for AutoCAD and other drawing apps.")
        word("IFC", "A building model for Revit and ArchiCAD. A Room scan finds walls, doors and windows. You add beams and columns by hand.")
        word("E57, LAS, PTS, PLY", "Point clouds: very many points that show the surfaces. For ReCap, Civil 3D and CloudCompare. In an Object scan the points come from the 3D model.")
        word("OBJ, GLB", "A 3D surface for Blender, Rhino and 3ds Max. GLB also opens in a web viewer.")
        word("USDZ", "A 3D model that opens on an iPhone, iPad or Mac without another app.")
        word("STL", "A 3D surface in millimetres, for 3D printing.")
        paragraph("DXF and IFC show only the walls, beams and other parts in Elements and dimensions. Check that list before you export. The scan sees only the room side of a wall. Its thickness is counted as 10 cm until you type the real one.")
    }

    @ViewBuilder private var words: some View {
        word("LiDAR", "The sensor on the back of an iPhone Pro that measures distance with light.")
        word("Point cloud", "Many small measured points that together show the room.")
        word("Element", "One building part, for example a wall, door, beam or column. In the 3D view, choose Elements and tap one to change or delete it. The scan itself does not change.")
        word("Round", "One walk around the same place. A second round from another side fills holes.")
        word("Part to check", "A piece of a later round that does not fit the first one. You decide: add it or leave it out.")
        word("Leave out", "The piece is not used in the model or the normal files. Only the files under Not checked still have it. The original scan data stays on the iPhone.")
        word("Section", "A cut through the 3D scan, so you can look inside.")
        word("As-built", "How the building really is, not how it was drawn.")
    }

    @ViewBuilder private var privacy: some View {
        paragraph("AsBuilt has no account, no advertising and no tracking. It does not send anything over the internet by itself.")
        SectionTitle("What is stored on this iPhone")
        word("Projects", "Scans, the photos of an Object scan, your distances, project names, addresses, clients, notes and exported files.")
        word("Profile", "Your name, company, contact details and logo. They are printed on PDF reports when you switch that on.")
        word("Diagnostics", "App events, errors, sizes and settings. Before sharing, the app takes out names, typed text and positions.")
        SectionTitle("What the app uses")
        word("Camera and LiDAR", "To scan and to measure. Only while a scan or measuring screen is open.")
        word("Bluetooth", "Only to read your laser meter.")
        SectionTitle("When something leaves the iPhone")
        paragraph("Only when you share or save a file yourself. The person or app that gets it can then see what is in it. If iCloud Backup is on, Apple's backup of your iPhone can also contain your projects.")
        SectionTitle("How to delete it")
        paragraph("Delete a scan or project in its list. Deleting the app deletes everything in it. Files you shared before are not deleted.")
        SectionTitle("Keep a copy")
        paragraph("Open a project, tap the three dots, then Back up project. To bring it back, open the ZIP file once in the Files app. Then tap the arrows at the top of Projects, Add a backup, and choose the folder that was made.")
    }

    // MARK: Parts

    private func paragraph(_ text: String) -> some View { Text(text).foregroundStyle(Theme.sub) }

    private func steps(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("\(i + 1)").font(.body.bold().monospacedDigit()).foregroundStyle(Theme.ink)
                    Text(line).foregroundStyle(Theme.sub)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func word(_ name: String, _ meaning: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.body.weight(.semibold)).foregroundStyle(Theme.ink)
            Text(meaning).foregroundStyle(Theme.sub)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
