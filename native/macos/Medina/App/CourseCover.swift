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

/// A course jacket with quiet cartographic artwork and a clean index-card caption.
struct CourseCover: View {
    let course: Course
    let isLastOpened: Bool
    let progress: CourseProgressSummary?
    let client: MedinaAPIClient?
    var onOpen: () -> Void

    @Environment(\.colorScheme) private var scheme
    private var gradient: [Color] { Theme.coverGradients[Theme.coverIndex(for: course.title)] }

    var body: some View {
        Button(action: onOpen) { card }
            .buttonStyle(.plain)
            .accessibilityLabel(CourseName.clean(course.title))
            .accessibilityHint("Open course")
            .accessibilityValue(isLastOpened ? "Last opened. \(progressLabel)" : progressLabel)
            .help(course.originalName ?? course.title)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            cover
            VStack(alignment: .leading, spacing: 8) {
                Text(CourseName.clean(course.title))
                    .font(Theme.display(16, .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)
                footer
            }
            .padding(.horizontal, 13)
            .padding(.top, 12)
            .padding(.bottom, 13)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.card(scheme))
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).stroke(Theme.hairline(scheme)))
        .contentShape(Rectangle())
    }

    private var cover: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: gradient, startPoint: .topLeading, endPoint: .bottomTrailing)
            AtlasContourLines(seed: course.title)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: "location.north.circle")
                        .font(.system(size: 10, weight: .medium))
                    Text("FIELD GUIDE  /  \(String(format: "%02d", Theme.coverIndex(for: course.title) + 1))")
                        .font(Theme.label(9))
                        .tracking(1.05)
                }
                .foregroundStyle(.white.opacity(0.82))
                Text(CourseName.monogram(course.title))
                    .font(Theme.display(38, .medium))
                    .foregroundStyle(.white.opacity(0.95))
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
            }
            .padding(.leading, 17)
            .padding(.bottom, 13)
            if isLastOpened {
                Text("RECENT")
                    .font(Theme.label(8))
                    .tracking(1)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 4))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(9)
                    .accessibilityHidden(true)
            }
            ServerThumbnail(path: course.thumbnailUrl, client: client)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
        }
        .frame(height: 140)
        .clipped()
    }

    private var progressLabel: String { courseProgressLabel(progress) }

    @ViewBuilder private var footer: some View {
        if let progress, progress.startedCount != nil, progress.totalCount > 0 {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 5) {
                    Circle().fill(progress.completedCount >= progress.totalCount ? Theme.doneColor(scheme) : Theme.accentColor(scheme))
                        .frame(width: 5, height: 5)
                    Text(courseProgressLabel(progress))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text("\(progress.completedCount)/\(progress.totalCount)")
                        .font(Theme.label(9))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
                ProgressBar(fraction: progress.fraction)
            }
        } else {
            Text(progress?.totalCount == 0 && progress?.startedCount != nil ? "No lessons" : "Progress unavailable")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }
}
