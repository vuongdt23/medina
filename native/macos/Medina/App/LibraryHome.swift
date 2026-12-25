import SwiftUI
import MedinaCore

/// The redesigned Library homepage keeps discovery, resuming, and course
/// browsing in one stable vertical hierarchy. Non-empty search replaces the
/// shelves with grouped global results while preserving the top bar.
struct LibraryHome: View {
    @Bindable var model: LibraryModel
    @FocusState private var searchFocused: Bool
    @FocusState private var focusedSearchResultID: String?
    @State private var catalogFilter: LibraryFilter = .all
    @State private var catalogSort: LibrarySort = .libraryOrder
    @State private var restoreSearchFocus = false

    private var query: String {
        model.courseSearch.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationSplitView {
            LibrarySidebar(selection: $model.libraryDestination)
                .navigationSplitViewColumnWidth(min: 150, ideal: 190, max: 250)
        } detail: {
            GeometryReader { geometry in
                VStack(spacing: 0) {
                    if model.connectionFailed {
                        offlineNotice
                    }
                    pageBody(availableWidth: geometry.size.width)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar {
            if model.route == .library {
                ToolbarItem(placement: .automatic) { searchField }
                ToolbarItem(placement: .primaryAction) { connectionControls }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .font(Theme.body(13))
        .background(Theme.canvas)
        .task(id: model.courseSearch) {
            await model.performLibrarySearch(model.courseSearch)
        }
        .onExitCommand {
            if !model.courseSearch.isEmpty {
                model.courseSearch = ""
                searchFocused = true
            }
        }
        .task(id: model.origin) { restoreCatalogPreferences() }
        .onChange(of: catalogFilter) { _, value in saveCatalogPreference(value.rawValue, key: "filter") }
        .onChange(of: catalogSort) { _, value in saveCatalogPreference(value.rawValue, key: "sort") }
        .onChange(of: model.courseSearch) { _, _ in focusedSearchResultID = nil }
        .onChange(of: model.courses) { _, courses in
            guard !courses.isEmpty, !hasReliableProgressSummary else { return }
            catalogFilter = .all
            if catalogSort.requiresProgressSummary { catalogSort = .libraryOrder }
        }
        .onChange(of: model.route) { oldRoute, newRoute in
            if oldRoute == .library, newRoute != .library {
                restoreSearchFocus = searchFocused
                searchFocused = false
            } else if oldRoute != .library, newRoute == .library, restoreSearchFocus {
                searchFocused = true
                restoreSearchFocus = false
            }
        }
    }

    private var hasReliableProgressSummary: Bool {
        !model.courses.isEmpty && model.courses.allSatisfy { $0.progress?.startedCount != nil }
    }

    private var catalogCourses: [Course] {
        LibraryCatalog.courses(
            model.courses,
            filter: catalogFilter,
            sort: catalogSort,
            recentCourseIDs: Set(model.recentItems.map(\.courseId)),
            recentCourseOrder: model.recentItems.map(\.courseId)
        )
    }

    private var preferencePrefix: String {
        "medina.catalog.\(model.origin.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
    }

    private func restoreCatalogPreferences() {
        let defaults = UserDefaults.standard
        catalogFilter = LibraryFilter(rawValue: defaults.string(forKey: "\(preferencePrefix).filter") ?? "") ?? .all
        catalogSort = LibrarySort(rawValue: defaults.string(forKey: "\(preferencePrefix).sort") ?? "") ?? .libraryOrder
        if !model.courses.isEmpty && !hasReliableProgressSummary {
            catalogFilter = .all
            if catalogSort.requiresProgressSummary { catalogSort = .libraryOrder }
        }
    }

    private func saveCatalogPreference(_ value: String, key: String) {
        UserDefaults.standard.set(value, forKey: "\(preferencePrefix).\(key)")
    }

    private var offlineNotice: some View {
        HStack(spacing: 12) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.warning)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Can’t reach your Medina server")
                    .font(Theme.body(12.5, .semibold))
                Text(model.courses.isEmpty
                     ? "No saved library information is available yet. Connect to browse courses."
                     : "Showing saved library information. Playback requires the server.")
                    .font(Theme.body(11.5))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            if model.isWorking {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("Connecting")
            } else {
                Button {
                    Task { await model.connect() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Try connecting again")
                .accessibilityLabel("Try connecting again")
            }
            Button("Server Settings") { model.showConnectionSheet = true }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 22)
        .padding(.top, 12)
        .accessibilityElement(children: .contain)
    }

    // MARK: Toolbar controls

    private var connectionControls: some View {
        Menu {
            Section("Medina server") {
                Label(model.connectionMessage, systemImage: isConnected ? "checkmark.circle" : "wifi.slash")
                    .lineLimit(2)
                if model.status?.state == "scanning" {
                    Label("Scanning · \(model.status?.progress?.entriesVisited ?? 0) entries visited",
                          systemImage: "arrow.triangle.2.circlepath")
                }
                Button("Reconnect", systemImage: "arrow.clockwise") {
                    Task { await model.connect() }
                }
                .disabled(model.isWorking)
                Button("Rescan library", systemImage: "arrow.triangle.2.circlepath") {
                    Task { await model.rescan() }
                }
                .disabled(model.isWorking || model.currentClient == nil)
                Button("Server settings…", systemImage: "server.rack") {
                    model.showConnectionSheet = true
                }
            }
            Divider()
            SettingsLink { Label("Settings…", systemImage: "gearshape") }
        } label: {
            Label(
                model.status?.state == "scanning" ? "Scanning" : (isConnected ? "Connected" : "Offline"),
                systemImage: isConnected ? "network" : "wifi.slash"
            )
        }
        .accessibilityLabel("Server and connection options")
        .accessibilityValue(model.connectionMessage)
        .accessibilityIdentifier("library.server-menu")
        .help("Server status and maintenance")
    }

    private var searchField: some View {
        TextField("Search courses, lessons, and resources", text: $model.courseSearch)
            .textFieldStyle(.roundedBorder)
            .font(.body)
            .frame(width: 300)
            .focused($searchFocused)
            .accessibilityIdentifier("library.global-search")
            .onSubmit {
                if let first = model.searchResults.first {
                    Task { await model.openSearchResult(first) }
                }
            }
            .background(
                Button("") { searchFocused = true }
                    .keyboardShortcut("f", modifiers: .command)
                    .opacity(0)
                    .frame(width: 0, height: 0)
            )
    }

    private var isConnected: Bool {
        model.errorMessage == nil && model.connectionMessage.hasPrefix("Connected")
    }

    // MARK: Body

    @ViewBuilder private func pageBody(availableWidth: CGFloat) -> some View {
        if !query.isEmpty {
            searchBody
        } else if model.libraryDestination == .continueLearning {
            ContinueLearningView(model: model, availableWidth: availableWidth)
        } else {
            browsingBody(availableWidth: availableWidth)
        }
    }

    private func browsingBody(availableWidth: CGFloat) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                courseCatalog(availableWidth: max(0, availableWidth - 44))
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 22)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("library.destination.library")
    }

    @ViewBuilder private func courseCatalog(availableWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .lastTextBaseline) {
                Text("Courses")
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(catalogCourses.count) of \(model.courses.count)")
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryText)
                    .monospacedDigit()
            }
            catalogControls
            if model.courses.isEmpty && (model.isWorking || model.info == nil) && !model.connectionFailed {
                LazyVGrid(columns: LibraryCardGrid.columns(for: availableWidth), spacing: 22) {
                    ForEach(0..<8, id: \.self) { _ in CourseTileSkeleton() }
                }
                .accessibilityLabel("Loading courses")
            } else if model.courses.isEmpty {
                ContentUnavailableView("No courses indexed yet", systemImage: "tray",
                                       description: Text("Connect to a server with indexed course content, or rescan the library."))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 54)
            } else if catalogCourses.isEmpty {
                ContentUnavailableView("No courses match this filter", systemImage: "line.3.horizontal.decrease",
                                       description: Text("Choose All to see the full library."))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
            } else {
                LazyVGrid(columns: LibraryCardGrid.columns(for: availableWidth), spacing: 22) {
                    ForEach(catalogCourses) { course in
                        CourseCover(
                            course: course,
                            isLastOpened: course.id == model.selectedCourseID,
                            progress: course.progress,
                            client: model.currentClient,
                            onOpen: { Task { await model.openCourse(course) } }
                        )
                    }
                }
            }
        }
        .accessibilityIdentifier("library.all-courses")
    }

    private var catalogControls: some View {
        HStack(spacing: 8) {
            Picker("Progress filter", selection: $catalogFilter) {
                ForEach(LibraryFilter.allCases, id: \.rawValue) { filter in
                    Text(filter.title).tag(filter)
                        .disabled(filter != .all && !hasReliableProgressSummary)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .help(hasReliableProgressSummary
                  ? "Filter courses by saved progress"
                  : "Progress filters are unavailable until this server provides complete course progress data")

            Picker("Sort courses", selection: $catalogSort) {
                ForEach(LibrarySort.allCases, id: \.rawValue) { sort in
                    Text(sort.title).tag(sort)
                        .disabled(sort.requiresProgressSummary && !hasReliableProgressSummary)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .help(hasReliableProgressSummary
                  ? "Sort the course catalog"
                  : "Progress sorting is unavailable until this server provides complete course progress data")

            Spacer(minLength: 4)
        }
        .font(.body)
    }

    private func sectionTitle(_ title: String, subtitle: String?) -> some View {
        HStack(alignment: .lastTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("YOUR ROUTE")
                    .font(Theme.label(9))
                    .tracking(1.4)
                    .foregroundStyle(Theme.accentText)
                Text(title).font(Theme.display(21, .semibold))
            }
            Spacer()
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(Theme.body(11.5))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
            }
        }
    }

    // MARK: Search

    private var searchBody: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Search results").font(Theme.body(22, .semibold))
                        Text(resultSummary)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.secondaryText)
                    }
                    Spacer()
                    if model.searchUsesLocalFallback {
                        Chip("Course titles only", systemImage: "wifi.slash", tint: .orange)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)

                if let message = model.searchMessage {
                    Label(message, systemImage: model.searchUsesLocalFallback ? "exclamationmark.triangle" : "magnifyingglass")
                        .font(.callout)
                        .foregroundStyle(Theme.secondaryText)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
                }

                if model.searchResults.isEmpty && !model.searchIsLoading {
                    ContentUnavailableView("No matches", systemImage: "magnifyingglass",
                                           description: Text("Try a different title, lesson, section, or resource name."))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 34)
                } else {
                    ForEach(searchGroups, id: \.type) { group in
                        SearchResultGroup(type: group.type, items: group.items,
                                          client: model.currentClient,
                                          query: query,
                                          focusedSearchResultID: $focusedSearchResultID,
                                          isRefreshing: model.searchIsLoading) { result in
                            Task { await model.openSearchResult(result) }
                        }
                    }
                }
            }
            .padding(22)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("library.search-results")
        .onMoveCommand(perform: moveSearchFocus)
    }

    private func moveSearchFocus(_ direction: MoveCommandDirection) {
        let forward: Bool
        switch direction {
        case .down: forward = true
        case .up: forward = false
        default: return
        }
        guard !model.searchIsLoading else { return }
        let currentIndex = model.searchResults.firstIndex {
            "\($0.type):\($0.id)" == focusedSearchResultID
        }
        guard let index = LibraryCatalog.adjacentIndex(
            currentIndex: currentIndex,
            count: model.searchResults.count,
            forward: forward
        ) else { return }
        focusedSearchResultID = "\(model.searchResults[index].type):\(model.searchResults[index].id)"
    }

    private var resultSummary: String {
        let count = model.searchResults.count
        if model.searchIsLoading && count > 0 { return "Refreshing — currently showing \(count) results for “\(query)”…" }
        if model.searchIsLoading { return "Searching for “\(query)”…" }
        return "Showing \(count) \(count == 1 ? "result" : "results") for “\(query)”"
    }

    private var searchGroups: [(type: String, items: [SearchResult])] {
        let known = ["course", "lesson", "section"]
        var groups = known.compactMap { type -> (type: String, items: [SearchResult])? in
            let items = model.searchResults.filter { $0.type == type }
            return items.isEmpty ? nil : (type, items)
        }
        let resources = model.searchResults.filter { $0.type == "asset" || $0.type == "asset_directory" }
        if !resources.isEmpty { groups.append(("asset", resources)) }
        return groups
    }
}

