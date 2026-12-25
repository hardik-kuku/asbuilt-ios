import SwiftUI

@main
struct AsBuiltApp: App {
    @StateObject private var store = ProjectStore()
    @StateObject private var profile = ProfileStore()
    @Environment(\.scenePhase) private var phase
    @AppStorage("welcomeSeen") private var welcomeSeen = false
    @State private var welcome = false
    /// Scans that were put back together at this start.
    @State private var recovered = 0

    var body: some Scene {
        WindowGroup {
            RootView()
            .environmentObject(store)
            .environmentObject(profile)
            .onAppear {
                Diagnostics.startSession(device: DeviceInfo.marketingName, model: DeviceInfo.modelIdentifier,
                                         ios: DeviceInfo.systemVersion, lidar: DeviceInfo.hasLiDAR)
                // Someone who already has projects knows the app.
                if !welcomeSeen, store.storageError == nil {
                    if store.projects.isEmpty { welcome = true } else { welcomeSeen = true }
                }
            }
            .task { recovered = await ScanRecovery.run(store) }
            .alert(recovered == 1 ? "1 scan was recovered" : "\(recovered) scans were recovered",
                   isPresented: Binding(get: { recovered > 0 }, set: { if !$0 { recovered = 0 } })) {
                Button("OK") { recovered = 0 }
            } message: { Text("The app closed before the scan was saved. Open it in its project and check that everything is there.") }
            .fullScreenCover(isPresented: $welcome) { WelcomeView { welcomeSeen = true; welcome = false } }
            .onChange(of: phase) { _, newPhase in
                switch newPhase {
                case .active: Diagnostics.phase("active")
                case .inactive: Diagnostics.phase("inactive")
                case .background: Diagnostics.phase("background")
                @unknown default: Diagnostics.phase("unknown")
                }
            }
            .alert("Project storage", isPresented: Binding(get: { store.storageError != nil }, set: { if !$0 { store.storageError = nil } })) {
                Button("OK") { store.storageError = nil }
            } message: { Text(store.storageError ?? "") }
        }
    }
}
