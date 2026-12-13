import SwiftUI
import MedinaCore

func courseProgressLabel(_ progress: CourseProgressSummary?) -> String {
    guard let progress else { return "Progress unavailable" }
    guard progress.totalCount > 0 else {
        return progress.startedCount == nil ? "Progress unavailable" : "No lessons"
    }
    if progress.completedCount >= progress.totalCount { return "Completed" }
    guard let startedCount = progress.startedCount else {
        return progress.completedCount > 0
            ? "In progress · \(progress.completedCount) of \(progress.totalCount) lessons complete"
            : "Progress unavailable"
    }
    if startedCount == 0 && progress.completedCount == 0 { return "Not started" }
    return "In progress · \(progress.completedCount) of \(progress.totalCount) lessons complete"
}

/// A media-library course tile with edge-to-edge artwork and compact progress details.
struct CourseCover: View {
    let course: Course
    let isLastOpened: Bool
    let progress: CourseProgressSummary?
    let client: MedinaAPIClient?
    var resumeNote: String? = nil
    var onOpen: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    private var gradient: [Color] { Theme.coverGradients[Theme.coverIndex(for: course.title)] }

    var body: some View {
        Button(action: onOpen) { card }
            .buttonStyle(.plain)
            .onHover { isHovering = $0 }
            .accessibilityLabel(CourseName.clean(course.title))
            .accessibilityHint("Open course")
            .accessibilityValue(isLastOpened ? "Continue course. \(courseProgressLabel(progress))" : courseProgressLabel(progress))
            .help(course.originalName ?? course.title)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            cover
            VStack(alignment: .leading, spacing: 6) {
                Text(CourseName.clean(course.title))
                    .font(Theme.body(14, .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .topLeading)
                footer
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .scaleEffect(isHovering ? 1.02 : 1)
        .shadow(color: .black.opacity(isHovering ? 0.28 : 0.12),
                radius: isHovering ? 14 : 5, y: isHovering ? 7 : 2)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isHovering)
    }

    private var cover: some View {
        ZStack {
            LinearGradient(colors: gradient, startPoint: .topLeading, endPoint: .bottomTrailing)
            AtlasContourLines(seed: course.title, opacity: 0.18)
            VStack(alignment: .leading, spacing: 5) {
                Text(CourseName.monogram(course.title))
                    .font(Theme.display(42, .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .shadow(color: .black.opacity(0.2), radius: 8, y: 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(.leading, 16)
            .padding(.bottom, 12)

            ServerThumbnail(path: course.thumbnailUrl, client: client)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

            LinearGradient(colors: [.clear, .black.opacity(0.24)],
                           startPoint: .center, endPoint: .bottom)
            .allowsHitTesting(false)

            if isLastOpened {
                HStack(spacing: 5) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 8, weight: .bold))
                    Text("CONTINUE")
                        .font(Theme.label(8))
                        .tracking(0.6)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(.black.opacity(0.62), in: Capsule())
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(10)
                .accessibilityHidden(true)
            }

            if isHovering {
                Image(systemName: "play.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(.black.opacity(0.56), in: Circle())
                    .overlay(Circle().stroke(.white.opacity(0.28), lineWidth: 1))
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
            .stroke(.white.opacity(scheme == .dark ? 0.08 : 0.14), lineWidth: 1))
    }

    private var progressText: String? {
        guard let progress else { return nil }
        guard progress.totalCount > 0 else {
            return progress.startedCount == nil ? nil : "No lessons"
        }
        if progress.completedCount >= progress.totalCount {
            return "Completed · \(progress.totalCount) lessons"
        }
        if progress.completedCount > 0 || (progress.startedCount ?? 0) > 0 {
            return "\(Int(progress.fraction * 100))% complete · \(progress.totalCount) lessons"
        }
        return "\(progress.totalCount) lessons"
    }

    @ViewBuilder private var footer: some View {
        if let resumeNote {
            Label(resumeNote, systemImage: "play.circle.fill")
                .font(Theme.body(11, .medium))
                .foregroundStyle(Theme.accentText(scheme))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        if let progressText {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(progressText)
                        .font(Theme.body(11, .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if let progress, progress.startedCount != nil, progress.totalCount > 0 {
                        Text("\(progress.completedCount)/\(progress.totalCount)")
                            .font(Theme.label(9))
                            .foregroundStyle(.tertiary)
                            .monospacedDigit()
                    }
                }
                if let progress, progress.startedCount != nil, progress.totalCount > 0 {
                    ProgressBar(fraction: progress.fraction)
                }
            }
        }
    }
}
