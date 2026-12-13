import SwiftUI

/// A soft shimmer used for loading placeholders. Static under Reduce Motion.
struct Shimmer: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = -1

    func body(content: Content) -> some View {
        content
            .overlay {
                if !reduceMotion {
                    GeometryReader { geo in
                        LinearGradient(colors: [.clear, .white.opacity(0.22), .clear],
                                       startPoint: .leading, endPoint: .trailing)
                            .frame(width: geo.size.width * 0.6)
                            .offset(x: phase * geo.size.width * 1.6)
                    }
                    .mask(content)
                    .allowsHitTesting(false)
                }
            }
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) { phase = 1 }
            }
    }
}

extension View {
    func shimmering() -> some View { modifier(Shimmer()) }
}

/// A rounded placeholder block in the theme's subdued surface color.
struct SkeletonBlock: View {
    var width: CGFloat? = nil
    var height: CGFloat = 12
    var radius: CGFloat = 4
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Theme.hairline(scheme).opacity(scheme == .dark ? 1.4 : 1.1))
            .frame(width: width, height: height)
    }
}

/// Placeholder course tile matching the catalog grid's proportions.
struct CourseTileSkeleton: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SkeletonBlock(height: 0, radius: 12)
                .frame(maxWidth: .infinity)
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .overlay(RoundedRectangle(cornerRadius: 12).fill(Theme.hairline(scheme)))
            SkeletonBlock(height: 13).frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 30)
            SkeletonBlock(width: 90, height: 10)
        }
        .shimmering()
        .accessibilityHidden(true)
    }
}

/// Placeholder workspace shown while a course outline loads: a sidebar of
/// section/lesson bars beside a dim stage.
struct CourseWorkspaceSkeleton: View {
    let title: String
    let sidebarWidth: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                SkeletonBlock(width: 150, height: 16)
                SkeletonBlock(width: 90, height: 10)
                    .padding(.bottom, 10)
                ForEach(0..<4, id: \.self) { section in
                    VStack(alignment: .leading, spacing: 10) {
                        SkeletonBlock(width: 170 - CGFloat(section * 14), height: 12)
                        ForEach(0..<3, id: \.self) { row in
                            HStack(spacing: 10) {
                                SkeletonBlock(width: 14, height: 14, radius: 7)
                                SkeletonBlock(height: 10)
                                    .padding(.trailing, CGFloat((row * 37 + section * 23) % 70))
                            }
                        }
                    }
                    .padding(.bottom, 8)
                }
                Spacer()
            }
            .padding(20)
            .frame(width: sidebarWidth)
            .background(Theme.card(scheme))
            Rectangle().fill(Theme.hairline(scheme)).frame(width: 1)
            ZStack {
                Color.black
                VStack(spacing: 14) {
                    RoundedRectangle(cornerRadius: 14).fill(.white.opacity(0.07))
                        .frame(width: 360, height: 202)
                    Text("Opening \(title)…")
                        .font(Theme.body(13, .medium))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
        }
        .shimmering()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading \(title)")
    }
}
