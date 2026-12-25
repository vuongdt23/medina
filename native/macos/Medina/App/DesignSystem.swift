import SwiftUI
import AppKit

/// Centralized visual language for Medina: native typography, a mineral-green
/// accent, semantic AppKit surfaces, and explicit light/dark asset colors.
enum ColorThemePreset: String, CaseIterable, Identifiable {
    case forest
    case amber
    case plum
    case teal

    static let storageKey = "medinaColorTheme"
    static var selected: ColorThemePreset {
        ColorThemePreset(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? .forest
    }

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    private var assetPrefix: String {
        switch self {
        case .forest: "Medina"
        case .amber: "Amber"
        case .plum: "Plum"
        case .teal: "Teal"
        }
    }

    var accent: Color { Color("\(assetPrefix)Accent") }
    var accentText: Color { Color("\(assetPrefix)AccentText") }
    var accentSoft: Color { Color("\(assetPrefix)AccentSoft") }
    var selection: Color { Color("\(assetPrefix)Selection") }
    var primaryText: Color { Color("\(assetPrefix)PrimaryText") }
    var secondaryText: Color { Color("\(assetPrefix)SecondaryText") }
}

enum Theme {
    // MARK: Semantic palette
    /// Named asset colors provide explicit light/dark variants throughout the app.
    static var accent: Color { ColorThemePreset.selected.accent }
    static var accentColor: Color { ColorThemePreset.selected.accent }
    static var accentText: Color { ColorThemePreset.selected.accentText }
    static var accentSoft: Color { ColorThemePreset.selected.accentSoft }
    static var primaryText: Color { ColorThemePreset.selected.primaryText }
    static var secondaryText: Color { ColorThemePreset.selected.secondaryText }
    static let success = Color("MedinaSuccess")
    static let done = success
    static let doneColor = success
    static let doneText = Color("MedinaSuccessText")
    static let warning = Color(nsColor: .systemOrange)
    static let error = Color(nsColor: .systemRed)

    // MARK: Semantic surfaces
    /// AppKit system colors resolve against the current macOS appearance.
    static let canvas = Color(nsColor: .windowBackgroundColor)
    static let card = Color(nsColor: .controlBackgroundColor)
    static var cardSelected: Color { ColorThemePreset.selected.selection }
    static let hairline = Color(nsColor: .separatorColor)

    // Media controls sit over a deliberately dark video/artwork surface.
    static let mediaSurface = Color.black
    static let mediaText = Color.white
    static let mediaSecondary = Color.white.opacity(0.72)

    // MARK: Typography
    /// System typography for headings, body copy, and controls.
    static func display(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .default)
    }
    static func body(_ size: CGFloat, _ weight: Font.Weight = .regular,
                     relativeTo _: Font.TextStyle = .body) -> Font {
        .system(size: size, weight: weight, design: .default)
    }
    static func label(_ size: CGFloat = 10) -> Font {
        .system(size: size, weight: .semibold, design: .monospaced)
    }

    // MARK: Metrics
    static let cardRadius: CGFloat = 11
    static let cardPadding: CGFloat = 14
    static let gutter: CGFloat = 18

    // MARK: Printed map pigments
    /// Quiet, field-guide pigments used for generated course jackets.
    static let coverGradients: [[Color]] = [
        [Color(red: 0.38, green: 0.49, blue: 0.37), Color(red: 0.20, green: 0.32, blue: 0.26)], // pine
        [Color(red: 0.40, green: 0.53, blue: 0.54), Color(red: 0.22, green: 0.34, blue: 0.36)], // glacial
        [Color(red: 0.66, green: 0.53, blue: 0.34), Color(red: 0.43, green: 0.34, blue: 0.24)], // ochre
        [Color(red: 0.62, green: 0.42, blue: 0.33), Color(red: 0.40, green: 0.27, blue: 0.24)], // clay
        [Color(red: 0.46, green: 0.53, blue: 0.59), Color(red: 0.27, green: 0.35, blue: 0.42)], // slate
        [Color(red: 0.53, green: 0.52, blue: 0.39), Color(red: 0.34, green: 0.36, blue: 0.27)], // lichen
        [Color(red: 0.44, green: 0.53, blue: 0.47), Color(red: 0.26, green: 0.36, blue: 0.32)], // sea pine
        [Color(red: 0.63, green: 0.48, blue: 0.39), Color(red: 0.40, green: 0.31, blue: 0.28)], // sandstone
    ]

    /// Stable course pigment selection, independent of process hash randomization.
    static func coverIndex(for seed: String) -> Int {
        var hash: UInt64 = 1469598103934665603
        for byte in seed.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return Int(hash % UInt64(coverGradients.count))
    }
}

/// Fine contour lines give generated covers a restrained cartographic texture.
/// The path is deterministic per course, so jackets remain visually stable.
struct AtlasContourLines: View {
    let seed: String
    var color: Color = .white
    var opacity: Double = 0.24

