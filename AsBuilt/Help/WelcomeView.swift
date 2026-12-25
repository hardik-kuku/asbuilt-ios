import SwiftUI

/// Shown once, before the first project.
struct WelcomeView: View {
    let start: () -> Void
    @AppStorage("measurementUnits") private var units = "both"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Image("EnhceptLogo").resizable().scaledToFit().frame(height: 26).accessibilityLabel("Enhcept").padding(.top, 28)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Measure a real building with your iPhone").font(.largeTitle.bold()).foregroundStyle(Theme.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text("Three steps, no account needed.").foregroundStyle(Theme.sub)
                }
                VStack(alignment: .leading, spacing: 18) {
                    card("viewfinder", "1. Scan", "Walk slowly through the room with the camera on.")
                    card("checkmark.circle", "2. Check", "Add 3 distances you measured by hand to your project. The app compares them with the scan and estimates its error.")
                    card("square.and.arrow.up", "3. Share", "Send a report, a plan for AutoCAD, a model for Revit or a 3D file.")
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Which units do you use?").font(.headline).foregroundStyle(Theme.ink)
                    ChoiceBar(label: "Units", options: [("metric", "Metric"), ("imperial", "Imperial"), ("both", "Both")], selection: $units)
                    Text("You can change this in Profile. Accuracy results, reports and plans are always in millimetres and metres.").font(.footnote).foregroundStyle(Theme.sub)
                }
                if !DeviceInfo.hasLiDAR {
                    Notice("This iPhone has no LiDAR sensor. Scanning needs an iPhone Pro (12 Pro or newer).")
                }
                Text("At the first scan the iPhone asks to use the camera. Tap Allow. Your scans stay on this iPhone until you share them.")
                    .font(.footnote).foregroundStyle(Theme.sub)
            }
            .padding(.horizontal, 20).padding(.bottom, 20)
        }
        .safeAreaInset(edge: .bottom) {
            Button("Start", action: start).buttonStyle(.primaryAction)
                .padding(.horizontal, 20).padding(.vertical, 10).background(Theme.bg)
                .overlay(alignment: .top) { Theme.line.frame(height: 1) }
        }
        .background(Theme.bg)
        .tint(Theme.primary)
    }

    private func card(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: icon).font(.system(size: 24)).foregroundStyle(Theme.ink).frame(width: 34).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title3.bold()).foregroundStyle(Theme.ink)
                Text(text).foregroundStyle(Theme.sub)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
