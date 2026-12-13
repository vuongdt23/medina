import SwiftUI
import AppKit
import MedinaCore

// MARK: - Model

/// Broad families used to filter the resource browser.
enum ResourceKind: String, CaseIterable, Identifiable, Sendable {
    case all, documents, code, images, archives, other
    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .documents: "Docs"
        case .code: "Code"
        case .images: "Images"
        case .archives: "Archives"
        case .other: "Other"
        }
    }

    var symbol: String {
        switch self {
        case .all: "square.grid.2x2"
        case .documents: "doc.richtext"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .images: "photo"
        case .archives: "doc.zipper"
        case .other: "doc"
        }
    }

    /// Kept local (not CodeViewer) so classification can run off the main actor.
    private static let codeExtensions: Set<String> = [
        "swift", "java", "kt", "kts", "scala", "go", "rs", "c", "h", "cc", "cpp", "hpp", "cs", "m", "mm",
        "js", "jsx", "mjs", "ts", "tsx", "py", "rb", "php", "pl", "lua", "r", "dart", "ex", "exs", "erl", "hs",
        "clj", "groovy", "sh", "bash", "zsh", "fish", "ps1", "bat", "cmd", "json", "yaml", "yml", "toml", "ini",
        "cfg", "conf", "xml", "html", "htm", "css", "scss", "sass", "less", "sql", "graphql", "proto", "ipynb",
        "gradle", "properties", "env", "lock", "dockerfile", "makefile", "tf", "vue", "svelte",
    ]

    static func classify(_ node: TreeNode) -> ResourceKind {
        let ext = (node.fileExtension ?? (node.originalName as NSString?)?.pathExtension ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
        if ["png", "jpg", "jpeg", "gif", "svg", "svgz", "webp", "bmp", "ico", "heic", "tiff"].contains(ext) { return .images }
        if ["zip", "tar", "gz", "tgz", "rar", "7z", "bz2", "xz", "jar", "war"].contains(ext) { return .archives }
        if ["pdf", "doc", "docx", "odt", "rtf", "txt", "md", "markdown", "ppt", "pptx", "odp",
            "xls", "xlsx", "ods", "csv", "tsv", "epub", "pages", "key", "numbers"].contains(ext) { return .documents }
        if codeExtensions.contains(ext) {
            return .code
        }
        return .other
    }
}

/// One file in the flattened browser, with the folders it lives in.
struct ResourceEntry: Identifiable, Sendable {
    let node: TreeNode
    let folderPath: [String]
    let kind: ResourceKind
    var id: String { node.id }
}

/// Resources grouped under the section (or the course) that owns them.
struct ResourceSection: Identifiable, Sendable {
    let id: String
    let title: String
    let label: String
    /// Lessons in this section, for "current section" pinning.
    let lessonIDs: Set<String>
    let entries: [ResourceEntry]
    /// Top-level folders that can be downloaded as a ZIP.
    let folders: [TreeNode]

    static func build(groups: [SectionGroup], courseResources: [TreeNode], courseID: String) -> [ResourceSection] {
        var result: [ResourceSection] = []
        var number = 0
        func flatten(_ nodes: [TreeNode], path: [String], into entries: inout [ResourceEntry]) {
            let ordered = nodes.sorted { ($0.position ?? 0, $0.title) < ($1.position ?? 0, $1.title) }
            for node in ordered {
                if node.type == "asset_directory" {
                    flatten(node.children ?? [], path: path + [node.title], into: &entries)
                } else {
                    entries.append(ResourceEntry(node: node, folderPath: path, kind: ResourceKind.classify(node)))
                }
            }
        }
        func visit(_ group: SectionGroup, label: String) {
            var entries: [ResourceEntry] = []
            flatten(group.resources, path: [], into: &entries)
            if !entries.isEmpty {
                result.append(ResourceSection(
                    id: group.id, title: CourseName.clean(group.section.title), label: label,
                    lessonIDs: Set(group.directLessons.map(\.id)), entries: entries,
                    folders: group.resources.filter { $0.type == "asset_directory" }))
            }
            for case .subsection(let sub) in group.children { visit(sub, label: "SUBSECTION") }
        }
        for group in groups {
            if group.isSynthetic {
                visit(group, label: "COURSE")
            } else {
                number += 1
                visit(group, label: String(format: "SECTION %02d", number))
            }
        }
        var courseEntries: [ResourceEntry] = []
        flatten(courseResources, path: [], into: &courseEntries)
        if !courseEntries.isEmpty {
            result.append(ResourceSection(
                id: "\(courseID)#course-resources", title: "Course materials", label: "WHOLE COURSE",
                lessonIDs: [], entries: courseEntries,
                folders: courseResources.filter { $0.type == "asset_directory" }))
        }
        return result
    }
}

