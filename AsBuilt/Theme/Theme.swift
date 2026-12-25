import SwiftUI
import UIKit

/// Enhcept colours for the White and Black looks. Every colour follows the current appearance.
enum Theme {
    static let bg = color(0xFFFFFF, 0x000000)
    static let panel = color(0xF3F4F8, 0x14151B)
    static let line = color(0xDFE2EB, 0x2A2C36)
    /// Edge of a field: easier to see outdoors than `line` (3:1 or more).
    static let fieldLine = color(0x868CA6, 0x6A6E80)
    static let ink = color(0x12163A, 0xFFFFFF)
    static let sub = color(0x5A6080, 0xA6AABB)
    static let primary = color(0x1F2557, 0xFFFFFF)
    static let onPrimary = color(0xFFFFFF, 0x12163A)
    /// The logo's red square: selected tab, record button, measured points. Never used for success.
    static let red = color(0xDA483B, 0xDA483B)
    static let redText = color(0xB5332A, 0xFF8378)
    static let warnText = color(0x8F5200, 0xF5B95C)
    static let warnBG = color(0xFBF1DF, 0x2A2010)
    static let scanBG = color(0xECEEF4, 0x0B0C11)
    static let dots = color(0x7D84A8, 0xC9CDDC)
    static let dotsLight = color(0xB9BED3, 0x6C7188)
    /// Tint for system controls whose label is always white.
    static let controlTint = color(0x1F2557, 0x5A66C4)

    static let radius: CGFloat = 6

    static func color(_ light: UInt32, _ dark: UInt32) -> Color { Color(uiColor: uiColor(light, dark)) }

    static func uiColor(_ light: UInt32, _ dark: UInt32) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? hex(dark) : hex(light) }
    }

    static func hex(_ v: UInt32) -> UIColor {
        UIColor(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }

    /// Bold, tightly set titles in the brand ink.
    @MainActor static func applyNavigationStyle() {
        let ink = uiColor(0x12163A, 0xFFFFFF)
        let bar = UINavigationBar.appearance()
        bar.largeTitleTextAttributes = [.foregroundColor: ink, .font: UIFont.systemFont(ofSize: 34, weight: .bold), .kern: -1.0]
        bar.titleTextAttributes = [.foregroundColor: ink, .font: UIFont.systemFont(ofSize: 17, weight: .semibold)]
    }
}

/// White, Black or Automatic (follows the iPhone setting). Stored in UserDefaults under `appearance`.
enum Appearance: String, CaseIterable, Identifiable {
    case white, black, automatic
    static let key = "appearance"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .white: return "White"
        case .black: return "Black"
        case .automatic: return "Automatic"
        }
    }

    /// Sets the style on the windows, so sheets and full-screen views follow as well.
    @MainActor func apply() {
        let style: UIUserInterfaceStyle = self == .white ? .light : self == .black ? .dark : .unspecified
        for scene in UIApplication.shared.connectedScenes {
            (scene as? UIWindowScene)?.windows.forEach { $0.overrideUserInterfaceStyle = style }
        }
    }
}
