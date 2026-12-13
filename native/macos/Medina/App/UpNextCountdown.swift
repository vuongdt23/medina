import SwiftUI

/// Shown over the finished video while auto-next counts down. The ring drains
/// in real time; Return plays immediately, Escape stays on this lesson.
struct UpNextCountdown: View {
    let pending: LibraryModel.PendingAdvance
    let compact: Bool
    let onPlayNow: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                let remaining = max(0, pending.deadline.timeIntervalSince(context.date))
                let fraction = pending.seconds > 0 ? remaining / pending.seconds : 0
                ZStack {
                    Circle().stroke(.white.opacity(0.18), lineWidth: 3)
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(Theme.accentSoft, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(Int(remaining.rounded(.up)))")
                        .font(Theme.body(17, .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .contentTransition(.numericText(countsDown: true))
                }
                .frame(width: 46, height: 46)
                .accessibilityLabel("Next lesson starts in \(Int(remaining.rounded(.up))) seconds")
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("UP NEXT")
                    .font(Theme.label(10))
                    .tracking(1.4)
                    .foregroundStyle(Theme.accentSoft)
                Text(pending.title)
                    .font(Theme.display(compact ? 15 : 18, .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
            }
            .frame(maxWidth: compact ? 200 : 300, alignment: .leading)
            VStack(spacing: 8) {
                Button(action: onPlayNow) { Label("Play now", systemImage: "play.fill") }
                    .buttonStyle(AccentButtonStyle())
                    .keyboardShortcut(.defaultAction)
                Button("Cancel", action: onCancel)
                    .buttonStyle(.plain)
                    .font(Theme.body(12, .medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.14)))
        .shadow(color: .black.opacity(0.45), radius: 24, y: 10)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
    }
}