private struct CourseListRow: View {
    let course: Course
    let isLastOpened: Bool
    let client: MedinaAPIClient?
    let onOpen: () -> Void

    private var gradient: [Color] { Theme.coverGradients[Theme.coverIndex(for: course.title)] }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 16) {
                ZStack {
                    LinearGradient(colors: gradient, startPoint: .topLeading, endPoint: .bottomTrailing)
                    AtlasContourLines(seed: course.title, opacity: 0.2)
                    Text(CourseName.monogram(course.title))
                        .font(.title2.weight(.medium))
                        .foregroundStyle(Theme.mediaText)
                    ServerThumbnail(path: course.thumbnailUrl, client: client)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                }
                .frame(width: 76, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 6) {
                    Text(CourseName.clean(course.title))
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.accentText)
                        .lineLimit(2)
                    HStack(spacing: 10) {
                        Text(courseProgressLabel(course.progress))
                            .font(.callout)
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(1)
                        if let progress = course.progress, progress.startedCount != nil, progress.totalCount > 0 {
                            ProgressBar(fraction: progress.fraction)
                                .frame(width: 100, height: 4)
                            Text("\(progress.completedCount)/\(progress.totalCount)")
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(Theme.secondaryText)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "chevron.right")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isLastOpened ? Theme.cardSelected : .clear,
                in: RoundedRectangle(cornerRadius: 8)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(CourseName.clean(course.title))
        .accessibilityValue(isLastOpened ? "Last opened. \(courseProgressLabel(course.progress))" : courseProgressLabel(course.progress))
        .accessibilityHint("Open course and resume learning")
        .help(course.originalName ?? course.title)
    }
}

