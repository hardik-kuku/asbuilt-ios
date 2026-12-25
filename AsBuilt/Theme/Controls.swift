import SwiftUI
import UIKit

struct PrimaryButtonStyle: ButtonStyle {
    var fill = true
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(enabled ? Theme.onPrimary : Theme.sub)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .frame(maxWidth: fill ? .infinity : nil, minHeight: fill ? 50 : 44)
            .background(enabled ? Theme.primary : Theme.panel, in: RoundedRectangle(cornerRadius: Theme.radius))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    var fill = true
    /// A selected choice is shown filled.
    var selected = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(selected ? Theme.onPrimary : enabled ? Theme.ink : Theme.sub)
            .padding(.horizontal, fill ? 8 : 14).padding(.vertical, 8)
            .frame(maxWidth: fill ? .infinity : nil, minHeight: 44)
            .background(selected ? Theme.primary : Theme.bg, in: RoundedRectangle(cornerRadius: Theme.radius))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(selected ? Color.clear : Theme.line))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var primaryAction: PrimaryButtonStyle { PrimaryButtonStyle() }
    static var primaryCompact: PrimaryButtonStyle { PrimaryButtonStyle(fill: false) }
}

extension ButtonStyle where Self == SecondaryButtonStyle {
    static var secondaryAction: SecondaryButtonStyle { SecondaryButtonStyle() }
    static var secondaryCompact: SecondaryButtonStyle { SecondaryButtonStyle(fill: false) }
}

/// Square switch that echoes the logo: the red square moves to the right when on.
struct SquareToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 12) {
                configuration.label.foregroundStyle(Theme.ink)
                Spacer(minLength: 8)
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(configuration.isOn ? Theme.primary : Theme.panel)
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(configuration.isOn ? Color.clear : Theme.sub))
                    RoundedRectangle(cornerRadius: 2)
                        .fill(configuration.isOn ? Theme.red : Theme.sub)
                        .frame(width: 18, height: 18).padding(4)
                }
                .frame(width: 46, height: 26)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

/// Row of choices with the current one filled.
struct ChoiceBar<Value: Hashable>: View {
    let label: String
    let options: [(Value, String)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 8) {
            ForEach(options, id: \.0) { value, title in
                Button { selection = value } label: { Text(title).lineLimit(1).minimumScaleFactor(0.7) }
                    .buttonStyle(SecondaryButtonStyle(selected: selection == value))
                    .accessibilityAddTraits(selection == value ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

struct SectionTitle: View {
    let title: String
    var detail: String? = nil

    init(_ title: String, detail: String? = nil) { self.title = title; self.detail = detail }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.headline).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
            Spacer()
            if let detail { Text(detail).font(.footnote).foregroundStyle(Theme.sub) }
        }
        .textCase(nil)
        .padding(.top, 10).padding(.bottom, 4)
    }
}

/// Figures side by side between two hairlines.
struct StatRow: View {
    let items: [(value: String, label: String)]

    init(_ items: [(value: String, label: String)]) { self.items = items }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.value).font(.title3.bold().monospacedDigit()).tracking(-0.4)
                        .foregroundStyle(Theme.ink).lineLimit(1).minimumScaleFactor(0.6)
                    Text(item.label).font(.caption).foregroundStyle(Theme.sub)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, 12)
        .overlay(alignment: .top) { Theme.line.frame(height: 1) }
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
    }
}

/// Icon, title and one line of detail, used by every list row.
struct RowLabel: View {
    let icon: String
    let title: String
    var detail: String? = nil

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 19)).foregroundStyle(Theme.ink).frame(width: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(Theme.ink)
                if let detail { Text(detail).font(.footnote).foregroundStyle(Theme.sub) }
            }
        }
        .padding(.vertical, 5)
    }
}

struct Notice: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
            Text(text).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.footnote).foregroundStyle(Theme.warnText)
        .padding(12)
        .background(Theme.warnBG, in: RoundedRectangle(cornerRadius: Theme.radius))
    }
}

/// Labelled text field on a light panel.
struct FieldBox: View {
    let label: String
    var prompt = ""
    @Binding var text: String
    var keyboard: UIKeyboardType = .default
    var content: UITextContentType? = nil
    /// A name: Return ends the entry instead of starting a new line.
    var oneLine = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.footnote).foregroundStyle(Theme.sub).accessibilityHidden(true)
            TextField("", text: $text, prompt: Text(prompt).foregroundStyle(Theme.sub), axis: keyboard == .default && !oneLine ? .vertical : .horizontal)
                .keyboardType(keyboard).textContentType(content)
                .textInputAutocapitalization(keyboard == .emailAddress ? .never : .words)
                .autocorrectionDisabled()
                .foregroundStyle(Theme.ink)
                .fieldPanel()
                .accessibilityLabel(label)
        }
    }
}

extension View {
    func fieldPanel() -> some View {
        padding(.horizontal, 12).padding(.vertical, 11).frame(minHeight: 46)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.radius))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.fieldLine))
    }

    /// Flat list with hairline rules on the page colour.
    func premiumList() -> some View {
        listStyle(.plain).scrollContentBackground(.hidden).background(Theme.bg)
            .environment(\.defaultMinListHeaderHeight, 0)
    }

    /// Row colours of the premium list.
    func premiumRow(separator: Visibility = .automatic, background: Color = Theme.bg) -> some View {
        listRowBackground(background).listRowSeparatorTint(Theme.line).listRowSeparator(separator)
            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
    }

    /// Solid panel used over the camera.
    func capturePanel() -> some View {
        padding(14).background(Theme.bg, in: RoundedRectangle(cornerRadius: 8))
    }
}
