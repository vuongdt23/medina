import SwiftUI
import MedinaCore

struct ContinueLearningView: View {
    @Bindable var model: LibraryModel
    let availableWidth: CGFloat

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Continue Learning")
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)

                destinationContent
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.horizontal, 22)
            .padding(.vertical, 22)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityIdentifier("library.destination.continue-learning")
    }

    @ViewBuilder private var destinationContent: some View {
        if !model.recentItems.isEmpty {
            recentLessons
        } else if model.connectionFailed {
            ContentUnavailableView(
                "Recent lessons unavailable offline",
                systemImage: "wifi.slash",
                description: Text("Reconnect to Medina to load your saved lesson progress.")
            )
            .accessibilityIdentifier("continue.offline")
        } else if model.recentIsLoading || model.isWorking || model.info == nil {
            ProgressView("Loading recent lessons…")
                .frame(maxWidth: .infinity, minHeight: 180)
                .accessibilityIdentifier("continue.loading")
        } else if !model.progressEnabled {
            ContentUnavailableView(
                "Progress unavailable",
                systemImage: "chart.bar",
                description: Text("This server does not support saved lesson progress.")
            )
            .accessibilityIdentifier("continue.progress-unavailable")
        } else if let recentMessage = model.recentMessage {
            ContentUnavailableView {
                Label("Could not refresh recent lessons", systemImage: "arrow.clockwise")
            } description: {
                Text(recentMessage)
            } actions: {
                Button("Try again") { Task { await model.loadRecent() } }
                    .buttonStyle(.bordered)
                    .disabled(model.isWorking)
            }
            .accessibilityIdentifier("continue.refresh-error")
        } else {
            ContentUnavailableView(
                "Nothing to continue yet",
                systemImage: "play.rectangle",
                description: Text("Lessons you start will appear here.")
            )
            .accessibilityIdentifier("continue.empty")
        }
    }

    private var recentLessons: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let recentMessage = model.recentMessage {
                Label(recentMessage, systemImage: "arrow.clockwise")
                    .font(.callout)
                    .foregroundStyle(Theme.secondaryText)
            }

            LazyVGrid(columns: LibraryCardGrid.columns(for: max(0, availableWidth - 44)),
                      alignment: .leading, spacing: 20) {
                ForEach(model.recentItems) { item in
                    RecentLessonRow(item: item, client: model.currentClient) {
                        Task { await model.openRecent(item) }
                    }
                }
            }
        }
    }
}

private struct RecentLessonRow: View {
    let item: RecentProgressItem
    let client: MedinaAPIClient?
    let onResume: () -> Void

    private var path: CoursePathLabel { CoursePathLabel(item.coursePath) }

    private var progressSummary: String {
        guard item.durationSeconds > 0 else { return "Resume at the saved position" }
        let total = Duration.lessonLabel(seconds: item.durationSeconds) ?? "--:--"
        if item.positionSeconds > 1 {
            let position = Duration.lessonLabel(seconds: item.positionSeconds) ?? "0:00"
            return "\(Int((item.fraction * 100).rounded()))% watched · \(position) of \(total)"
        }
        return "Not started · \(total)"
    }

    var body: some View {
        Button(action: onResume) {
            VStack(alignment: .leading, spacing: 0) {
                artwork
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .clipped()

                VStack(alignment: .leading, spacing: 8) {
                    Text(item.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.accentText)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, minHeight: 42, alignment: .topLeading)
                    Text(path.joined)
                        .font(.callout)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 8) {
                        Text(progressSummary)
                            .font(.callout)
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(1)
                            .monospacedDigit()
                        Spacer(minLength: 0)
                        Image(systemName: "play.fill")
                            .font(.body.weight(.medium))
                            .foregroundStyle(Theme.accentText)
                            .accessibilityHidden(true)
                    }
                    if item.durationSeconds > 0 {
                        ProgressBar(fraction: item.fraction)
                            .frame(height: 4)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Theme.hairline)
            }
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Resume \(item.title)")
        .accessibilityValue("\(progressSummary), \(path.joined)")
        .accessibilityHint("Open the owning course at the saved position")
        .help("Resume \(item.title) at \(Duration.lessonLabel(seconds: item.positionSeconds) ?? "the saved position")")
    }

    private var artwork: some View {
        Color.clear
            .overlay {
                ZStack {
                    LinearGradient(colors: Theme.coverGradients[Theme.coverIndex(for: path.course)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    AtlasContourLines(seed: path.course, opacity: 0.20)
                    ServerThumbnail(path: item.thumbnailUrl, client: client)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                }
            }
            .accessibilityHidden(true)
    }
}