    var body: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                guard size.width > 0, size.height > 0 else { return }
                var hash: UInt64 = 1469598103934665603
                for byte in seed.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
                let center = CGPoint(
                    x: size.width * (0.18 + CGFloat(hash % 58) / 100),
                    y: size.height * (0.12 + CGFloat((hash >> 8) % 70) / 100)
                )
                let scale = min(size.width, size.height)
                let phase = Double((hash >> 16) % 628) / 100
                let steps = 84
                for ring in 0..<13 {
                    let baseRadius = scale * (0.11 + CGFloat(ring) * 0.073)
                    var path = Path()
                    for step in 0...steps {
                        let angle = Double(step) / Double(steps) * .pi * 2
                        let wave = 1 + 0.075 * sin(angle * 3 + phase) + 0.035 * cos(angle * 5 - phase * 0.7)
                        let radius = baseRadius * wave
                        let point = CGPoint(x: center.x + CGFloat(cos(angle) * radius),
                                            y: center.y + CGFloat(sin(angle) * radius))
                        if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                    let emphasis = ring.isMultiple(of: 4) ? 1.0 : 0.62
                    context.stroke(path, with: .color(color.opacity(opacity * emphasis)), lineWidth: 0.8)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A circular completion indicator — the signature element. Animates as the
/// fraction changes and shows a check when complete.
struct ProgressRing: View {
    var fraction: Double
    var size: CGFloat = 34
    var lineWidth: CGFloat = 3.5
    var showsLabel = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var complete: Bool { fraction >= 0.999 }
    private var ringColor: Color { complete ? Theme.doneColor : Theme.accentColor }

    @ViewBuilder private var centerLabel: some View {
        if showsLabel {
            if complete {
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.4, weight: .bold))
                    .foregroundColor(Theme.doneText)
            } else if fraction > 0 {
                Text("\(Int(fraction * 100))")
                    .font(Theme.display(size * 0.32, .bold))
                    .foregroundColor(Theme.secondaryText)
                    .monospacedDigit()
            }
        }
    }

    var body: some View {
        ZStack {
            Circle().stroke(Theme.hairline, lineWidth: lineWidth)
            progressStroke
            centerLabel
        }
        .frame(width: size, height: size)
        .accessibilityLabel(complete ? "Completed" : "\(Int(fraction * 100)) percent complete")
    }

    private var progressStroke: some View {
        Circle()
            .trim(from: 0, to: max(0.001, fraction))
            .stroke(ringColor, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            .rotationEffect(.degrees(-90))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: fraction)
    }
}

/// A slim horizontal progress bar for compact rows.
struct ProgressBar: View {
    var fraction: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.hairline)
                Capsule()
                    .fill(fraction >= 0.999 ? Theme.doneColor : Theme.accentColor)
                    .frame(width: max(0, geo.size.width * min(1, fraction)))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: fraction)
            }
        }
        .frame(height: 4)
    }
}

/// A small pill used for language badges, counts, and status chips.
struct Chip: View {
    var text: String
    var systemImage: String?
    var tint: Color?
    @Environment(\.colorScheme) private var scheme

    init(_ text: String, systemImage: String? = nil, tint: Color? = nil) {
        self.text = text
        self.systemImage = systemImage
        self.tint = tint
    }

    private var ink: Color { tint ?? Theme.accentText }
    private var wash: Color { (tint ?? Theme.accentColor).opacity(scheme == .dark ? 0.22 : 0.13) }

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage).font(.system(size: 10, weight: .semibold)) }
            Text(text).font(.system(size: 11, weight: .semibold))
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(wash, in: Capsule())
        .foregroundStyle(ink)
    }
}

extension Duration {
    /// Compact mm:ss / h:mm:ss formatting for lesson lengths.
    static func lessonLabel(seconds: Double) -> String? {
        guard seconds.isFinite, seconds > 0 else { return nil }
        let total = Int(seconds.rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

/// A rotating chevron for collapse/expand affordances. Points right when
/// closed, down when open, and animates between the two.
struct DisclosureChevron: View {
    var isOpen: Bool
    var size: CGFloat = 10
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(.tertiary)
            .rotationEffect(.degrees(isOpen ? 90 : 0))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isOpen)
    }
}

/// A row of per-section segments, each sized by its lesson count and filled by
/// its completion. Mirrors the course's structure at a glance; segments turn
/// green when their section is fully complete.
struct SegmentedProgressBar: View {
    /// (weight, fraction, isComplete) per section, in order.
    let segments: [(weight: Int, fraction: Double, isComplete: Bool)]