// MARK: - Browser

/// A dedicated browser for a course's supporting files: kind filters, search,
/// grouping by section, and the playing lesson's section pinned first.
struct ResourceLibrary: View {
    let sections: [ResourceSection]
    @Bindable var model: LibraryModel
    let search: String
    @Binding var scopeSectionID: String?
    @Environment(\.colorScheme) private var scheme
    @State private var kind: ResourceKind = .all

    private var currentSectionID: String? {
        guard let id = model.lessonQueue?.current?.id else { return nil }
        return sections.first(where: { $0.lessonIDs.contains(id) })?.id
    }

    private var scoped: [ResourceSection] {
        guard let scopeSectionID else { return sections }
        return sections.filter { $0.id == scopeSectionID }
    }

    private func matches(_ entry: ResourceEntry, kind: ResourceKind) -> Bool {
        if kind != .all && entry.kind != kind { return false }
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return true }
        let haystack = ([entry.node.title, entry.node.originalName ?? ""] + entry.folderPath).joined(separator: " ")
        return haystack.localizedCaseInsensitiveContains(q)
    }

    private var visible: [(section: ResourceSection, entries: [ResourceEntry], isCurrent: Bool)] {
        var rows = scoped.compactMap { section -> (ResourceSection, [ResourceEntry], Bool)? in
            let entries = section.entries.filter { matches($0, kind: kind) }
            return entries.isEmpty ? nil : (section, entries, section.id == currentSectionID)
        }
        if let index = rows.firstIndex(where: { $0.2 }), index > 0 {
            rows.insert(rows.remove(at: index), at: 0)
        }
        return rows.map { (section: $0.0, entries: $0.1, isCurrent: $0.2) }
    }

    private func count(for kind: ResourceKind) -> Int {
        scoped.reduce(0) { $0 + $1.entries.filter { matches($0, kind: kind) }.count }
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 14, pinnedViews: []) {
            if sections.isEmpty {
                emptyState(title: "No resources", message: "This course has no supporting files.", symbol: "paperclip")
            } else {
                filterBar
                if let scopeSectionID, let section = sections.first(where: { $0.id == scopeSectionID }) {
                    scopeChip(section)
                }
                let rows = visible
                if rows.isEmpty {
                    emptyState(title: "Nothing matches", message: "Try another filter or search.", symbol: "line.3.horizontal.decrease")
                }
                ForEach(rows, id: \.section.id) { row in
                    ResourceSectionCard(section: row.section, entries: row.entries, isCurrent: row.isCurrent,
                                        expandAll: kind != .all || !search.trimmingCharacters(in: .whitespaces).isEmpty,
                                        model: model)
                }
            }
        }
    }

    private var filterBar: some View {
        FlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(ResourceKind.allCases) { candidate in
                    let n = count(for: candidate)
                    if candidate == .all || n > 0 {
                        Button { withAnimation(.easeOut(duration: 0.15)) { kind = candidate } } label: {
                            HStack(spacing: 5) {
                                Image(systemName: candidate.symbol).font(.system(size: 10, weight: .semibold))
                                Text(candidate.title).font(Theme.body(11.5, .medium))
                                Text("\(n)").font(Theme.label(9)).monospacedDigit().opacity(0.7)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .foregroundStyle(kind == candidate ? Theme.actionLabel : .secondary)
                            .background(kind == candidate ? AnyShapeStyle(Theme.accentColor(scheme)) : AnyShapeStyle(Theme.card(scheme)),
                                        in: Capsule())
                            .overlay(Capsule().strokeBorder(kind == candidate ? .clear : Theme.hairline(scheme)))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(candidate.title), \(n) files")
                        .accessibilityAddTraits(kind == candidate ? .isSelected : [])
                    }
                }
        }
        .padding(.horizontal, 2)
    }

    private func scopeChip(_ section: ResourceSection) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "scope").font(.system(size: 10, weight: .semibold))
            Text("Only \(section.title)").font(Theme.body(11.5, .medium)).lineLimit(1)
            Button { scopeSectionID = nil } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    .frame(width: 18, height: 18).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show resources from all sections")
        }
        .foregroundStyle(Theme.accentText(scheme))
        .padding(.leading, 10).padding(.trailing, 4)
        .frame(height: 26)
        .background(Theme.accent.opacity(scheme == .dark ? 0.22 : 0.1), in: Capsule())
    }

    private func emptyState(title: String, message: String, symbol: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(.tertiary)
            Text(title).font(Theme.body(13, .semibold))
            Text(message).font(Theme.body(12)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
    }
}

