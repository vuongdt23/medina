import SwiftUI
import AppKit
import MedinaCore

@MainActor
private func lessonDuration(_ lesson: TreeNode, model: LibraryModel) -> Double? {
    if model.lessonQueue?.current?.id == lesson.id,
       let duration = model.playbackEngine?.duration, duration.isFinite, duration > 0 {
        return duration
    }
    if let duration = lesson.durationSeconds, duration.isFinite, duration > 0 { return duration }
    if let duration = model.courseProgress.progress(for: lesson.id)?.durationSeconds,
       duration.isFinite, duration > 0 {
        return duration
    }
    return nil
}

private struct PreparedCourseOutline: Sendable {
    let treeID: String
    let revision: Int
    let groups: [SectionGroup]
    let courseResources: [TreeNode]
}

/// The course sidebar: a Continue card before playback, then styled collapsible
/// sections and a single course-progress footer. Lessons are the primary rows;
/// supporting files live in a collapsible "Resources" folder tree per section
/// and at course level. Subtitles are never shown here — they belong to playback.
struct CourseOutline: View {
    @Bindable var model: LibraryModel
    let tree: TreeNode
    var short = false
    var focusSearchRequest = 0
    var onDismiss: (() -> Void)? = nil
    @FocusState private var searchFocused: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("compactLessonRows") private var compactRows = false
    @State private var search = ""
    @State private var jumpRequest = 0

    @State private var expandedSections: Set<String> = []
    @State private var expandedResources: Set<String> = []
    @State private var seededForCourse: String?
    @State private var preparedOutline: PreparedCourseOutline?

    private var preparedForTree: PreparedCourseOutline? {
        guard preparedOutline?.treeID == tree.id else { return nil }
        return preparedOutline
    }
    private var groups: [SectionGroup] { preparedForTree?.groups ?? [] }
    private var courseResources: [TreeNode] { preparedForTree?.courseResources ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            navigationHeader
            if !short { resumeHeader }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        if let prepared = preparedForTree {
                            if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                ForEach(Array(prepared.groups.enumerated()), id: \.element.id) { index, group in
                                    SectionBlock(
                                        group: group,
                                        depth: 0,
                                        number: prepared.groups.prefix(index).filter { !$0.isSynthetic }.count + 1,
                                        model: model,
                                        expandedSections: $expandedSections,
                                        expandedResources: $expandedResources
                                    )
                                }
                            } else {
                                searchResults
                            }
                            if search.isEmpty && !prepared.courseResources.isEmpty {
                                ResourceDisclosure(
                                    id: "\(tree.id)#course-resources",
                                    title: "Course resources",
                                    resources: prepared.courseResources,
                                    model: model,
                                    isExpanded: expandedResources.contains("\(tree.id)#course-resources"),
                                    onToggle: { toggle(&expandedResources, "\(tree.id)#course-resources") },
                                    expandedResources: $expandedResources
                                )
                                .padding(.top, 4)
                            }
                        } else {
                            ProgressView("Preparing course outline…")
                                .frame(maxWidth: .infinity).padding(.vertical, 24)
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                }
                .onChange(of: model.lessonQueue?.current?.id) { _, id in
                    guard let id else { return }
                    expandSectionContaining(lessonID: id)
                }
                .onChange(of: jumpRequest) { _, _ in
                    guard let id = model.lessonQueue?.current?.id else { return }
                    search = ""
                    expandSectionContaining(lessonID: id)
                    Task { @MainActor in
                        // Let the cleared search and expanded sections lay out.
                        await Task.yield()
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                }
                .onChange(of: model.itemSelectionRevision) { _, _ in
                    guard let id = model.selectedItemID else { return }
                    search = ""
                    revealSelectedItem(id: id)
                    Task { @MainActor in
                        await Task.yield()
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                }
            }
            progressFooter
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .font(Theme.body(13))
        .background(Theme.canvas(scheme))
        .transaction { if reduceMotion { $0.disablesAnimations = true } }
        .onAppear { seedExpansionIfNeeded() }
        .task(id: "\(tree.id):\(model.outlineRevision)") {
            let root = tree
            let progress = model.courseProgress
            let revision = model.outlineRevision
            let started = ProcessInfo.processInfo.systemUptime
            let prepared = await Task.detached(priority: .userInitiated) {
                PreparedCourseOutline(
                    treeID: root.id,
                    revision: revision,
                    groups: CourseTree.sectionGroups(of: root, progress: progress),
                    courseResources: CourseTree.courseResources(of: root)
                )
            }.value
            guard !Task.isCancelled, model.outlineRevision == revision else { return }
            preparedOutline = prepared
            let elapsedMS = Int((ProcessInfo.processInfo.systemUptime - started) * 1_000)
            AppSettings.shared.logDebug("Prepared sidebar outline for '\(root.title)' in \(elapsedMS) ms", category: "outline-timing")
            seedExpansionIfNeeded()
        }
        .onChange(of: tree.id) { _, _ in seededForCourse = nil; search = ""; seedExpansionIfNeeded() }
        .onChange(of: focusSearchRequest) { _, _ in searchFocused = true }
    }

