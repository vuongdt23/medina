import SwiftUI
import MedinaCore

/// The redesigned Library homepage keeps discovery, resuming, and course
/// browsing in one stable vertical hierarchy. Non-empty search replaces the
/// shelves with grouped global results while preserving the top bar.
struct LibraryHome: View {
    @Bindable var model: LibraryModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool
    @FocusState private var focusedSearchResultID: String?
    @State private var catalogFilter: LibraryFilter = .all
    @State private var catalogSort: LibrarySort = .libraryOrder
    @State private var usesListLayout = false
    @State private var restoreSearchFocus = false
    @State private var showsAllRecentItems = false

    private var query: String {
        model.courseSearch.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Theme.hairline(scheme).frame(height: 1)
            if model.connectionFailed {
                offlineNotice
            }
            pageBody
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .font(Theme.body(13))
        .background(Theme.canvas(scheme))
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
        .onChange(of: usesListLayout) { _, value in saveCatalogPreference(value ? "list" : "grid", key: "layout") }
        .onChange(of: model.courseSearch) { _, _ in focusedSearchResultID = nil }
        .onChange(of: model.courses) { _, courses in
            guard !courses.isEmpty, !hasReliableProgressSummary else { return }
            catalogFilter = .all
            if catalogSort == .progress { catalogSort = .libraryOrder }
        }
        .onChange(of: model.recentItems) { _, _ in showsAllRecentItems = false }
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
            recentCourseIDs: Set(model.recentItems.map(\.courseId))
        )
    }

    private var preferencePrefix: String {
        "medina.catalog.\(model.origin.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
    }

    private func restoreCatalogPreferences() {
        let defaults = UserDefaults.standard
        catalogFilter = LibraryFilter(rawValue: defaults.string(forKey: "\(preferencePrefix).filter") ?? "") ?? .all
        catalogSort = LibrarySort(rawValue: defaults.string(forKey: "\(preferencePrefix).sort") ?? "") ?? .libraryOrder
        let savedLayout = defaults.string(forKey: "\(preferencePrefix).layout")
        usesListLayout = savedLayout.map { $0 == "list" } ?? false
        if !model.courses.isEmpty && !hasReliableProgressSummary {
            catalogFilter = .all
            if catalogSort == .progress { catalogSort = .libraryOrder }
        }
    }

    private func saveCatalogPreference(_ value: String, key: String) {
        UserDefaults.standard.set(value, forKey: "\(preferencePrefix).\(key)")
    }

    private var offlineNotice: some View {
        HStack(spacing: 12) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Can’t reach your Medina server")
                    .font(Theme.body(12.5, .semibold))
                Text(model.courses.isEmpty
                     ? "No saved library information is available yet. Connect to browse courses."
                     : "Showing saved library information. Playback requires the server.")
                    .font(Theme.body(11.5))
                    .foregroundStyle(.secondary)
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
        .background(Theme.card(scheme), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 22)
        .padding(.top, 12)
        .accessibilityElement(children: .contain)
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "play.rectangle.fill")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Theme.accentText(scheme))
                    .frame(width: 38, height: 38)
                    .background(Theme.cardSelected(scheme), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 2) {
                    Text("MEDINA")
                        .font(Theme.label(9))
                        .tracking(1.1)
                        .foregroundStyle(.secondary)
                    Text(model.libraries.first?.name ?? "Library")
                        .font(Theme.body(22, .semibold))
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                connectionControls
            }
            searchField
        }
        .padding(.horizontal, 22)
        .padding(.top, 16)
        .padding(.bottom, 14)
        .background(Theme.canvas(scheme))
        .accessibilityElement(children: .contain)
    }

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
            HStack(spacing: 7) {
                Circle()
                    .fill(isConnected ? Theme.doneColor(scheme) : Color.orange)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(model.status?.state == "scanning" ? "Scanning" : (isConnected ? "Connected" : "Offline"))
                    .font(Theme.body(12, .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 9)
            .frame(minHeight: 34)
            .background(Theme.canvas(scheme), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Server and connection options")
        .accessibilityValue(model.connectionMessage)
        .help("Server status and maintenance")
    }

    private var isConnected: Bool {
        model.errorMessage == nil && model.connectionMessage.hasPrefix("Connected")
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("Search courses, lessons, sections, and resources", text: $model.courseSearch)
                .textFieldStyle(.plain)
                .font(Theme.body(13.5))
                .focused($searchFocused)
                .onSubmit {
                    if let first = model.searchResults.first {
                        Task { await model.openSearchResult(first) }
                    }
                }
            if model.searchIsLoading {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("Searching")
            }
            if !model.courseSearch.isEmpty {
                Button {
                    model.courseSearch = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear library search")
            } else {
                Text("⌘F")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Theme.hairline(scheme), in: RoundedRectangle(cornerRadius: 5))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Theme.canvas(scheme), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline(scheme)))
        .frame(maxWidth: 620, alignment: .leading)
        .background(
            Button("") { searchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
        )
    }

    // MARK: Body

    @ViewBuilder private var pageBody: some View {
        if query.isEmpty {
            browsingBody
        } else {
            searchBody
        }
    }

    private var browsingBody: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                greeting
                if model.recentIsLoading && model.recentItems.isEmpty {
                    continueSkeleton
                } else if !model.recentItems.isEmpty {
                    continueWatching
                }
                courseCatalog
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 22)
            .background(alignment: .top) { heroBackdrop }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("library.browse")
    }

    /// A time-of-day welcome with a factual summary of where the learner is.
    private var greeting: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Self.greetingText(for: Date()))
                .font(Theme.display(30, .semibold))
                .accessibilityAddTraits(.isHeader)
            if let summary = librarySummary {
                Text(summary)
                    .font(Theme.body(13))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.top, 4)
    }

    static func greetingText(for date: Date) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 5..<12: return "Good morning"
        case 12..<18: return "Good afternoon"
        default: return "Good evening"
        }
    }

    private var librarySummary: String? {
        guard !model.courses.isEmpty else { return nil }
        let inProgress = model.courses.filter {
            guard let p = $0.progress, p.totalCount > 0 else { return false }
            return p.completedCount < p.totalCount && (p.completedCount > 0 || (p.startedCount ?? 0) > 0)
        }.count
        let done = model.courses.filter {
            guard let p = $0.progress, p.totalCount > 0 else { return false }
            return p.completedCount >= p.totalCount
        }.count
        var parts = ["\(model.courses.count) course\(model.courses.count == 1 ? "" : "s") in your library"]
        if hasReliableProgressSummary {
            if inProgress > 0 { parts.append("\(inProgress) in progress") }
            if done > 0 { parts.append("\(done) completed") }
        }
        return parts.joined(separator: " · ")
    }

    /// Soft, blurred artwork from the most recent lesson washes the top of the
    /// page with that course's colour, fading into the canvas.
    @ViewBuilder private var heroBackdrop: some View {
        if let item = model.recentItems.first {
            let course = model.courses.first(where: { $0.id == item.courseId })
            ZStack {
                LinearGradient(colors: Theme.coverGradients[Theme.coverIndex(for: course?.title ?? item.coursePath)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .opacity(0.5)
                Color.clear
                    .overlay { ServerThumbnail(path: item.thumbnailUrl ?? course?.thumbnailUrl, client: model.currentClient) }
                    .clipped()
            }
            .frame(height: 460)
            .blur(radius: 70)
            .opacity(scheme == .dark ? 0.42 : 0.3)
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black.opacity(0.6), location: 0.45),
                                         .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            .padding(.horizontal, -60)
            .padding(.top, -80)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(.opacity)
        }
    }

    /// Per-course note for tiles: time left in that course's latest lesson.
    private var resumeNotes: [String: String] {
        var notes: [String: String] = [:]
        for item in model.recentItems where notes[item.courseId] == nil && !item.completed {
            let remaining = max(0, item.durationSeconds - item.positionSeconds)
            if item.durationSeconds > 0, item.positionSeconds > 1, let left = Duration.lessonLabel(seconds: remaining) {
                notes[item.courseId] = "\(left) left in \(item.title)"
            } else {
                notes[item.courseId] = "Up next: \(item.title)"
            }
        }
        return notes
    }

    private var continueSkeleton: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Continue learning", subtitle: "Loading recent lessons…")
            HStack(spacing: 0) {
                SkeletonBlock(height: 196, radius: 0).frame(width: 330)
                VStack(alignment: .leading, spacing: 10) {
                    SkeletonBlock(width: 120, height: 10)
                    SkeletonBlock(width: 280, height: 20)
                    SkeletonBlock(width: 180, height: 10)
                    Spacer()
                    HStack {
                        SkeletonBlock(width: 90, height: 12)
                        Spacer()
                        SkeletonBlock(width: 110, height: 36, radius: 18)
                    }
                }
                .padding(22)
            }
            .frame(height: 196)
            .background(Theme.card(scheme))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shimmering()
            .accessibilityLabel("Loading your recent lesson")
        }
    }

    private var continueWatching: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .lastTextBaseline, spacing: 12) {
                Text("Continue learning")
                    .font(Theme.body(22, .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let recentMessage = model.recentMessage {
                    Text(recentMessage)
                        .font(Theme.body(11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                }
            }

            if let latest = model.recentItems.first {
                if model.recentItems.count == 1 {
                    ResumeLessonSpotlight(item: latest, client: model.currentClient) {
                        Task { await model.openRecent(latest) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 14) {
                            ResumeLessonSpotlight(item: latest, client: model.currentClient) {
                                Task { await model.openRecent(latest) }
                            }
                            .frame(minWidth: 420, maxWidth: .infinity)
                            recentLessonRail(usesInternalScroll: true).frame(width: 258)
                        }
                        .frame(height: 218)

                        VStack(alignment: .leading, spacing: 13) {
                            ResumeLessonSpotlight(item: latest, client: model.currentClient) {
                                Task { await model.openRecent(latest) }
                            }
                            .frame(maxWidth: .infinity)
                            recentLessonRail(usesInternalScroll: false)
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("library.continue-watching")
    }

    @ViewBuilder private func recentLessonRail(usesInternalScroll: Bool) -> some View {
        let additionalItems = Array(model.recentItems.dropFirst())
        let visibleItems = showsAllRecentItems ? additionalItems : Array(additionalItems.prefix(3))
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("ALSO IN PROGRESS")
                    .font(Theme.label(9))
                    .tracking(1)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "%02d", additionalItems.count))
                    .font(Theme.label(9))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
            if showsAllRecentItems && usesInternalScroll {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 2) {
                        ForEach(additionalItems) { item in
                            RecentLessonRow(item: item, client: model.currentClient) {
                                Task { await model.openRecent(item) }
                            }
                        }
                    }
                }
                .frame(maxHeight: 180)
                .scrollIndicators(.automatic)
            } else {
                ForEach(visibleItems) { item in
                    RecentLessonRow(item: item, client: model.currentClient) {
                        Task { await model.openRecent(item) }
                    }
                }
            }
            if additionalItems.count > 3 {
                Button(showsAllRecentItems ? "Show fewer" : "Show all \(additionalItems.count) lessons") {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                        showsAllRecentItems.toggle()
                    }
                }
                .buttonStyle(.plain)
                .font(Theme.body(11, .medium))
                .foregroundStyle(Theme.accentText(scheme))
                .padding(.top, 1)
                .accessibilityHint(showsAllRecentItems ? "Collapse the recent lesson list" : "Expand the recent lesson list")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Theme.card(scheme), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).stroke(Theme.hairline(scheme)))
    }

    @ViewBuilder private var courseCatalog: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .lastTextBaseline) {
                Text("All courses")
                    .font(Theme.body(22, .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(catalogCourses.count) of \(model.courses.count)")
                    .font(Theme.body(12, .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            catalogControls
            if model.courses.isEmpty && (model.isWorking || model.info == nil) && !model.connectionFailed {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 360), spacing: 20)], spacing: 22) {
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
                if usesListLayout {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(catalogCourses.enumerated()), id: \.element.id) { index, course in
                            CourseListRow(course: course, isLastOpened: course.id == model.selectedCourseID,
                                          client: model.currentClient) {
                                Task { await model.openCourse(course) }
                            }
                            if index < catalogCourses.count - 1 {
                                Theme.hairline(scheme).frame(height: 1).padding(.leading, 84)
                            }
                        }
                    }
                } else {
                    let notes = resumeNotes
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 360), spacing: 20)], spacing: 22) {
                        ForEach(catalogCourses) { course in
                            CourseCover(
                                course: course,
                                isLastOpened: course.id == model.selectedCourseID,
                                progress: course.progress,
                                client: model.currentClient,
                                resumeNote: notes[course.id],
                                onOpen: { Task { await model.openCourse(course) } }
                            )
                        }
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
                        .disabled(sort == .progress && !hasReliableProgressSummary)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .help(hasReliableProgressSummary ? "Sort the course catalog" : "Progress sorting is unavailable")

            Spacer(minLength: 4)
            Picker("Catalog layout", selection: $usesListLayout) {
                Image(systemName: "square.grid.2x2").font(.system(size: 12)).tag(false)
                Image(systemName: "list.bullet").font(.system(size: 12)).tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 76)
            .accessibilityLabel("Catalog layout")
        }
        .font(.system(size: 12))
    }

    private func sectionTitle(_ title: String, subtitle: String?) -> some View {
        HStack(alignment: .lastTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("YOUR ROUTE")
                    .font(Theme.label(9))
                    .tracking(1.4)
                    .foregroundStyle(Theme.accentText(scheme))
                Text(title).font(Theme.display(21, .semibold))
            }
            Spacer()
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(Theme.body(11.5))
                    .foregroundStyle(.secondary)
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
                            .foregroundStyle(.secondary)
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
                        .foregroundStyle(.secondary)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.card(scheme), in: RoundedRectangle(cornerRadius: 10))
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
    @Environment(\.colorScheme) private var scheme
    @State private var isHovering = false

    private var gradient: [Color] { Theme.coverGradients[Theme.coverIndex(for: course.title)] }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 15) {
                ZStack {
                    LinearGradient(colors: gradient, startPoint: .topLeading, endPoint: .bottomTrailing)
                    AtlasContourLines(seed: course.title, opacity: 0.2)
                    Text(CourseName.monogram(course.title))
                        .font(Theme.display(22, .medium))
                        .foregroundStyle(.white)
                    ServerThumbnail(path: course.thumbnailUrl, client: client)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                }
                .frame(width: 58, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(CourseName.clean(course.title))
                            .font(Theme.display(15, .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if isLastOpened {
                            Text("LAST OPENED")
                                .font(Theme.label(8))
                                .tracking(0.5)
                                .foregroundStyle(Theme.accentText(scheme))
                        }
                    }
                    HStack(spacing: 9) {
                        Text(courseProgressLabel(course.progress))
                            .font(Theme.body(11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if let progress = course.progress, progress.startedCount != nil, progress.totalCount > 0 {
                            ProgressBar(fraction: progress.fraction)
                                .frame(width: 84, height: 4)
                            Text("\(progress.completedCount)/\(progress.totalCount)")
                                .font(Theme.label(9))
                                .monospacedDigit()
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isLastOpened ? Theme.cardSelected(scheme) : (isHovering ? Theme.card(scheme) : .clear),
                in: RoundedRectangle(cornerRadius: 8)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityLabel(CourseName.clean(course.title))
        .accessibilityValue(isLastOpened ? "Last opened. \(courseProgressLabel(course.progress))" : courseProgressLabel(course.progress))
        .accessibilityHint("Open course and resume learning")
        .help(course.originalName ?? course.title)
    }
}

private struct ResumeLessonSpotlight: View {
    let item: RecentProgressItem
    let client: MedinaAPIClient?
    let onResume: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    private var path: CoursePathLabel { CoursePathLabel(item.coursePath) }

    var body: some View {
        Button(action: onResume) {
            HStack(spacing: 0) {
                artwork
                    .frame(width: 330)
                VStack(alignment: .leading, spacing: 0) {
                    Text(path.course)
                        .font(Theme.body(12, .medium))
                        .foregroundStyle(Theme.accentText(scheme))
                        .lineLimit(1)
                    Text(item.title)
                        .font(Theme.display(23, .semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .foregroundStyle(.primary)
                        .padding(.top, 6)
                    if let section = path.section {
                        Label(section, systemImage: "list.bullet.indent")
                            .font(Theme.body(12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .padding(.top, 8)
                    }
                    Spacer(minLength: 12)
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(primaryTimeLabel)
                                .font(Theme.body(13, .semibold))
                                .foregroundStyle(.primary)
                                .monospacedDigit()
                            Text(secondaryTimeLabel)
                                .font(Theme.body(11))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Spacer(minLength: 8)
                        Label("Resume", systemImage: "play.fill")
                            .font(Theme.body(13, .semibold))
                            .foregroundStyle(scheme == .dark ? Color(red: 0.06, green: 0.09, blue: 0.07) : Theme.actionLabel)
                            .padding(.horizontal, 18)
                            .frame(height: 36)
                            .background { Capsule().fill(Theme.accentColor(scheme)).brightness(isHovering ? 0.05 : 0) }
                            .shadow(color: Theme.accent.opacity(isHovering ? 0.4 : 0.22), radius: isHovering ? 10 : 5, y: 2)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 196)
            .background(Theme.card(scheme))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.hairline(scheme)))
            .shadow(color: .black.opacity(isHovering ? 0.14 : 0.06), radius: isHovering ? 16 : 8, y: isHovering ? 6 : 3)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isHovering)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityLabel("Resume \(item.title)")
        .accessibilityValue("\(Int(item.fraction * 100)) percent played, \(path.joined), \(primaryTimeLabel)")
        .help("Resume \(item.title) at \(Duration.lessonLabel(seconds: item.positionSeconds) ?? "the saved position")")
    }

    /// Artwork is laid out in an overlay so a wide thumbnail can never push
    /// the badge or progress out of the visible frame.
    private var artwork: some View {
        Color.clear
            .overlay {
                ZStack {
                    LinearGradient(colors: Theme.coverGradients[Theme.coverIndex(for: path.course)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    AtlasContourLines(seed: path.course, opacity: 0.25)
                    ServerThumbnail(path: item.thumbnailUrl, client: client)
                }
            }
            .overlay {
                LinearGradient(colors: [.black.opacity(0.05), .black.opacity(isHovering ? 0.38 : 0.22)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay {
                ArtworkPlayBadge(size: 52)
                    .scaleEffect(isHovering ? 1.06 : 1)
            }
            .overlay(alignment: .bottom) {
                if item.durationSeconds > 0 {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(.white.opacity(0.25))
                            Rectangle().fill(Theme.accentSoft)
                                .frame(width: geo.size.width * min(1, max(0, item.fraction)))
                        }
                    }
                    .frame(height: 4)
                }
            }
            .clipped()
    }

    private var primaryTimeLabel: String {
        let remaining = max(0, item.durationSeconds - item.positionSeconds)
        if item.durationSeconds > 0, item.positionSeconds > 1,
           let left = Duration.lessonLabel(seconds: remaining) {
            return "\(left) left"
        }
        if let total = Duration.lessonLabel(seconds: item.durationSeconds) { return "\(total) lesson" }
        return "Pick up where you left off"
    }

    private var secondaryTimeLabel: String {
        if item.durationSeconds > 0, item.positionSeconds > 1 {
            return "\(Int((item.fraction * 100).rounded()))% watched · \(Duration.lessonLabel(seconds: item.positionSeconds) ?? "0:00") of \(Duration.lessonLabel(seconds: item.durationSeconds) ?? "--:--")"
        }
        return "Not started yet"
    }
}

private struct RecentLessonRow: View {
    let item: RecentProgressItem
    let client: MedinaAPIClient?
    let onResume: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        Button(action: onResume) {
            HStack(spacing: 9) {
                ZStack {
                    LinearGradient(colors: Theme.coverGradients[Theme.coverIndex(for: item.coursePath)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    AtlasContourLines(seed: item.coursePath, opacity: 0.20)
                    ServerThumbnail(path: item.thumbnailUrl, client: client)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                }
                .frame(width: 48, height: 42)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                    Text(CoursePathLabel(item.coursePath).course)
                        .font(Theme.body(10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if item.durationSeconds > 0 {
                        ProgressBar(fraction: item.fraction)
                    }
                }
                Spacer(minLength: 2)
                Image(systemName: "play.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Theme.accentText(scheme))
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 6)
            .background(hovering ? Theme.cardSelected(scheme).opacity(0.6) : .clear,
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("Resume \(item.title)")
        .accessibilityValue("\(Int(item.fraction * 100)) percent played, \(CoursePathLabel(item.coursePath).joined)")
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
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(Theme.label(10))
                .tracking(1.2)
                .textCase(.uppercase)
                .foregroundStyle(.secondary)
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
            .background(Theme.card(scheme), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).stroke(Theme.hairline(scheme)))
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
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    private var focusID: String { "\(result.type):\(result.id)" }

    private var highlightedTitle: Text {
        guard !query.isEmpty,
              let range = result.title.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return Text(result.title).foregroundColor(.primary)
        }
        return Text(String(result.title[..<range.lowerBound])).foregroundColor(.primary)
            + Text(String(result.title[range])).foregroundColor(Theme.accentText(scheme))
            + Text(String(result.title[range.upperBound...])).foregroundColor(.primary)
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
                        .foregroundStyle(.white)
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
                            .foregroundStyle(Theme.accentText(scheme))
                            .textCase(.uppercase)
                        highlightedTitle
                            .font(Theme.body(13.5, .semibold))
                            .lineLimit(1)
                    }
                    Text(CoursePathLabel(result.coursePath).joined)
                        .font(Theme.body(11.5))
                        .foregroundStyle(.secondary)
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
                        ? Theme.cardSelected(scheme).opacity(0.55) : Color.clear)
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
