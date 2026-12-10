import SwiftUI
import Combine
import MedinaCore
import MedinaPlayback

/// Adaptive shell: the inspector and outline keep their identity through live
/// resizing. The libmpv player remains model-owned.
struct CourseFocus: View {
    @Bindable var model: LibraryModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("workspaceSidebarWidth") private var preferredSidebarWidth = 360.0
    @AppStorage("workspaceFocusMode") private var focusMode = false
    @AppStorage("resourcePreviewWidth") private var preferredResourcePreviewWidth = 430.0
    @State private var layout: WorkspaceLayout = .standard
    @State private var measuredWindow = false
    @State private var compactContentOpen = false
    @State private var dragStartWidth: Double?
    @State private var dragStartPreviewWidth: Double?
    @State private var focusSearchRequest = 0
    private let ticker = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    private var sidebarVisible: Bool {
        layout == .compact ? compactContentOpen : !focusMode
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                topBar
                Theme.hairline(scheme).frame(height: 1)
                if let tree = model.tree, tree.id == model.selectedCourseID {
                    workspace(tree: tree, size: geometry.size)
                } else if let loadingID = model.treeLoadingCourseID,
                          loadingID == model.selectedCourseID {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Loading \(model.courses.first(where: { $0.id == loadingID }).map { CourseName.clean($0.title) } ?? "course")…")
                            .font(Theme.body(14, .medium))
                        Text("Preparing the course outline")
                            .font(Theme.body(12)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityElement(children: .combine)
                } else {
                    ContentUnavailableView("Course unavailable", systemImage: "books.vertical",
                                           description: Text("The course outline could not be loaded."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .onChange(of: geometry.size.width, initial: true) { _, width in
                let next = WorkspaceLayout.resolve(width: width, previous: measuredWindow ? layout : nil)
                measuredWindow = true
                if next != layout { compactContentOpen = false }
                layout = next
            }
        }
        .background(Theme.canvas(scheme))
        .font(Theme.body(13))
        .preferredColorScheme(focusMode && layout != .compact ? .dark : nil)
        .onChange(of: model.itemSelectionRevision) { _, _ in compactContentOpen = false }
        .onReceive(ticker) { _ in model.reportPlaybackProgress() }
        .onDisappear { model.reportPlaybackProgress(force: true) }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { model.backToLibrary() } label: {
                Label {
                    Text("Library").font(Theme.body(12, .medium))
                } icon: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 12, weight: .medium))
                }
                .labelStyle(.titleAndIcon)
                .frame(minWidth: 32, minHeight: 34)
                .contentShape(Rectangle())
            }
            .keyboardShortcut("[", modifiers: .command)
            .help("Back to Library (⌘[)")
            .accessibilityLabel("Back to Library")

            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)

            Text(model.tree.map { CourseName.clean($0.title) } ?? "Loading…")
                .font(Theme.display(16, .medium))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(model.tree?.originalName ?? model.tree?.title ?? "")
                .accessibilityAddTraits(.isHeader)