    // MARK: Navigation and search

    private var navigationHeader: some View {
        VStack(spacing: 10) {
            HStack {
                Text("COURSE INDEX")
                    .font(Theme.label(10))
                    .tracking(1.3)
                    .foregroundStyle(Theme.accentText(scheme))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { jumpRequest += 1 } label: {
                    Image(systemName: "scope")
                        .font(.system(size: 13))
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(model.lessonQueue?.current == nil)
                .help("Jump to playing lesson")
                .accessibilityLabel("Jump to playing lesson")
                Menu {
                    Toggle("Compact lesson rows", isOn: $compactRows)
                } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.system(size: 13))
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Outline density")
                .accessibilityLabel("Outline density")
                if let onDismiss {
                    Button("Done", action: onDismiss)
                        .buttonStyle(.borderless)
                        .frame(minWidth: 38, minHeight: 32)
                        .keyboardShortcut(.cancelAction)
                }
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.accentText(scheme))
                TextField("Search lessons or sections", text: $search)
                    .focused($searchFocused)
                    .textFieldStyle(.plain)
                    .font(Theme.body(13))
                    .accessibilityLabel("Search lessons or sections")
                if !search.isEmpty {
                    Button { search = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Clear lesson search")
                }
            }
            .padding(.leading, 11)
            .padding(.trailing, 5)
            .frame(minHeight: 38)
            .background(Theme.canvas(scheme), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.hairline(scheme)))
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .background(Theme.card(scheme))
        .overlay(alignment: .bottom) { Theme.hairline(scheme).frame(height: 1) }
    }

