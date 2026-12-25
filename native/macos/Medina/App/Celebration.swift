import SwiftUI
import AppKit

/// A moment worth marking: finishing a section or the whole course.
struct Celebration: Equatable, Identifiable {
    enum Kind: Equatable { case section, course }
    let id = UUID()
    let kind: Kind
    let title: String
    let detail: String
}

/// Top-centered toast with a short confetti burst. Confetti is skipped when
/// Reduce Motion is on; the toast dismisses itself after a few seconds.
struct CelebrationOverlay: View {
    let celebration: Celebration
    let onDismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        ZStack(alignment: .top) {
            if !reduceMotion {
                ConfettiBurst(seed: celebration.id.hashValue, intense: celebration.kind == .course)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            toast
                .padding(.top, 18)
                .scaleEffect(appeared ? 1 : 0.9)
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared ? 0 : -16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            withAnimation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.7)) { appeared = true }
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: "\(celebration.title). \(celebration.detail)",
                                            .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        .task(id: celebration.id) {
            try? await Task.sleep(for: .seconds(celebration.kind == .course ? 6 : 4))
            onDismiss()
        }
    }

    private var iconColor: Color {
        celebration.kind == .course ? Theme.accentColor : Theme.doneColor
    }

    private var toastIcon: some View {
        ZStack {
            Circle().fill(Theme.doneColor.opacity(0.18))
            Image(systemName: celebration.kind == .course ? "trophy.fill" : "checkmark.seal.fill")
                .font(.system(size: 19, weight: .semibold))
                .foregroundColor(iconColor)
                .symbolEffect(.bounce, value: appeared)
        }
        .frame(width: 40, height: 40)
    }

    private var toastTitle: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(celebration.title)
                .font(Theme.display(16, .semibold))
                .lineLimit(1)
            Text(celebration.detail)
                .font(Theme.body(12))
                .foregroundColor(Theme.secondaryText)
                .lineLimit(2)
        }
        .frame(maxWidth: 360, alignment: .leading)
    }

    private var dismissButton: some View {
        Button(action: onDismiss) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(Theme.secondaryText)
                .frame(width: 22, height: 22)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss")
    }

    private var toast: some View {
        HStack(spacing: 14) {
            toastIcon
            toastTitle
            dismissButton
        }
        .padding(.leading, 12)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.hairline))
        .shadow(color: Theme.mediaSurface.opacity(0.18), radius: 20, y: 8)
    }

}

/// Deterministic particle burst drawn with Canvas; runs once for ~2.4 s.
private struct ConfettiBurst: View {
    let seed: Int
    let intense: Bool
    @State private var start = Date()

    private struct Particle {
        let x: Double, vx: Double, vy: Double, spin: Double, size: Double, hue: Int, delay: Double
    }

    private var particles: [Particle] {
        var rng = SplitMix(seed: UInt64(bitPattern: Int64(seed)))
        return (0..<(intense ? 140 : 70)).map { _ in
            Particle(x: rng.next(0.25, 0.75), vx: rng.next(-0.35, 0.35), vy: rng.next(-0.9, -0.35),
                     spin: rng.next(-8, 8), size: rng.next(5, 10), hue: Int(rng.next(0, 5)), delay: rng.next(0, 0.25))
        }
    }

    private static let palette: [Color] = [
        Color(red: 0.42, green: 0.62, blue: 0.47), Color(red: 0.86, green: 0.66, blue: 0.24),
        Color(red: 0.80, green: 0.45, blue: 0.36), Color(red: 0.42, green: 0.55, blue: 0.72),
        Color(red: 0.93, green: 0.89, blue: 0.80),
    ]

    var body: some View {
        let particles = particles
        TimelineView(.animation) { context in
            Canvas { ctx, size in
                let t = context.date.timeIntervalSince(start)
                guard t < 2.6 else { return }
                for p in particles {
                    let lt = max(0, t - p.delay)
                    guard lt > 0 else { continue }
                    // Launch upward from the toast, then fall under gravity.
                    let x = p.x * size.width + p.vx * size.width * lt
                    let y = 40 + (p.vy * 520 * lt + 0.5 * 900 * lt * lt)
                    guard y < size.height + 20 else { continue }
                    let fade = max(0, min(1, (2.6 - t) / 0.8))
                    var c = ctx
                    c.opacity = fade
                    c.translateBy(x: x, y: y)
                    c.rotate(by: .radians(p.spin * lt))
                    let rect = CGRect(x: -p.size / 2, y: -p.size / 4, width: p.size, height: p.size / 2)
                    c.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(Self.palette[p.hue % Self.palette.count]))
                }
            }
        }
        .onAppear { start = Date() }
    }
}

private struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next(_ lo: Double, _ hi: Double) -> Double {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z ^= z >> 31
        return lo + (hi - lo) * Double(z >> 11) / Double(1 << 53)
    }
}