private struct SearchResultGroup: View {
    let type: String
    let items: [SearchResult]
    let client: MedinaAPIClient?
    let query: String
    @FocusState.Binding var focusedSearchResultID: String?
    let isRefreshing: Bool
    let onOpen: (SearchResult) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(Theme.label(10))
                .tracking(1.2)
                .textCase(.uppercase)
                .foregroundStyle(Theme.secondaryText)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, result in
                    SearchResultRow(result: result, client: client, query: query,
                                    focusedSearchResultID: $focusedSearchResultID,
                                    isEnabled: !isRefreshing,
                                    onOpen: { onOpen(result) })
                    if index < items.count - 1 { Divider().padding(.leading, 66) }
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).stroke(Theme.hairline))
        }
        .accessibilityElement(children: .contain)
    }

    private var title: String {
        switch type {
        case "course": return "Courses"
        case "lesson": return "Lessons"
        case "section": return "Sections"
        default: return "Resources"
        }
    }
}

private struct SearchResultRow: View {
    let result: SearchResult
    let client: MedinaAPIClient?
    let query: String
    @FocusState.Binding var focusedSearchResultID: String?
    let isEnabled: Bool
    let onOpen: () -> Void
    @State private var hovering = false

    private var focusID: String { "\(result.type):\(result.id)" }