    @ViewBuilder private var searchResults: some View {
        let results = LessonSearch.results(in: tree, query: search)
        if results.isEmpty {
            Text("No matching lessons")
                .font(Theme.body(13)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity).padding(.vertical, 24)
        } else {
            Text("\(results.count) matching lesson\(results.count == 1 ? "" : "s")")
                .font(Theme.body(11, .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .accessibilityLabel("\(results.count) matching lessons")
        }
        ForEach(results) { result in
            VStack(alignment: .leading, spacing: 2) {
                if !result.sectionPath.isEmpty {
                    Text(result.sectionPath)
                        .font(Theme.body(12)).foregroundStyle(.secondary)
                        .lineLimit(2).padding(.horizontal, 9)
                }
                LessonRow(lesson: result.lesson,
                          isSelected: result.id == model.selectedItemID,
                          isPlaying: result.id == model.lessonQueue?.current?.id,
                          progress: model.courseProgress.progress(for: result.id),
                          durationSeconds: lessonDuration(result.lesson, model: model),
                          onSelect: {
                              if model.lessonQueue?.current?.id != result.id { model.playLesson(result.lesson) }
                              model.selectItem(id: result.id)
                          },
                          onMarkCompleted: model.progressEnabled
                              ? { try await model.markLessonCompleted(result.lesson) } : nil)
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder private var progressFooter: some View {
        if model.progressEnabled, model.courseProgress.totalCount > 0 {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("YOUR PROGRESS")
                        .font(Theme.label(9))
                        .tracking(1.1)
                    Spacer()
                    Text("\(model.courseProgress.completedCount)/\(model.courseProgress.totalCount)  ·  \(Int(model.courseProgress.fraction * 100))%")
                        .font(Theme.label(10))
                        .monospacedDigit()
                }
                .foregroundStyle(.secondary)
                ProgressBar(fraction: model.courseProgress.fraction)
            }
            .padding(14)
            .background(Theme.card(scheme))
        }
    }

    // MARK: Expansion state

    private func toggle(_ set: inout Set<String>, _ id: String) {
        if set.contains(id) { set.remove(id) } else { set.insert(id) }
    }

    /// On first display of a course, open the ancestor chain down to where the
    /// learner should continue (the resume target), so they land on it directly.
    private func seedExpansionIfNeeded() {
        guard preparedForTree != nil, seededForCourse != tree.id else { return }
        seededForCourse = tree.id
        if let target = model.resumeTarget {
            expandSectionContaining(lessonID: target.id)
        } else if let first = groups.first(where: { !$0.isSynthetic }) {
            expandedSections.insert(first.id)
        }
    }

    private func expandSectionContaining(lessonID: String) {
        guard preparedForTree != nil else { return }
        // Expand every ancestor section of the playing lesson so it's visible.
        var toOpen: [String] = []
        func search(_ group: SectionGroup) -> Bool {
            var found = group.directLessons.contains(where: { $0.id == lessonID })
            for case .subsection(let sub) in group.children where search(sub) { found = true }
            if found, !group.isSynthetic { toOpen.append(group.id) }
            return found
        }
        for group in groups { _ = search(group) }
        guard !toOpen.isEmpty else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            toOpen.forEach { expandedSections.insert($0) }
        }
    }

    private func revealSelectedItem(id: String) {
        guard preparedForTree != nil else { return }

        func resourcePath(_ nodes: [TreeNode], target: String, folders: inout [String]) -> Bool {
            for node in nodes {
                if node.id == target { return true }
                if node.type == "asset_directory" {
                    folders.append(node.id)
                    if resourcePath(node.children ?? [], target: target, folders: &folders) { return true }
                    folders.removeLast()
                }
            }
            return false
        }

        var sectionsToOpen: [String] = []
        var resourceGroupsToOpen: [String] = []
        var foldersToOpen: [String] = []

        func search(_ group: SectionGroup, ancestors: [String]) -> Bool {
            if group.id == id {
                sectionsToOpen = ancestors
                return true
            }
            if group.directLessons.contains(where: { $0.id == id }) {
                sectionsToOpen = ancestors + (group.isSynthetic ? [] : [group.id])
                return true
            }
            var folders: [String] = []
            if resourcePath(group.resources, target: id, folders: &folders) {
                sectionsToOpen = ancestors + (group.isSynthetic ? [] : [group.id])
                resourceGroupsToOpen = ["\(group.id)#resources"]
                foldersToOpen = folders
                return true
            }
            for case .subsection(let subsection) in group.children {
                let next = ancestors + (group.isSynthetic ? [] : [group.id])
                if search(subsection, ancestors: next) { return true }
            }
            return false
        }

        for group in groups where search(group, ancestors: []) { break }
        if sectionsToOpen.isEmpty && resourceGroupsToOpen.isEmpty {
            var folders: [String] = []
            if resourcePath(courseResources, target: id, folders: &folders) {
                resourceGroupsToOpen = ["\(tree.id)#course-resources"]
                foldersToOpen = folders
            }
        }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            sectionsToOpen.forEach { expandedSections.insert($0) }
            resourceGroupsToOpen.forEach { expandedResources.insert($0) }
            foldersToOpen.forEach { expandedResources.insert($0) }
        }
    }

    // MARK: Resume header

    @ViewBuilder private var resumeHeader: some View {
        if model.playbackEngine == nil, model.progressEnabled, let target = model.resumeTarget {
            let p = model.courseProgress.progress(for: target.id)
            let started = (p?.positionSeconds ?? 0) > 1
            VStack(spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(started ? "CONTINUE YOUR ROUTE" : "BEGIN HERE")
                            .font(Theme.label(8))
                            .tracking(0.9)
                            .foregroundStyle(Theme.accentText(scheme))
                        Text(target.title)
                            .font(Theme.display(15, .semibold))
                            .lineLimit(1)
                    }
                    Spacer()
                    Button { model.playLesson(target) } label: {
                        Label {
                            Text(started ? "Resume" : "Play")
                                .font(Theme.body(12, .semibold))
                        } icon: {
                            Image(systemName: "play.fill")
                                .font(.system(size: 12, weight: .semibold))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accentColor(scheme))
                }
            }
            .padding(14)
            .background(Theme.card(scheme))
            .overlay(Rectangle().frame(height: 1).foregroundStyle(Theme.hairline(scheme)), alignment: .bottom)
        }
    }
}

// MARK: - Section block