private struct ResourceSectionCard: View {
    let section: ResourceSection
    let entries: [ResourceEntry]
    let isCurrent: Bool
    /// Filtering or searching opens every folder so matches are visible.
    let expandAll: Bool
    @Bindable var model: LibraryModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var zipping: String?
    @State private var openFolders: Set<String> = []

    private struct FolderGroup: Identifiable {
        let path: [String]
        var entries: [ResourceEntry]
        var id: String { path.joined(separator: "/") }
    }

    /// Files grouped by containing folder, in first-seen order; loose files first.
    private var folderGroups: [FolderGroup] {
        var order: [String] = []
        var map: [String: FolderGroup] = [:]
        for entry in entries {
            let key = entry.folderPath.joined(separator: "/")
            if map[key] == nil { order.append(key); map[key] = FolderGroup(path: entry.folderPath, entries: []) }
            map[key]?.entries.append(entry)
        }
        return order.compactMap { map[$0] }.sorted { $0.path.isEmpty && !$1.path.isEmpty }
    }

    private func isOpen(_ group: FolderGroup) -> Bool {
        group.path.isEmpty || expandAll || openFolders.contains(group.id)
            || group.entries.contains(where: { $0.id == model.selectedAsset?.id })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(isCurrent ? "NOW PLAYING · \(section.label)" : section.label)
                            .font(.system(size: 9.5, weight: .bold)).tracking(1.1)
                            .foregroundStyle(isCurrent ? Theme.accentText(scheme) : .secondary)
                    }
                    Text(section.title)
                        .font(Theme.display(14.5, .semibold))
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                Text("\(entries.count)")
                    .font(Theme.label(10)).monospacedDigit().foregroundStyle(.tertiary)
                if !section.folders.isEmpty {
                    Menu {
                        ForEach(section.folders) { folder in
                            Button("Download “\(folder.title)” as ZIP") { Task { await zip(folder) } }
                        }
                    } label: {
                        if zipping != nil { ProgressView().controlSize(.small) }
                        else { Image(systemName: "ellipsis.circle").font(.system(size: 13)) }
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .foregroundStyle(.secondary)
                    .help("Folder downloads")
                    .accessibilityLabel("Download folders from \(section.title)")
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 11)
            .padding(.bottom, 6)
            VStack(spacing: 1) {
                let groups = folderGroups
                // A single folder adds no information: show its files directly.
                if groups.count == 1 {
                    ForEach(groups[0].entries) { entry in
                        ResourceEntryRow(entry: entry, showsFolder: false, model: model)
                    }
                } else {
                    ForEach(groups) { group in
                        if !group.path.isEmpty { folderHeader(group) }
                        if isOpen(group) {
                            ForEach(group.entries) { entry in
                                ResourceEntryRow(entry: entry, showsFolder: false, model: model)
                                    .padding(.leading, group.path.isEmpty ? 0 : 12)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 5)
        }
        .background(Theme.card(scheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isCurrent ? Theme.accentColor(scheme).opacity(0.45) : Theme.hairline(scheme))
        )
        .id(section.id)
    }

    private func folderHeader(_ group: FolderGroup) -> some View {
        let open = isOpen(group)
        let shown = group.path.suffix(2).joined(separator: " › ")
        return Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                if openFolders.contains(group.id) { openFolders.remove(group.id) } else { openFolders.insert(group.id) }
            }
        } label: {
            HStack(spacing: 7) {
                DisclosureChevron(isOpen: open, size: 9)
                Image(systemName: open ? "folder.fill" : "folder")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.accentText(scheme))
                    .frame(width: 15)
                Text(shown)
                    .font(Theme.body(12, .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer(minLength: 4)
                Text("\(group.entries.count)")
                    .font(Theme.label(9)).monospacedDigit().foregroundStyle(.tertiary)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(group.path.joined(separator: " › "))
        .accessibilityLabel("Folder \(group.path.joined(separator: ", "))")
        .accessibilityValue("\(group.entries.count) files, \(open ? "expanded" : "collapsed")")
    }

    @MainActor private func zip(_ folder: TreeNode) async {
        guard let client = model.currentClient else { return }
        zipping = folder.id
        defer { zipping = nil }
        try? await AssetActions.download(folder, client: client)
    }
}

/// A file row: a tinted type tile, the name, its folder path and size, and a
/// hover download action. Selecting opens the preview beside the player.
struct ResourceEntryRow: View {
    let entry: ResourceEntry
    var showsFolder = true
    @Bindable var model: LibraryModel
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false
    @State private var downloading = false

    private var isSelected: Bool { model.selectedAsset?.id == entry.id }

    private var detail: String {
        var parts: [String] = []
        if showsFolder, !entry.folderPath.isEmpty { parts.append(entry.folderPath.suffix(2).joined(separator: " › ")) }
        let ext = (entry.node.fileExtension ?? "").trimmingCharacters(in: CharacterSet(charactersIn: ". ")).uppercased()
        if !ext.isEmpty { parts.append(ext) }
        if let size = entry.node.sizeBytes { parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let (symbol, tint) = FileTypeIcon.resolve(fileExtension: entry.node.fileExtension,
                                                  name: entry.node.originalName ?? entry.node.title)
        HStack(spacing: 10) {
            Button {
                if isSelected { model.closeAssetPreview() } else { model.selectAsset(entry.node) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: symbol)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(tint)
                        .frame(width: 30, height: 30)
                        .background(tint.opacity(scheme == .dark ? 0.2 : 0.11), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.node.title)
                            .font(Theme.body(12.5, isSelected ? .semibold : .regular))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        if !detail.isEmpty {
                            Text(detail)
                                .font(Theme.body(10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(entry.node.title)
            .accessibilityValue(isSelected ? "Previewing" : detail)
            .accessibilityHint(isSelected ? "Closes the preview" : "Opens a preview beside the player")

            if hovering || downloading {
                Button { Task { await download() } } label: {
                    if downloading { ProgressView().controlSize(.small) }
                    else { Image(systemName: "arrow.down.to.line").font(.system(size: 12)) }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
                .disabled(downloading || model.currentClient == nil)
                .help("Download \(entry.node.title)")
                .accessibilityLabel("Download \(entry.node.title)")
            } else if isSelected {
                Image(systemName: "eye.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.accentText(scheme))
                    .frame(width: 28, height: 28)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .background(
            isSelected ? Theme.accent.opacity(scheme == .dark ? 0.24 : 0.12)
                       : (hovering ? Theme.cardSelected(scheme).opacity(0.6) : .clear),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .onHover { hovering = $0 }
        .help(entry.node.originalName ?? entry.node.title)
        .id(entry.id)
    }

    @MainActor private func download() async {
        guard let client = model.currentClient else { return }
        downloading = true
        defer { downloading = false }
        try? await AssetActions.download(entry.node, client: client)
    }
}

/// Wraps children onto new lines, left-aligned — used for filter chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, maxX: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += lineHeight + lineSpacing; lineHeight = 0 }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: proposal.width ?? maxX, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += lineHeight + lineSpacing; lineHeight = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