    private var highlightedTitle: Text {
        guard !query.isEmpty,
              let range = result.title.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return Text(result.title).foregroundColor(Theme.primaryText)
        }
        return Text(String(result.title[..<range.lowerBound])).foregroundColor(Theme.primaryText)
            + Text(String(result.title[range])).foregroundColor(Theme.accentText)
            + Text(String(result.title[range.upperBound...])).foregroundColor(Theme.primaryText)
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Theme.coverGradients[Theme.coverIndex(for: result.coursePath)].first?.opacity(0.7) ?? Theme.accent)
                    AtlasContourLines(seed: result.coursePath, opacity: 0.18)
                    Image(systemName: symbol)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Theme.mediaText)
                    ServerThumbnail(path: result.thumbnailUrl, client: client)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                }
                .frame(width: 46, height: 46)
                .clipped()

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text(result.type.capitalized)
                            .font(Theme.body(9.5, .bold))
                            .foregroundStyle(Theme.accentText)
                            .textCase(.uppercase)
                        highlightedTitle
                            .font(Theme.body(13.5, .semibold))
                            .lineLimit(1)
                    }
                    Text(CoursePathLabel(result.coursePath).joined)
                        .font(Theme.body(11.5))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(2)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(hovering || focusedSearchResultID == focusID
                        ? Theme.cardSelected.opacity(0.55) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focusedSearchResultID, equals: focusID)
        .disabled(!isEnabled)
        .onHover { hovering = $0 }
        .accessibilityLabel("\(result.type.capitalized), \(result.title)")
        .accessibilityValue(result.coursePath)
        .accessibilityHint(isEnabled ? "Open result" : "Results are refreshing for this search")
    }

    private var symbol: String {
        switch result.type {
        case "course": return "books.vertical.fill"
        case "lesson": return "play.fill"
        case "section": return "text.book.closed.fill"
        default: return "doc.fill"
        }
    }
}