/// Section rows carry hierarchy and completion without stacking cards inside
/// cards. Nested sections use a lighter typographic treatment.
struct SectionBlock: View {
    let group: SectionGroup
    let depth: Int
    var number: Int? = nil
    @Bindable var model: LibraryModel
    @Binding var expandedSections: Set<String>
    @Binding var expandedResources: Set<String>
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isHovering = false
    private var containsCurrentLesson: Bool {
        guard let id = model.lessonQueue?.current?.id else { return false }
        return group.containsLesson(id: id)
    }
    private var sectionLabel: String {
        if depth > 0 { return "SUBSECTION" }
        return number.map { String(format: "SECTION %02d", $0) } ?? "SECTION"
    }
    private var isExpanded: Bool { group.isSynthetic || expandedSections.contains(group.id) }
    private var resourcesID: String { "\(group.id)#resources" }

    var body: some View {
        VStack(spacing: 0) {
            if !group.isSynthetic { header }
            if isExpanded {
                VStack(spacing: 1) {
                    ForEach(group.children) { child in
                        switch child {
                        case .lesson(let lesson):
                            lessonRow(lesson)
                        case .subsection(let sub):
                            SectionBlock(
                                group: sub,
                                depth: depth + 1,
                                model: model,
                                expandedSections: $expandedSections,
                                expandedResources: $expandedResources
                            )
                            .padding(.top, 2)
                        }
                    }
                    if !group.resources.isEmpty {
                        ResourceDisclosure(
                            id: resourcesID,
                            title: "Resources",
                            resources: group.resources,
                            model: model,
                            isExpanded: expandedResources.contains(resourcesID),
                            onToggle: { toggle(&expandedResources, resourcesID) },
                            expandedResources: $expandedResources
                        )
                        .padding(.top, 2)
                    }
                }
                .padding(.horizontal, group.isSynthetic ? 0 : 8)
                .padding(.bottom, group.isSynthetic ? 0 : 8)
                .overlay(alignment: .leading) {
                    if depth > 0 {
                        Rectangle().fill(Theme.hairline(scheme))
                            .frame(width: 1).padding(.leading, 3)
                    }
                }
            }
        }
        .overlay(alignment: .bottom) {
            if !group.isSynthetic && depth == 0 {
                Theme.hairline(scheme).frame(height: 1).padding(.horizontal, 10)
            }
        }
        .id(group.id)
    }

    private func lessonRow(_ lesson: TreeNode) -> some View {
        LessonRow(
            lesson: lesson,
            isSelected: lesson.id == model.selectedItemID,
            isPlaying: lesson.id == model.lessonQueue?.current?.id,
            progress: model.courseProgress.progress(for: lesson.id),
            durationSeconds: lessonDuration(lesson, model: model),
            onSelect: {
                if model.lessonQueue?.current?.id != lesson.id { model.playLesson(lesson) }
                model.selectItem(id: lesson.id)
            },
            onMarkCompleted: model.progressEnabled
                ? { try await model.markLessonCompleted(lesson) } : nil
        )
        .id(lesson.id)
    }

