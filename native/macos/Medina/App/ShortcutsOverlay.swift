import SwiftUI

extension Notification.Name {
    static let medinaToggleShortcuts = Notification.Name("medina.toggleShortcuts")
}

/// A frosted cheat sheet of every keyboard shortcut, toggled with ⌘/.
struct ShortcutsOverlay: View {
    let onDismiss: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    private struct Shortcut: Identifiable {
        let keys: [String]
        let action: String
        var id: String { action }
    }

    private let groups: [(title: String, symbol: String, items: [Shortcut])] = [
        ("Playback", "play.rectangle", [
            Shortcut(keys: ["Space"], action: "Play or pause"),
            Shortcut(keys: ["←"], action: "Back 10 seconds"),
            Shortcut(keys: ["→"], action: "Forward 10 seconds"),
            Shortcut(keys: ["↑", "↓"], action: "Volume up / down"),
            Shortcut(keys: ["M"], action: "Mute or unmute"),
            Shortcut(keys: ["F"], action: "Toggle full screen"),
        ]),
        ("Lessons", "list.bullet.rectangle", [
            Shortcut(keys: ["⌘", "←"], action: "Previous lesson"),
            Shortcut(keys: ["⌘", "→"], action: "Next lesson"),
            Shortcut(keys: ["Return"], action: "Start or resume"),
            Shortcut(keys: ["Esc"], action: "Cancel up next"),
        ]),
        ("Navigation", "sidebar.left", [
            Shortcut(keys: ["⌘", "F"], action: "Search"),
            Shortcut(keys: ["⌘", "["], action: "Back to library"),
            Shortcut(keys: ["⌃", "⌘", "S"], action: "Toggle sidebar"),
            Shortcut(keys: ["⌘", ","], action: "Settings"),
            Shortcut(keys: ["⌘", "/"], action: "Show this overlay"),
        ]),
    ]

    var body: some View {
        ZStack {
            Theme.mediaSurface.opacity(scheme == .dark ? 0.45 : 0.22)
                .ignoresSafeArea()
                .onTapGesture(perform: onDismiss)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Keyboard shortcuts")
                            .font(Theme.display(22, .semibold))
                            .accessibilityAddTraits(.isHeader)
                        Text("Learn without reaching for the mouse.")
                            .font(Theme.body(12))
                            .foregroundStyle(Theme.secondaryText)
                    }
                    Spacer()
                    Button("Done", action: onDismiss)
                        .buttonStyle(.borderedProminent)
                    .tint(Theme.accentColor)
                        .keyboardShortcut(.cancelAction)
                }
                HStack(alignment: .top, spacing: 28) {
                    ForEach(groups, id: \.title) { group in
                        VStack(alignment: .leading, spacing: 10) {
                            Label(group.title.uppercased(), systemImage: group.symbol)
                                .font(Theme.label(10))
                                .tracking(1.2)
                                .foregroundStyle(Theme.accentText)
                                .padding(.bottom, 2)
                            ForEach(group.items) { item in
                                HStack(spacing: 10) {
                                    Text(item.action)
                                        .font(Theme.body(12.5))
                                        .foregroundStyle(Theme.primaryText)
                                        .lineLimit(1)
                                    Spacer(minLength: 8)
                                    HStack(spacing: 3) {
                                        ForEach(item.keys, id: \.self) { KeyCap(label: $0) }
                                    }
                                }
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("\(item.action): \(item.keys.joined(separator: " "))")
                            }
                        }
                        .frame(width: 228)
                    }
                }
            }
            .padding(28)
            .fixedSize()
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.hairline))
            .shadow(color: Theme.mediaSurface.opacity(0.25), radius: 40, y: 18)
            .scaleEffect(appeared ? 1 : 0.96)
            .opacity(appeared ? 1 : 0)
            .padding(24)
        }
        .onAppear {
            withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86)) { appeared = true }
        }
    }
}

private struct KeyCap: View {
    let label: String
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Text(label)
            .font(Theme.body(11, .semibold))
            .foregroundStyle(Theme.secondaryText)
            .padding(.horizontal, label.count > 1 ? 7 : 0)
            .frame(minWidth: 22, minHeight: 22)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.hairline))
            .overlay(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Theme.hairline).frame(height: 1.5).padding(.horizontal, 2)
            }
    }
}
