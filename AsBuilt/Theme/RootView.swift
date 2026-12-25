import SwiftUI

enum AppTab: Hashable, CaseIterable {
    case projects, measure, profile
    var title: String {
        switch self {
        case .projects: return "Projects"
        case .measure: return "Measure"
        case .profile: return "Profile"
        }
    }
    var icon: String {
        switch self {
        case .projects: return "folder"
        case .measure: return "ruler"
        case .profile: return "person"
        }
    }
}

struct RootView: View {
    @State var tab: AppTab = .projects
    /// Project to open at launch.
    var openProject: ProjectRecord? = nil
    @State private var keyboard = false
    @AppStorage(Appearance.key) private var appearance = Appearance.automatic.rawValue

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $tab) {
                HomeView(path: openProject.map { [$0] } ?? []).toolbar(.hidden, for: .tabBar).tag(AppTab.projects)
                MarkedSpanView().tint(Theme.controlTint).toolbar(.hidden, for: .tabBar).tag(AppTab.measure)
                ProfileView().toolbar(.hidden, for: .tabBar).tag(AppTab.profile)
            }
            if !keyboard { bar }
        }
        .background(Theme.bg.ignoresSafeArea())
        .tint(Theme.primary)
        .onAppear { Theme.applyNavigationStyle(); applyAppearance() }
        .onChange(of: appearance) { _, _ in applyAppearance() }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboard = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboard = false }
    }

    private func applyAppearance() { (Appearance(rawValue: appearance) ?? .automatic).apply() }

    private var bar: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases, id: \.self) { item in
                Button { tab = item } label: { ToolLabel(icon: item.icon, title: item.title, selected: tab == item) }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(tab == item ? [.isSelected, .isButton] : .isButton)
            }
        }
        .padding(.top, 6)
        .background(Theme.bg.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Theme.line.frame(height: 1) }
    }
}

/// Icon and name with the logo's red square above the selected one (tab bar and 3D tools).
struct ToolLabel: View {
    let icon: String
    let title: String
    let selected: Bool

    var body: some View {
        VStack(spacing: 4) {
            Rectangle().fill(selected ? Theme.red : Color.clear).frame(width: 7, height: 7)
            Image(systemName: icon).font(.system(size: 19, weight: .regular)).frame(height: 23)
            Text(title).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(selected ? Theme.ink : Theme.sub)
        .frame(maxWidth: .infinity, minHeight: 52)
        .contentShape(Rectangle())
    }
}