    private var header: some View {
        Button { toggle(&expandedSections, group.id) } label: {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        Text(sectionLabel)
                            .font(.system(size: 10, weight: .bold)).tracking(1.15)
                            .foregroundStyle(containsCurrentLesson ? Theme.accentText(scheme) : .secondary)
                        Spacer(minLength: 0)
                        HStack(spacing: 4) {
                            if group.isComplete {
                                Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                            }
                            Text("\(group.completed)/\(group.total)").monospacedDigit()
                        }
                        .font(Theme.label(9))
                        .foregroundStyle(group.isComplete ? Theme.doneText(scheme) : .secondary)
                    }
                    Text(group.section.title)
                        .font(Theme.display(depth > 0 ? 14 : 17, .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                DisclosureChevron(isOpen: isExpanded, size: 11)
            }
            .padding(.vertical, depth > 0 ? 9 : 12)
            .padding(.horizontal, depth > 0 ? 10 : 12)
            .background(isHovering ? Theme.cardSelected(scheme).opacity(0.55) : .clear,
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityLabel(group.section.title)
        .accessibilityValue("\(group.completed) of \(group.total) lessons completed, \(isExpanded ? "expanded" : "collapsed")")
    }

    private func toggle(_ set: inout Set<String>, _ id: String) {
        if reduceMotion {
            if set.contains(id) { set.remove(id) } else { set.insert(id) }
        } else {
            withAnimation(.easeInOut(duration: 0.2)) {
                if set.contains(id) { set.remove(id) } else { set.insert(id) }
            }
        }
    }

}

// MARK: - Lesson row

struct LessonRow: View {
    let lesson: TreeNode
    let isSelected: Bool
    let isPlaying: Bool
    let progress: LessonProgress?
    let durationSeconds: Double?
    var onSelect: () -> Void = {}
    var onMarkCompleted: (() async throws -> Void)? = nil
    @Environment(\.colorScheme) private var scheme
    @AppStorage("compactLessonRows") private var compactRows = false
    @State private var isMarkingCompleted = false
    @State private var completionError: String?

    private var isComplete: Bool { progress?.isEffectivelyComplete == true }

    var body: some View {
        HStack(spacing: 2) {
            Button(action: onSelect) {
                HStack(spacing: 10) {
                    statusGlyph.frame(width: 18)
                    Text(lesson.title)
                        .font(Theme.body(14, isPlaying ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(compactRows ? 1 : 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let label = durationSeconds.flatMap({ Duration.lessonLabel(seconds: $0) }) {
                        Text(label)
                            .font(.system(size: 12)).monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, compactRows ? 6 : 10)
                .padding(.leading, 10)
                .padding(.trailing, 4)
                .frame(maxWidth: .infinity, minHeight: compactRows ? 32 : 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(lesson.title)
            .accessibilityValue(isPlaying ? "Current lesson" : (isComplete ? "Completed" : ""))
            .help(lesson.originalName ?? lesson.title)

            if !isComplete, let onMarkCompleted {
                Button {
                    guard !isMarkingCompleted else { return }
                    isMarkingCompleted = true
                    Task { @MainActor in
                        defer { isMarkingCompleted = false }
                        do {
                            try await onMarkCompleted()
                        } catch {
                            completionError = "Check the server connection and try again."
                        }
                    }
                } label: {
                    Group {
                        if isMarkingCompleted {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "checkmark.circle")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(Theme.doneColor(scheme))
                        }
                    }
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isMarkingCompleted)
                .accessibilityLabel("Mark \(lesson.title) completed")
                .help("Mark lesson completed")
            }
        }
        .frame(minHeight: compactRows ? 32 : 44)
        .background(isSelected ? Theme.cardSelected(scheme) : .clear,
                    in: RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .leading) {
            if isPlaying {
                Capsule().fill(Theme.accent).frame(width: 3).padding(.vertical, 7)
            }
        }
        .contentShape(Rectangle())
        .alert("Couldn't mark lesson complete", isPresented: Binding(
            get: { completionError != nil },
            set: { if !$0 { completionError = nil } }
        )) {
            Button("OK", role: .cancel) { completionError = nil }
        } message: {
            Text(completionError ?? "")
        }
    }

    @ViewBuilder private var statusGlyph: some View {
        if isPlaying {
            Image(systemName: "play.fill")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accentText(scheme))
        } else if progress?.isEffectivelyComplete == true {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14)).foregroundStyle(Theme.doneColor(scheme))
        } else if let f = progress?.fraction, f > 0.01 {
            ProgressRing(fraction: f, size: 15, lineWidth: 2, showsLabel: false)
        } else {
            Image(systemName: lesson.mediaKind == "audio" ? "music.note" : "play.rectangle")
                .font(.system(size: 14)).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Resource disclosure + tree

/// A collapsible "Resources" group holding a recursive folder/file tree.
struct ResourceDisclosure: View {
    let id: String
    let title: String
    let resources: [TreeNode]
    @Bindable var model: LibraryModel
    let isExpanded: Bool
    let onToggle: () -> Void
    @Binding var expandedResources: Set<String>
    @Environment(\.colorScheme) private var scheme

    private var fileCount: Int { resources.reduce(0) { $0 + CourseTree.resourceFileCount(of: $1) } }

    var body: some View {
        VStack(spacing: 1) {
            Button(action: onToggle) {
                HStack(spacing: 8) {
                    DisclosureChevron(isOpen: isExpanded)
                    Image(systemName: "folder").font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 16)
                    Text(title).font(Theme.body(13, .medium)).foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    Text("\(fileCount) file\(fileCount == 1 ? "" : "s")")
                        .font(.system(size: 12)).monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 5).padding(.horizontal, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isExpanded {
                ResourceTree(nodes: resources, depth: 0, model: model, expandedResources: $expandedResources)
            }
        }
        .id(id)
    }
}

/// Recursively renders resource folders (expandable, ZIP-downloadable) and
/// files (selectable, with inline quick actions).
struct ResourceTree: View {
    let nodes: [TreeNode]
    let depth: Int
    @Bindable var model: LibraryModel
    @Binding var expandedResources: Set<String>

    var body: some View {
        ForEach(nodes) { node in
            if node.type == "asset_directory" {
                ResourceFolderRow(node: node, depth: depth, model: model, expandedResources: $expandedResources)
            } else {
                ResourceFileRow(node: node, depth: depth, model: model)
            }
        }
    }
}

struct ResourceFolderRow: View {
    let node: TreeNode
    let depth: Int
    @Bindable var model: LibraryModel
    @Binding var expandedResources: Set<String>
    @Environment(\.colorScheme) private var scheme
    @State private var isWorking = false

    private var isOpen: Bool { expandedResources.contains(node.id) }
    private var children: [TreeNode] {
        (node.children ?? []).sorted { ($0.position ?? 0, $0.id) < ($1.position ?? 0, $1.id) }
    }
    private var fileCount: Int { CourseTree.resourceFileCount(of: node) }

    var body: some View {
        VStack(spacing: 1) {
            HStack(spacing: 8) {
                Color.clear.frame(width: CGFloat(depth) * 14)
                Button {
                    if isOpen { expandedResources.remove(node.id) } else { expandedResources.insert(node.id) }
                } label: {
                    HStack(spacing: 8) {
                        DisclosureChevron(isOpen: isOpen, size: 9)
                        Image(systemName: isOpen ? "folder.fill" : "folder")
                            .font(.system(size: 12)).foregroundStyle(Theme.accentText(scheme)).frame(width: 16)
                        Text(node.title).font(Theme.body(13)).foregroundStyle(.primary).lineLimit(2)
                        Spacer(minLength: 6)
                        Text("\(fileCount)")
                            .font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button { Task { await downloadZip() } } label: {
                    if isWorking { ProgressView().controlSize(.small) }
                    else { Image(systemName: "arrow.down.circle").font(.system(size: 12)) }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(isWorking || model.currentClient == nil)
                .help("Download folder as ZIP")
                .accessibilityLabel("Download \(node.title) folder as ZIP")
                .accessibilityHint("Downloads this folder and its contents as a ZIP archive")
                .frame(width: 30, height: 30)
            }
            .padding(.vertical, 4).padding(.horizontal, 9)
            if isOpen {
                ResourceTree(nodes: children, depth: depth + 1, model: model, expandedResources: $expandedResources)
            }
        }
        .id(node.id)
    }

    @MainActor private func downloadZip() async {
        guard let client = model.currentClient else { return }
        isWorking = true
        defer { isWorking = false }
        try? await AssetActions.download(node, client: client)
    }
}

struct ResourceFileRow: View {
    let node: TreeNode
    let depth: Int
    @Bindable var model: LibraryModel
    @Environment(\.colorScheme) private var scheme
    @State private var isHovering = false
    @State private var isWorking = false

    private var isSelected: Bool { node.id == model.selectedItemID }

    var body: some View {
        HStack(spacing: 4) {
            Button { model.selectAsset(node) } label: {
                HStack(spacing: 8) {
                    Color.clear.frame(width: CGFloat(depth) * 14)
                    FileTypeIcon(fileExtension: node.fileExtension, name: node.originalName ?? node.title)
                    Text(node.title)
                        .font(Theme.body(13))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Spacer(minLength: 6)
                    if !isHovering, let size = node.sizeBytes {
                        Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical, 5)
                .padding(.leading, 9)
                .padding(.trailing, 4)
                .frame(minHeight: 36)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(isSelected ? Theme.accent.opacity(scheme == .dark ? 0.2 : 0.12) : .clear,
                            in: RoundedRectangle(cornerRadius: 6))
                .contentShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(node.title)
            .accessibilityValue(isSelected ? "Selected" : "")

            Button { Task { await download() } } label: {
                if isWorking {
                    ProgressView().controlSize(.small)
                        .frame(width: 30, height: 30)
                } else {
                    Image(systemName: "arrow.down.to.line")
                        .font(.system(size: 12))
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .disabled(isWorking || model.currentClient == nil)
            .help(isWorking ? "Downloading \(node.title)" : "Download \(node.title)")
            .accessibilityLabel(isWorking ? "Downloading \(node.title)" : "Download \(node.title)")
            .accessibilityValue(isWorking ? "In progress" : "")
            .accessibilityHint("Downloads this resource file")
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 5)
        .background(isHovering ? Theme.hairline(scheme).opacity(0.55) : .clear,
                    in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .help(node.originalName ?? node.title)
        .id(node.id)
    }

    @MainActor private func download() async {
        guard let client = model.currentClient else { return }
        isWorking = true
        defer { isWorking = false }
        try? await AssetActions.download(node, client: client)
    }
}
