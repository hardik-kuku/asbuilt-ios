import SwiftUI
import UIKit

/// The user's own details for reports. Kept on this iPhone; there is no account.
struct UserProfile: Codable, Equatable, Sendable {
    var name = ""
    var role = ""
    var company = ""
    var phone = ""
    var email = ""
    var address = ""
    var registration = ""
    /// Logo and company details at the top of reports.
    var showBranding = true
    var showPreparedBy = true
    var planWatermark = false
}

/// What a report needs from the profile, safe to use off the main actor.
struct ReportBranding: Sendable {
    var profile = UserProfile()
    /// PNG of the user's logo; nil uses the Enhcept logo.
    var logo: Data?
}

@MainActor
final class ProfileStore: ObservableObject {
    enum LogoSlot: String { case standard = "logo", dark = "logo-dark" }

    @Published var profile = UserProfile() { didSet { if profile != oldValue { save() } } }
    @Published private(set) var logo: UIImage?
    @Published private(set) var darkLogo: UIImage?
    @Published var error: String?
    private let folder: URL
    private var loading = true

    init() {
        folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Profile", isDirectory: true)
        let file = folder.appendingPathComponent("profile.json")
        if let stored = JSONIO.read(UserProfile.self, from: file) { profile = stored }
        else if FileManager.default.fileExists(atPath: file.path) { error = "Your saved profile could not be read. Enter the details again." }
        logo = UIImage(contentsOfFile: url(.standard).path)
        darkLogo = UIImage(contentsOfFile: url(.dark).path)
        loading = false
    }

    var branding: ReportBranding { ReportBranding(profile: profile, logo: try? Data(contentsOf: url(.standard))) }

    private func url(_ slot: LogoSlot) -> URL { folder.appendingPathComponent("\(slot.rawValue).png") }

    private func save() {
        guard !loading else { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONIO.write(profile, to: folder.appendingPathComponent("profile.json"))
        } catch { self.error = "Couldn't save your profile: \(error.localizedDescription)" }
    }

    /// Stores a copy no larger than 1600 px, keeping its shape and transparency.
    func setLogo(_ data: Data, slot: LogoSlot) {
        guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else {
            error = "That file is not a picture this iPhone can read. Use PNG or JPG."
            return
        }
        let k = min(1, 1600 / max(image.size.width, image.size.height))
        let size = CGSize(width: max(1, (image.size.width * k).rounded()), height: max(1, (image.size.height * k).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let png = UIGraphicsImageRenderer(size: size, format: format).pngData { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: url(slot), options: .atomic)
            if slot == .standard { logo = UIImage(data: png) } else { darkLogo = UIImage(data: png) }
        } catch { self.error = "Couldn't save the logo: \(error.localizedDescription)" }
    }

    func removeLogos() {
        for slot in [LogoSlot.standard, .dark] where FileManager.default.fileExists(atPath: url(slot).path) {
            do { try FileManager.default.removeItem(at: url(slot)) }
            catch { self.error = "Couldn't remove the logo: \(error.localizedDescription)"; return }
        }
        logo = nil
        darkLogo = nil
    }
}

/// The user's logo, or Enhcept's until one is added.
struct BrandLogo: View {
    @EnvironmentObject private var store: ProfileStore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let logo = store.logo {
            if scheme == .dark, let dark = store.darkLogo { Image(uiImage: dark).resizable().scaledToFit() }
            else if scheme == .dark {
                // No version for dark backgrounds yet: keep the normal logo readable on white.
                Image(uiImage: logo).resizable().scaledToFit().padding(8).background(.white, in: RoundedRectangle(cornerRadius: 4))
            } else { Image(uiImage: logo).resizable().scaledToFit() }
        } else { Image("EnhceptLogo").resizable().scaledToFit() }
    }
}