            if let playing = model.lessonQueue?.current,
               model.selectedItemID != playing.id {
                Button { model.selectItem(id: playing.id) } label: {
                    Image(systemName: "play.rectangle")
                        .font(.system(size: 14))
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .help("Return to playing lesson")
                .accessibilityLabel("Return to playing lesson: \(playing.title)")
            }

            Button {
                if layout == .compact { compactContentOpen = true }
                else { focusMode = false }
                focusSearchRequest += 1
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .keyboardShortcut("f", modifiers: .command)
            .help("Search course lessons (⌘F)")
            .accessibilityLabel("Search course lessons")

            SettingsLink {
                Image(systemName: "gearshape")
                    .font(.system(size: 13))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .help("Open Medina settings")
            .accessibilityLabel("Settings")

            Button {
                if layout == .compact { compactContentOpen.toggle() }
                else { focusMode.toggle() }
            } label: {
                Image(systemName: sidebarVisible ? "sidebar.left" : "sidebar.right")
                    .font(.system(size: 13))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .keyboardShortcut("s", modifiers: [.command, .control])
            .help(sidebarVisible ? "Hide course content" : "Show course content")
            .accessibilityLabel(sidebarVisible ? "Hide course content" : "Show course content")
            .accessibilityValue(layout == .compact
                                ? (compactContentOpen ? "Open" : "Closed")
                                : (focusMode ? "Focus mode" : "Sidebar visible"))
        }
        .buttonStyle(.borderless)
        .tint(Theme.accentColor(scheme))
        .padding(.horizontal, 12)
        .frame(height: 52)
        .background(Theme.canvas(scheme))
    }

    private func workspace(tree: TreeNode, size: CGSize) -> some View {
        let sidebarWidth = layout.sidebarWidth(preferred: preferredSidebarWidth, available: size.width)
        let inlineSidebar = sidebarVisible && layout != .compact
        let contentInset: CGFloat = inlineSidebar ? CGFloat(sidebarWidth + 6) : 0
        let stageWidth = max(0, size.width - contentInset)
        let minimumPlayerWidth = min(CGFloat(240), stageWidth)
        let availablePreviewWidth = max(0, stageWidth - minimumPlayerWidth - 6)
        let minimumPreviewWidth = min(CGFloat(220), availablePreviewWidth)
        let maximumPreviewWidth = max(minimumPreviewWidth, min(CGFloat(760), availablePreviewWidth))
        let previewWidth = min(maximumPreviewWidth,
                               max(minimumPreviewWidth, CGFloat(preferredResourcePreviewWidth)))

        return ZStack(alignment: .leading) {
            if let asset = model.selectedAsset {
                // Keep the player mounted and visible beside the resource preview.
                HStack(spacing: 0) {
                    inspector(short: size.height < 540)
                        .frame(minWidth: minimumPlayerWidth, maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(!(layout == .compact && sidebarVisible))
                        .disabled(layout == .compact && sidebarVisible)
                        .accessibilityHidden(layout == .compact && sidebarVisible)

                    resourceResizeHandle(minimum: minimumPreviewWidth,
                                         maximum: maximumPreviewWidth,
                                         current: previewWidth)

                    ItemDetail(
                        item: asset,
                        client: model.currentClient,
                        progress: model.courseProgress.progress(for: asset.id),
                        onPlay: { model.playLesson($0) },
                        onClose: { model.closeAssetPreview() }
                    )
                    .frame(width: previewWidth)
                    .frame(maxHeight: .infinity)
                    .background(Theme.canvas(scheme))
                    .accessibilityIdentifier("course.resource-inspector")
                }
                .frame(width: stageWidth)
                .padding(.leading, contentInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .zIndex(1)
            } else {
                inspector(short: size.height < 540)
                    .padding(.leading, contentInset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(!(layout == .compact && sidebarVisible))
                    .disabled(layout == .compact && sidebarVisible)
                    .accessibilityHidden(layout == .compact && sidebarVisible)
            }

            // In compact mode navigation is a temporary drawer; choosing a
            // resource closes it so the preview/player split gets the whole stage.
            if layout == .compact && sidebarVisible && size.width >= 600 {
                Color.black.opacity(0.25)
                    .onTapGesture { compactContentOpen = false }
                    .accessibilityLabel("Dismiss course content")
            }

            HStack(spacing: 0) {
                CourseOutline(
                    model: model, tree: tree, short: size.height < 540,
                    focusSearchRequest: focusSearchRequest,
                    onDismiss: layout == .compact ? { compactContentOpen = false } : nil
                )
                .frame(width: sidebarWidth)
                if layout != .compact { resizeHandle(width: sidebarWidth) }
            }
            .frame(width: sidebarWidth + (layout == .compact ? 0 : 6))
            .frame(maxHeight: .infinity)
            .background(Theme.canvas(scheme))
            .offset(x: sidebarVisible ? 0 : -sidebarWidth - 6)
            .opacity(sidebarVisible ? 1 : 0)
            .allowsHitTesting(sidebarVisible)
            .disabled(!sidebarVisible)
            .accessibilityHidden(!sidebarVisible)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: sidebarVisible)
            .zIndex(2)
        }
        .clipped()
    }

    private func resourceResizeHandle(minimum: CGFloat, maximum: CGFloat, current: CGFloat) -> some View {
        Rectangle()
            .fill(Theme.hairline(scheme))
            .frame(width: 6)
            .overlay {
                Capsule()
                    .fill(Theme.accentColor(scheme).opacity(0.6))
                    .frame(width: 2, height: 34)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if dragStartPreviewWidth == nil { dragStartPreviewWidth = Double(current) }
                    let proposed = (dragStartPreviewWidth ?? Double(current)) - value.translation.width
                    preferredResourcePreviewWidth = min(Double(maximum), max(Double(minimum), proposed))
                }
                .onEnded { _ in dragStartPreviewWidth = nil })
            .accessibilityElement()
            .accessibilityLabel("Resource preview width")
            .accessibilityValue("\(Int(current)) points")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    preferredResourcePreviewWidth = min(Double(maximum), Double(current) + 20)
                case .decrement:
                    preferredResourcePreviewWidth = max(Double(minimum), Double(current) - 20)
                @unknown default: break
                }
            }
            .disabled(maximum <= minimum)
            .help("Drag to resize the resource preview")
    }

    private func resizeHandle(width: Double) -> some View {
        Rectangle()
            .fill(Theme.hairline(scheme))
            .frame(width: 6)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if dragStartWidth == nil { dragStartWidth = width }
                    preferredSidebarWidth = min(480, max(300, (dragStartWidth ?? width) + value.translation.width))
                }
                .onEnded { _ in dragStartWidth = nil })
            .accessibilityLabel("Course sidebar width")
            .accessibilityValue("\(Int(width)) points")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: preferredSidebarWidth = min(480, width + 20)
                case .decrement: preferredSidebarWidth = max(300, width - 20)
                @unknown default: break
                }
            }
            .help("Drag to resize course content")
    }

    @ViewBuilder private func inspector(short: Bool) -> some View {
        if let engine = model.playbackEngine {
            PlaybackPanel(
                engine: engine,
                lessonTitle: model.lessonQueue?.current?.title ?? engine.title,
                lessonContext: lessonContext(),
                upNextTitle: model.lessonQueue?.next?.title,
                hasPrevious: model.lessonQueue?.previous != nil,
                hasNext: model.lessonQueue?.next != nil,
                short: short,
                autoplay: Binding(get: { model.autoplayNext }, set: { model.autoplayNext = $0 }),
                onPrevious: { model.playPrevious() },
                onNext: { model.playNext() }
            )
        } else {
            // An intentionally quiet player stage: the course index is the place
            // to choose a lesson; do not invent an overview or placeholder content.
            Color.black
        }
    }

    private func lessonContext() -> String {
        guard let queue = model.lessonQueue, !queue.lessons.isEmpty else { return "" }
        return "Lesson \(queue.currentIndex + 1) of \(queue.lessons.count)"
    }
}