    var body: some View {
        GeometryReader { geo in
            let gap: CGFloat = 3
            let totalWeight = max(1, segments.reduce(0) { $0 + max(1, $1.weight) })
            let available = max(0, geo.size.width - gap * CGFloat(max(0, segments.count - 1)))
            HStack(spacing: gap) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                    let width = available * CGFloat(max(1, seg.weight)) / CGFloat(totalWeight)
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.hairline)
                        Capsule()
                            .fill(seg.isComplete ? Theme.doneColor : Theme.accentColor)
                            .frame(width: max(0, width * CGFloat(min(1, seg.fraction))))
                            .animation(.easeInOut(duration: 0.35), value: seg.fraction)
                    }
                    .frame(width: width)
                }
            }
        }
        .frame(height: 5)
    }
}

/// Resolves a file's extension/name to a tinted SF Symbol so resource kinds
/// read at a glance — a SwiftUI/SF-Symbols analog of jelly-courses' devicon map.
/// Code files are detected via `CodeViewer.language(for:)` so the two stay in sync.
struct FileTypeIcon: View {
    let fileExtension: String?
    let name: String?

    var body: some View {
        let (symbol, tint) = Self.resolve(fileExtension: fileExtension, name: name)
        Image(systemName: symbol)
            .font(.system(size: 12))
            .foregroundStyle(tint)
            .frame(width: 16)
    }

    static func resolve(fileExtension: String?, name: String?) -> (symbol: String, tint: Color) {
        let ext = (fileExtension ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            .lowercased()
        let lowerName = (name ?? "").lowercased()

        // Image, archive, document families first — they trump "is this text".
        if ["png", "jpg", "jpeg", "gif", "svg", "svgz", "webp", "bmp", "ico", "heic", "tiff"].contains(ext) {
            return ("photo", Color(red: 0.26, green: 0.59, blue: 0.85))
        }
        if ["zip", "tar", "gz", "tgz", "rar", "7z", "bz2", "xz"].contains(ext) {
            return ("doc.zipper", Color(red: 0.90, green: 0.62, blue: 0.19))
        }
        if ext == "pdf" { return ("doc.richtext", Color(red: 0.84, green: 0.23, blue: 0.20)) }
        if ["csv", "tsv"].contains(ext) { return ("tablecells", Theme.done) }
        if ["doc", "docx", "odt", "rtf"].contains(ext) { return ("doc.text", Color(red: 0.22, green: 0.34, blue: 0.60)) }
        if ["xls", "xlsx", "ods"].contains(ext) { return ("tablecells", Color(red: 0.13, green: 0.45, blue: 0.27)) }
        if ["ppt", "pptx", "odp"].contains(ext) { return ("rectangle.on.rectangle", Color(red: 0.82, green: 0.28, blue: 0.15)) }
        if ["sh", "bash", "zsh", "bat", "cmd", "ps1", "fish"].contains(ext) {
            return ("terminal", Color(red: 0.50, green: 0.52, blue: 0.55))
        }
        // Anything the code viewer can highlight is "code".
        if CodeViewer.language(for: ext) != nil || Self.codeFileNames.contains(lowerName) {
            return ("chevron.left.forwardslash.chevron.right", Theme.accent)
        }
        if ["txt", "log", "md", "markdown", "env", "conf", "cfg", "ini", "properties"].contains(ext) {
            return ("doc.plaintext", Color(red: 0.50, green: 0.52, blue: 0.55))
        }
        return ("doc", .secondary)
    }

    private static let codeFileNames: Set<String> = [
        "dockerfile", "jenkinsfile", "vagrantfile", "makefile", "gnumakefile",
        "gemfile", "rakefile", "procfile",
    ]
}

/// A frosted circular play affordance laid over artwork.
struct ArtworkPlayBadge: View {
    var size: CGFloat = 48
    var body: some View {
        Image(systemName: "play.fill")
            .font(.system(size: size * 0.36, weight: .bold))
            .foregroundStyle(Theme.mediaText)
            .offset(x: size * 0.03)
            .frame(width: size, height: size)
            .background(.ultraThinMaterial.opacity(0.9), in: Circle())
            .background(Theme.mediaSurface.opacity(0.25), in: Circle())
            .overlay(Circle().strokeBorder(Theme.mediaText.opacity(0.35), lineWidth: 1))
            .shadow(color: Theme.mediaSurface.opacity(0.3), radius: 10, y: 3)
            // This badge is rendered over dark artwork, not as app chrome.
            .environment(\.colorScheme, .dark)
            .accessibilityHidden(true)
    }
}

/// A hairline divider with a wider invisible hit area for column resizing.
struct ResizeGrip: View {
    @State private var hovering = false
    var body: some View {
        ZStack {
            Color.clear.frame(width: 6)
            Rectangle()
                .fill(hovering ? Theme.accentColor.opacity(0.55) : Theme.hairline)
                .frame(width: hovering ? 2 : 1)
        }
        .frame(width: 6)
        .contentShape(Rectangle())
        .onHover { inside in
            hovering = inside
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}
