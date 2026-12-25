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

/// A restrained course card: artwork, title, and only the progress the server provides.
struct CourseCover: View {
    let course: Course
    let isLastOpened: Bool
    let progress: CourseProgressSummary?
    let client: MedinaAPIClient?
    var onOpen: () -> Void


    private var gradient: [Color] { Theme.coverGradients[Theme.coverIndex(for: course.title)] }

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 0) {
                artwork
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .clipped()

                VStack(alignment: .leading, spacing: 7) {
                    if isLastOpened {
                        Text("Last opened")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Theme.accentText)
                    }
                    Text(CourseName.clean(course.title))
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.accentText)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, minHeight: 42, alignment: .topLeading)
                    Text(courseProgressLabel(progress))
                        .font(.callout)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(2)
                    if let progress, progress.startedCount != nil, progress.totalCount > 0 {
                        ProgressBar(fraction: progress.fraction)
                            .frame(height: 4)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(isLastOpened ? Theme.accentColor.opacity(0.4) : Theme.hairline)
            }
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(CourseName.clean(course.title))
        .accessibilityHint("Open course")
        .accessibilityValue(isLastOpened ? "Last opened. \(courseProgressLabel(progress))" : courseProgressLabel(progress))
        .help(course.originalName ?? course.title)
    }

    private var artwork: some View {
        ZStack {
            LinearGradient(colors: gradient, startPoint: .topLeading, endPoint: .bottomTrailing)
            AtlasContourLines(seed: course.title, opacity: 0.18)
            Text(CourseName.monogram(course.title))
                .font(.largeTitle.weight(.medium))
                .foregroundStyle(Theme.mediaText.opacity(0.9))
            ServerThumbnail(path: course.thumbnailUrl, client: client)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            LinearGradient(colors: [.clear, Theme.mediaSurface.opacity(0.22)],
                           startPoint: .center, endPoint: .bottom)
                .allowsHitTesting(false)
        }
        .accessibilityHidden(true)
    }
}
