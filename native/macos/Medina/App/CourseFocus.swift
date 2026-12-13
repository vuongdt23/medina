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
    @State private var celebration: Celebration?
    @State private var completedSectionIDs: Set<String> = []
    @State private var celebrationBaselineCourseID: String?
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
                    CourseWorkspaceSkeleton(
                        title: model.courses.first(where: { $0.id == loadingID }).map { CourseName.clean($0.title) } ?? "course",
                        sidebarWidth: layout == .compact ? 0 : min(480, max(300, preferredSidebarWidth))
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        .overlay {
            if let celebration {
                CelebrationOverlay(celebration: celebration) {
                    withAnimation(.easeOut(duration: 0.2)) { self.celebration = nil }
                }
                .id(celebration.id)
                .transition(.opacity)
            }
        }
        .onChange(of: model.courseProgress.completedCount) { old, new in
            detectMilestones(previousCompleted: old, completed: new)
        }
        .onChange(of: model.tree?.id, initial: true) { _, _ in resetMilestoneBaseline() }
        .onReceive(ticker) { _ in model.reportPlaybackProgress() }
        .onDisappear { model.reportPlaybackProgress(force: true) }
    }

    // MARK: Milestones

    private func completedSections(in tree: TreeNode) -> (all: Set<String>, groups: [SectionGroup]) {
        let groups = CourseTree.sectionGroups(of: tree, progress: model.courseProgress)
        func walk(_ group: SectionGroup) -> [SectionGroup] {
            [group] + group.children.flatMap { child -> [SectionGroup] in
                if case .subsection(let sub) = child { return walk(sub) }
                return []
            }
        }
        let flat = groups.flatMap(walk)
        return (Set(flat.filter { $0.isComplete && !$0.isSynthetic }.map(\.id)), flat)
    }

    private func resetMilestoneBaseline() {
        guard let tree = model.tree else { return }
        completedSectionIDs = completedSections(in: tree).all
        celebrationBaselineCourseID = tree.id
    }

    /// Celebrates only single-step completions inside the open course, so
    /// bulk progress loads never trigger confetti.
    private func detectMilestones(previousCompleted: Int, completed: Int) {
        guard let tree = model.tree, celebrationBaselineCourseID == tree.id else { return resetMilestoneBaseline() }
        let (nowComplete, groups) = completedSections(in: tree)
        defer { completedSectionIDs = nowComplete }
        guard completed == previousCompleted + 1 else { return }
        let total = model.courseProgress.totalCount
        if total > 0, completed >= total {
            celebration = Celebration(kind: .course, title: "Course complete",
                                      detail: "You finished \(CourseName.clean(tree.title)). Well done.")
            return
        }
        let newlyDone = nowComplete.subtracting(completedSectionIDs)
        // Prefer the innermost finished section: it is the most specific win.
        if let section = groups.last(where: { newlyDone.contains($0.id) }) {
            let remaining = max(0, total - completed)
            celebration = Celebration(kind: .section, title: "Section complete",
                                      detail: "\(CourseName.clean(section.section.title)) · \(remaining) lesson\(remaining == 1 ? "" : "s") to go")
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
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

        let blockStage = layout == .compact && sidebarVisible
        return ZStack(alignment: .leading) {
            // One stable HStack: the player keeps its structural identity (and
            // its libmpv OpenGL surface) whether or not a resource preview is
            // open beside it. Branching here would remount the video view and
            // black out playback.
            HStack(spacing: 0) {
                inspector(short: size.height < 540)
                    .frame(minWidth: model.selectedAsset == nil ? 0 : minimumPlayerWidth,
                           maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(!blockStage)
                    .disabled(blockStage)
                    .accessibilityHidden(blockStage)

                if let asset = model.selectedAsset {
                    resourceResizeHandle(minimum: minimumPreviewWidth,
                                         maximum: maximumPreviewWidth,
                                         current: previewWidth)
                        .transition(.opacity)

                    ItemDetail(
                        item: asset,
                        client: model.currentClient,
                        progress: model.courseProgress.progress(for: asset.id),
                        onPlay: { model.playLesson($0) },
                        onClose: { model.closeAssetPreview() }
                    )
                    .id(asset.id)
                    .frame(width: previewWidth)
                    .frame(maxHeight: .infinity)
                    .background(Theme.canvas(scheme))
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .accessibilityIdentifier("course.resource-inspector")
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.9), value: model.selectedAsset?.id)
            .frame(width: stageWidth)
            .padding(.leading, contentInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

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
        ResizeGrip()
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
        ResizeGrip()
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
                onNext: { model.playNext() },
                pendingAdvance: model.pendingAdvance,
                onPlayPendingNow: { model.commitPendingAdvance() },
                onCancelPending: { model.cancelPendingAdvance() }
            )
        } else if let tree = model.tree {
            // Before playback the stage presents the real next lesson as a
            // poster with one clear call to action — no invented content.
            CourseStagePoster(
                course: model.courses.first(where: { $0.id == tree.id }),
                tree: tree,
                target: model.resumeTarget ?? CourseTree.lessons(in: tree).first,
                lessonProgress: model.resumeTarget.flatMap { model.courseProgress.progress(for: $0.id) },
                courseProgress: model.progressEnabled ? model.courseProgress : nil,
                client: model.currentClient,
                short: short,
                onPlay: { model.playLesson($0) }
            )
        } else {
            Color.black
        }
    }

    private func lessonContext() -> String {
        guard let queue = model.lessonQueue, !queue.lessons.isEmpty else { return "" }
        return "Lesson \(queue.currentIndex + 1) of \(queue.lessons.count)"
    }
}

/// The pre-playback stage: blurred course artwork, the lesson the learner
/// should take next, course progress, and a single prominent action.
private struct CourseStagePoster: View {
    let course: Course?
    let tree: TreeNode
    let target: TreeNode?
    let lessonProgress: LessonProgress?
    let courseProgress: CourseProgress?
    let client: MedinaAPIClient?
    let short: Bool
    let onPlay: (TreeNode) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var artworkHovering = false

    private var title: String { CourseName.clean(tree.title) }
    private var lessons: [TreeNode] { CourseTree.lessons(in: tree) }
    private var targetIndex: Int? { target.flatMap { t in lessons.firstIndex(where: { $0.id == t.id }) } }
    private var started: Bool { (lessonProgress?.positionSeconds ?? 0) > 1 }
    private var courseComplete: Bool {
        guard let courseProgress, courseProgress.totalCount > 0 else { return false }
        return courseProgress.completedCount >= courseProgress.totalCount
    }
    private var anyProgress: Bool { (courseProgress?.completedCount ?? 0) > 0 || started }

    private var eyebrow: String {
        if courseComplete { return "COURSE COMPLETE" }
        if started { return "CONTINUE WHERE YOU LEFT OFF" }
        return anyProgress ? "UP NEXT" : "START THE COURSE"
    }
    private var actionTitle: String {
        if courseComplete { return "Watch again" }
        if started { return "Resume lesson" }
        return anyProgress ? "Play next lesson" : "Start course"
    }

    var body: some View {
        // Overlays keep fill-mode artwork from proposing a size wider than the stage.
        Color.black
            .overlay { backdrop }
            .overlay {
                VStack(spacing: short ? 14 : 22) {
                    artwork
                        .frame(width: short ? 260 : 400)
                    details
                }
                .padding(32)
                .frame(maxWidth: 620)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
    }

    private var backdrop: some View {
        ZStack {
            Color.black
            LinearGradient(colors: Theme.coverGradients[Theme.coverIndex(for: course?.title ?? tree.title)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .opacity(0.55)
            Color.clear
                .overlay { ServerThumbnail(path: course?.thumbnailUrl, client: client) }
                .blur(radius: 60)
                .opacity(0.55)
                .clipped()
            RadialGradient(colors: [.clear, .black.opacity(0.72)], center: .center,
                           startRadius: 80, endRadius: 700)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var artwork: some View {
        Button { if let target { onPlay(target) } } label: {
            Color.clear
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .overlay {
                    ZStack {
                        LinearGradient(colors: Theme.coverGradients[Theme.coverIndex(for: course?.title ?? tree.title)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                        AtlasContourLines(seed: course?.title ?? tree.title, opacity: 0.22)
                        Text(CourseName.monogram(tree.title))
                            .font(Theme.display(54, .medium))
                            .foregroundStyle(.white.opacity(0.9))
                        ServerThumbnail(path: course?.thumbnailUrl, client: client)
                    }
                }
                .overlay { Color.black.opacity(artworkHovering ? 0.28 : 0.14) }
                .overlay { ArtworkPlayBadge(size: short ? 48 : 60).scaleEffect(artworkHovering ? 1.07 : 1) }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.14)))
                .shadow(color: .black.opacity(0.5), radius: 30, y: 14)
                .scaleEffect(artworkHovering ? 1.015 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: artworkHovering)
        }
        .buttonStyle(.plain)
        .onHover { artworkHovering = $0 }
        .disabled(target == nil)
        .accessibilityLabel(target.map { "\(actionTitle): \($0.title)" } ?? "No lessons available")
    }

    private var details: some View {
        VStack(spacing: 10) {
            Text(eyebrow)
                .font(Theme.label(10))
                .tracking(1.6)
                .foregroundStyle(Theme.accentSoft)
            if let target {
                Text(target.title)
                    .font(Theme.display(short ? 20 : 26, .semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                Text(metaLine(for: target))
                    .font(Theme.body(12.5))
                    .foregroundStyle(.white.opacity(0.62))
                    .monospacedDigit()
                    .lineLimit(1)
                Button { onPlay(target) } label: {
                    Label(actionTitle, systemImage: courseComplete ? "arrow.counterclockwise" : "play.fill")
                }
                .buttonStyle(AccentButtonStyle(large: true))
                .keyboardShortcut(.defaultAction)
                .help("\(actionTitle) (Return)")
                .padding(.top, short ? 4 : 10)
            } else {
                Text("This course has no playable lessons yet.")
                    .font(Theme.body(14))
                    .foregroundStyle(.white.opacity(0.7))
            }
            if !short, let courseProgress, courseProgress.totalCount > 0 {
                VStack(spacing: 6) {
                    ProgressBar(fraction: courseProgress.fraction)
                        .frame(width: 220)
                    Text("\(courseProgress.completedCount) of \(courseProgress.totalCount) lessons complete")
                        .font(Theme.body(11))
                        .foregroundStyle(.white.opacity(0.5))
                        .monospacedDigit()
                }
                .padding(.top, 14)
            }
        }
    }

    private func metaLine(for lesson: TreeNode) -> String {
        var parts: [String] = []
        if let targetIndex { parts.append("Lesson \(targetIndex + 1) of \(lessons.count)") }
        let duration = lessonProgress?.durationSeconds ?? lesson.durationSeconds ?? 0
        if started, duration > 0, let left = Duration.lessonLabel(seconds: max(0, duration - (lessonProgress?.positionSeconds ?? 0))) {
            parts.append("\(left) left")
        } else if let total = Duration.lessonLabel(seconds: duration) {
            parts.append(total)
        }
        return parts.joined(separator: "  ·  ")
    }
}
