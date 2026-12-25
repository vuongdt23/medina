import SwiftUI
import MedinaCore
import MedinaPlayback

@main
struct MedinaApp: App {
    @State private var settings = AppSettings.shared

    init() {
        // Warm the real player client off the first lesson interaction and hand
        // the prepared handle to playback when its cache setting matches.
        let bufferMB = min(1024, max(16, UserDefaults.standard.object(forKey: "prefetchBufferMB") as? Int ?? 1024))
        PlaybackSession.prewarmMpv(prefetchBufferBytes: bufferMB * (1 << 20))
    }

    var body: some Scene {
        WindowGroup {
            LibraryWindow()
                .frame(minWidth: 480, minHeight: 360)
        }
        .commands {
            CommandGroup(replacing: .newItem) { }
            CommandGroup(before: .help) {
                Button("Keyboard Shortcuts") {
                    NotificationCenter.default.post(name: .medinaToggleShortcuts, object: nil)
                }
                .keyboardShortcut("/", modifiers: .command)
                Divider()
            }
        }
        Settings {
            AppSettingsView(settings: settings)
        }
    }
}

@MainActor
@Observable
final class LibraryModel {
    var origin = UserDefaults.standard.string(forKey: "serverOrigin") ?? "http://127.0.0.1:17843"
    var connectionMessage = "Not connected"
    var connectionFailed = false
    var showConnectionSheet = false
    var errorMessage: String?
    var info: SystemInfo?
    var libraries: [Library] = []
    var courses: [Course] = []
    var selectedCourseID: String? = UserDefaults.standard.string(forKey: "selectedCourseID")
    var tree: TreeNode? { didSet { outlineRevision &+= 1 } }
    var outlineRevision = 0
    var treeLoadingCourseID: String?
    var selectedItemID: String?
    var selectedAsset: TreeNode?
    var itemSelectionRevision = 0

    func selectItem(id: String) {
        selectedAsset = nil
        selectedItemID = id
        itemSelectionRevision += 1
    }

    func selectAsset(_ asset: TreeNode) {
        selectedAsset = asset
        selectedItemID = asset.id
        itemSelectionRevision += 1
    }
    func closeAssetPreview() {
        guard selectedAsset != nil else { return }
        selectedAsset = nil
        selectedItemID = lessonQueue?.current?.id
        itemSelectionRevision += 1
    }
    var status: IndexStatus?
    var playbackEngine: PlaybackSession?
    var lessonQueue: LessonQueue?
    var isWorking = false
    var courseProgress: CourseProgress = .empty
    var progressEnabled = false
    var thumbnailsEnabled = false
    var courseSearch = ""
    var searchResults: [SearchResult] = []
    var searchIsLoading = false
    var searchMessage: String?
    var searchUsesLocalFallback = false
    var recentItems: [RecentProgressItem] = []
    var recentIsLoading = false
    var recentMessage: String?
    /// A scheduled auto-advance shown as an "Up next" countdown over the player.
    struct PendingAdvance: Equatable {
        let lessonID: String
        let title: String
        let deadline: Date
        let seconds: Double
    }
    var pendingAdvance: PendingAdvance?
    private var pendingAdvanceQueue: LessonQueue?
    private var pendingAdvanceLesson: TreeNode?
    private var pendingAdvanceTask: Task<Void, Never>?
    var autoplayNext = UserDefaults.standard.object(forKey: "autoplayNext") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(autoplayNext, forKey: "autoplayNext")
            guard oldValue != autoplayNext else { return }
            if autoplayNext {
                if playbackEngine?.state == .ended {
                    advanceAfterNaturalEnd(markComplete: false)
                }
            } else {
                cancelPendingAdvance()
            }
        }
    }
    /// Which top-level screen is showing. The library grid is the anchor;
    /// opening a card pushes into a focused course workspace.
    enum Screen: Equatable { case library; case course(String) }
    var route: Screen = .library
    var libraryDestination: LibraryDestination? = .library
    private var lastReportedAt: Date = .distantPast
    private var lastReportedLessonID: String?
    private var profileID: UUID = {
        let key = "medinaProfileID"
        if let raw = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: raw) { return id }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return id
    }()
    private var client: MedinaAPIClient?
    var currentClient: MedinaAPIClient? { client }
    var profileIdentifier: String { profileID.uuidString }
    private var cache: LibraryCache?
    private var treeRequestToken = UUID()
    private var connectionToken = UUID()
    private var searchRequestToken = UUID()
    private var recentRequestToken = UUID()

    func connect() async {
        let token = UUID()
        connectionToken = token
        AppSettings.shared.logInfo("Connecting to \(origin)", category: "connection")
        isWorking = true
        defer { isWorking = false }
        do {
            let normalized = try ServerProfile.normalizedOrigin(origin)
            origin = normalized.absoluteString
            UserDefaults.standard.set(origin, forKey: "serverOrigin")
            let previousProfileOrigin = UserDefaults.standard.string(forKey: "profileOrigin")
            if previousProfileOrigin != origin {
                stopPlayback()
                route = .library
                profileID = UUID()
                UserDefaults.standard.set(profileID.uuidString, forKey: "medinaProfileID")
                UserDefaults.standard.set(origin, forKey: "profileOrigin")
                searchRequestToken = UUID()
                recentRequestToken = UUID()
                client = nil
                info = nil
                status = nil
                libraries = []
                courses = []
                tree = nil
                selectedCourseID = nil
                UserDefaults.standard.removeObject(forKey: "selectedCourseID")
                selectedItemID = nil
                selectedAsset = nil
                searchResults = []
                searchMessage = nil
                recentItems = []
                recentMessage = nil
            } else {
                client = nil
            }
            let profile = ServerProfile(id: profileID, origin: normalized)
            let cache = LibraryCache(profileID: profileID)
            self.cache = cache
            if let snapshot = cache.load() {
                libraries = snapshot.libraries
                courses = snapshot.courses
                if let selectedCourseID { tree = snapshot.trees[selectedCourseID] }
            }
            let api = MedinaAPIClient(profile: profile)
            try await api.health()
            guard connectionToken == token else { return }
            info = try await api.systemInfo()
            guard connectionToken == token else { return }
            progressEnabled = info?.capabilities?["progress"] == true
            thumbnailsEnabled = info?.capabilities?["thumbnails"] == true
            libraries = try await api.libraries()
            guard connectionToken == token else { return }
            guard let library = libraries.first else { throw MedinaAPIError.noLibrary }
            self.client = api
            self.status = try? await api.indexStatus()
            courses = try await api.courses(libraryID: library.id, profileID: progressEnabled ? profileIdentifier : nil)
            guard connectionToken == token else { return }
            connectionMessage = "Connected · API \(info?.apiVersion ?? "?")"
            connectionFailed = false
            AppSettings.shared.logInfo("Connected to Medina API \(info?.apiVersion ?? "?")", category: "connection")
            UserDefaults.standard.set(true, forKey: "hasConnectedSuccessfully")
            errorMessage = nil
            showConnectionSheet = false
            persistCache()
            await loadRecent()
            if !courseSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                await performLibrarySearch(courseSearch)
            }
            if let selectedCourseID {
                await loadTree(courseID: selectedCourseID, token: treeRequestToken)
                await loadProgress(courseID: selectedCourseID)
            }
        } catch {
            guard connectionToken == token else { return }
            connectionMessage = "Connection failed"
            connectionFailed = true
            AppSettings.shared.logInfo("Connection failed: \(error.localizedDescription)", category: "connection")
            errorMessage = error.localizedDescription
            if let cached = cache?.load() {
                libraries = cached.libraries
                courses = cached.courses
                if let selectedCourseID { tree = cached.trees[selectedCourseID] }
            }
            recentMessage = progressEnabled ? "Continue Watching is unavailable while offline." : nil
        }
    }

    /// The original file's extension: stream URLs carry none, and seek
    /// previews need it to identify the container.
    static func mediaExtension(of lesson: TreeNode) -> String? {
        if let ext = lesson.fileExtension?.trimmingCharacters(in: CharacterSet(charactersIn: ". ")), !ext.isEmpty {
            return ext
        }
        let fromName = ((lesson.originalName ?? "") as NSString).pathExtension
        return fromName.isEmpty ? nil : fromName
    }

    func playLesson(_ lesson: TreeNode) {
        guard lesson.type == "lesson", let client, let stream = lesson.streamUrl else { return }
        cancelPendingAdvance()
        if playbackEngine != nil { reportPlaybackProgress(force: true) }
        AppSettings.shared.logInfo("Starting lesson '\(lesson.title)' with libmpv", category: "playback")
        let queueStartedAt = ProcessInfo.processInfo.systemUptime
        let lessons = lessonQueue?.lessons ?? tree.map { CourseTree.lessons(in: $0) } ?? [lesson]
        let queueMilliseconds = Int((ProcessInfo.processInfo.systemUptime - queueStartedAt) * 1_000)
        AppSettings.shared.logInfo("Prepared playback queue: \(lessons.count) lessons in \(queueMilliseconds) ms", category: "playback-timing")
        lessonQueue = LessonQueue(lessons: lessons, startingAt: lesson.id)
        if playbackEngine == nil {
            let engine = PlaybackSession()
            engine.onNaturalEnd = { [weak self] in self?.advanceAfterNaturalEnd() }
            engine.onDiagnostic = { isDebug, message in
                if isDebug { AppSettings.shared.logDebug(message, category: "mpv") }
                else { AppSettings.shared.logInfo(message, category: "mpv") }
            }
            playbackEngine = engine
        }
        let saved = courseProgress.lessons[lesson.id]
        let resumeAt = (saved?.isEffectivelyComplete == false && (saved?.positionSeconds ?? 0) > 1)
            ? (saved?.positionSeconds ?? 0) : 0
        let subtitles = (lesson.subtitles ?? []).compactMap { subtitle -> PlaybackSubtitle? in
            guard let path = subtitle.contentUrl else { return nil }
            let filename = subtitle.originalName ?? (subtitle.title + (subtitle.fileExtension.map { ".\($0)" } ?? ""))
            return PlaybackSubtitle(url: client.resolve(path), filename: filename)
        }
        playbackEngine?.load(url: client.resolve(stream), title: lesson.title,
                             subtitles: subtitles, resumeAt: resumeAt,
                             prefetchBufferBytes: AppSettings.shared.prefetchBufferBytes,
                             sourceExtension: Self.mediaExtension(of: lesson))
        selectItem(id: lesson.id)
        lastReportedLessonID = nil
        lastReportedAt = .distantPast
    }

    /// Plays a lesson identified by id within the current tree (used by Resume
    /// and the outline rows). No-op when the id is not a playable lesson.
    func playLesson(id: String) {
        guard let tree, let lesson = CourseTree.lessons(in: tree).first(where: { $0.id == id }) else { return }
        playLesson(lesson)
    }

    /// The lesson the "Continue" affordance should start, if any.
    var resumeTarget: TreeNode? {
        guard let tree else { return nil }
        return CourseTree.resumeTarget(in: tree, progress: courseProgress)
    }

    func playNext() {
        cancelPendingAdvance()
        reportPlaybackProgress(force: true)
        guard var queue = lessonQueue, let lesson = queue.moveNext() else { return }
        lessonQueue = queue
        loadQueuedLesson(lesson)
    }

    func playPrevious() {
        cancelPendingAdvance()
        reportPlaybackProgress(force: true)
        guard var queue = lessonQueue, let lesson = queue.movePrevious() else { return }
        lessonQueue = queue
        loadQueuedLesson(lesson)
    }

    func stopPlayback() {
        cancelPendingAdvance()
        reportPlaybackProgress(force: true)
        AppSettings.shared.logInfo("Stopping lesson playback", category: "playback")
        let retiring = playbackEngine
        playbackEngine = nil
        lessonQueue = nil
        if let retiring { Task { await retiring.shutdown() } }
    }

    private func advanceAfterNaturalEnd(markComplete: Bool = true) {
        AppSettings.shared.logInfo("Natural end for lesson '\(lessonQueue?.current?.title ?? "unknown")'", category: "playback")
        // A lesson that played to its end is complete regardless of the
        // position the player last reported. Re-enabling auto-next after EOF
        // retries only the advance; it does not report completion twice.
        if markComplete { markCurrentLessonComplete() }
        guard var queue = lessonQueue, let current = queue.current,
              let next = queue.naturalEOF(for: current.id, autoplay: autoplayNext) else { return }
        // Give the learner a beat to breathe (or cancel) before moving on.
        cancelPendingAdvance()
        let seconds = 5.0
        pendingAdvanceQueue = queue
        pendingAdvanceLesson = next
        pendingAdvance = PendingAdvance(lessonID: next.id, title: next.title,
                                        deadline: Date().addingTimeInterval(seconds), seconds: seconds)
        pendingAdvanceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.commitPendingAdvance()
        }
    }

    /// Starts the queued "Up next" lesson immediately.
    func commitPendingAdvance() {
        guard let queue = pendingAdvanceQueue, let next = pendingAdvanceLesson else { return }
        cancelPendingAdvance()
        lessonQueue = queue
        loadQueuedLesson(next, userInitiated: false)
    }

    /// Dismisses the "Up next" countdown and stays on the finished lesson.
    func cancelPendingAdvance() {
        pendingAdvanceTask?.cancel()
        pendingAdvanceTask = nil
        pendingAdvanceQueue = nil
        pendingAdvanceLesson = nil
        pendingAdvance = nil
    }

    /// Reports the active lesson's position to the server, throttled to roughly
    /// once every 5 seconds unless `force` (stop, track change) is set.
    func reportPlaybackProgress(force: Bool = false) {
        guard progressEnabled, let client, let engine = playbackEngine,
              let lesson = lessonQueue?.current else { return }
        let now = Date()
        let switched = lastReportedLessonID != lesson.id
        guard force || switched || now.timeIntervalSince(lastReportedAt) >= 5 else { return }
        lastReportedAt = now
        lastReportedLessonID = lesson.id
        let position = engine.currentTime
        let duration = engine.duration
        AppSettings.shared.logDebug("Progress for '\(lesson.title)': \(Int(position))s / \(Int(duration))s", category: "progress")
        let alreadyComplete = courseProgress.lessons[lesson.id]?.completed == true
        let complete = alreadyComplete || (duration > 0 && position / duration >= 0.95)
        let record = LessonProgress(itemId: lesson.id, positionSeconds: position,
                                    durationSeconds: duration, completed: complete)
        updateLocalProgress(record)
        Task { [profileIdentifier] in
            do {
                let stored = try await client.putLessonProgress(id: lesson.id, profileID: profileIdentifier, record)
                guard self.profileIdentifier == profileIdentifier else { return }
                updateLocalProgress(stored)
                await loadRecent()
            } catch {
                // Progress is best effort; keep the optimistic local state.
            }
        }
    }

    private func markCurrentLessonComplete() {
        guard progressEnabled, let client, let lesson = lessonQueue?.current else { return }
        let duration = playbackEngine?.duration ?? 0
        let record = LessonProgress(itemId: lesson.id, positionSeconds: duration,
                                    durationSeconds: duration, completed: true)
        updateLocalProgress(record)
        lastReportedLessonID = lesson.id
        Task { [profileIdentifier] in
            do {
                let stored = try await client.putLessonProgress(id: lesson.id, profileID: profileIdentifier,
                                                                record, completed: true)
                guard self.profileIdentifier == profileIdentifier else { return }
                updateLocalProgress(stored)
                await loadRecent()
            } catch {
                // Natural-end completion remains reflected locally.
            }
        }
    }

    func markLessonCompleted(_ lesson: TreeNode) async throws {
        guard lesson.type == "lesson", progressEnabled, let client,
              let courseID = selectedCourseID else { return }
        let profileID = profileIdentifier
        var previous = courseProgress.progress(for: lesson.id) ?? LessonProgress(itemId: lesson.id)
        if lessonQueue?.current?.id == lesson.id, let playbackEngine {
            previous.positionSeconds = max(previous.positionSeconds, playbackEngine.currentTime)
            if playbackEngine.duration > 0 { previous.durationSeconds = playbackEngine.duration }
        }
        if previous.durationSeconds <= 0 {
            previous.durationSeconds = lesson.durationSeconds ?? 0
        }
        let record = previous.markingCompleted()
        let stored = try await client.putLessonProgress(id: lesson.id, profileID: profileID,
                                                        record, completed: true)
        guard self.profileIdentifier == profileID, self.selectedCourseID == courseID else { return }
        updateLocalProgress(stored)
        await loadRecent()
    }

    /// Optimistically folds a new record into the in-memory course progress so
    /// the outline and sidebar update immediately, before the server round-trip.
    private func updateLocalProgress(_ record: LessonProgress) {
        var next = courseProgress
        let wasComplete = next.lessons[record.itemId]?.isEffectivelyComplete ?? false
        next.lessons[record.itemId] = record
        let isComplete = record.isEffectivelyComplete
        if isComplete && !wasComplete {
            next.completedCount = min(next.totalCount == 0 ? next.completedCount + 1 : next.totalCount,
                                      next.completedCount + 1)
            outlineRevision &+= 1
        } else if !isComplete && wasComplete {
            next.completedCount = max(0, next.completedCount - 1)
            outlineRevision &+= 1
        }
        courseProgress = next
        updateSelectedCourseSummary(from: next)
    }

    private func updateSelectedCourseSummary(from progress: CourseProgress) {
        guard let selectedCourseID,
              let index = courses.firstIndex(where: { $0.id == selectedCourseID }) else { return }
        let percent = progress.totalCount > 0 ? Int((progress.fraction * 100).rounded()) : 0
        let startedCount = progress.lessons.values.filter {
            $0.completed || $0.positionSeconds > 0
        }.count
        courses[index].progress = CourseProgressSummary(completedCount: progress.completedCount,
                                                        totalCount: progress.totalCount,
                                                        percent: percent,
                                                        startedCount: startedCount)
    }

    private func loadQueuedLesson(_ lesson: TreeNode, userInitiated: Bool = true) {
        guard let client, let stream = lesson.streamUrl else { return }
        let subtitles = (lesson.subtitles ?? []).compactMap { subtitle -> PlaybackSubtitle? in
            guard let path = subtitle.contentUrl else { return nil }
            let filename = subtitle.originalName ?? (subtitle.title + (subtitle.fileExtension.map { ".\($0)" } ?? ""))
            return PlaybackSubtitle(url: client.resolve(path), filename: filename)
        }
        playbackEngine?.load(url: client.resolve(stream), title: lesson.title, subtitles: subtitles,
                             prefetchBufferBytes: AppSettings.shared.prefetchBufferBytes,
                             sourceExtension: Self.mediaExtension(of: lesson))
        if userInitiated {
            selectItem(id: lesson.id)
        } else {
            // Auto-advance must not dismiss navigation or interrupt a resource
            // preview the learner is currently reading.
            let selected = tree.flatMap { tree in
                CourseTree.outline(of: tree).first(where: { $0.id == selectedItemID })?.item
            }
            if selected?.type != "asset" {
                selectedAsset = nil
                selectedItemID = lesson.id
            }
        }
        lastReportedLessonID = nil
        lastReportedAt = .distantPast
    }

    func selectCourse(_ course: Course) async {
        let token = UUID()
        treeRequestToken = token
        selectedCourseID = course.id
        UserDefaults.standard.set(course.id, forKey: "selectedCourseID")
        selectedItemID = nil
        selectedAsset = nil
        courseProgress = .empty
        outlineRevision &+= 1
        if tree?.id != course.id { tree = nil }
        guard client != nil else {
            if let cached = cache?.load() { tree = cached.trees[course.id] }
            treeLoadingCourseID = nil
            return
        }
        treeLoadingCourseID = tree?.id == course.id ? nil : course.id
        await loadTree(courseID: course.id, token: token)
        await loadProgress(courseID: course.id)
    }

    /// Pushes into the course focus screen and loads its content. Switching to
    /// a different course stops any playback bound to the previous course.
    func openCourse(_ course: Course, autoPlay: Bool = true) async {
        if selectedCourseID != course.id { stopPlayback() }
        route = .course(course.id)
        await selectCourse(course)
        guard autoPlay, selectedCourseID == course.id,
              let tree, tree.id == course.id,
              let target = CourseTree.playbackTargetOnOpen(in: tree, progress: courseProgress) else { return }
        playLesson(target)
    }

    /// Returns to the library grid and stops playback — the player belongs to
    /// the course being left, so it must not carry over to another course.
    func backToLibrary() {
        stopPlayback()
        route = .library
        Task { await loadRecent() }
    }

    func performLibrarySearch(_ rawQuery: String) async {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = UUID()
        searchRequestToken = token
        guard !query.isEmpty else {
            searchResults = []
            searchIsLoading = false
            searchMessage = nil
            searchUsesLocalFallback = false
            return
        }

        searchIsLoading = true
        do { try await Task.sleep(for: .milliseconds(250)) }
        catch { return }
        guard searchRequestToken == token, !Task.isCancelled else { return }

        guard let client else {
            applyLocalSearch(query: query, message: "Offline — searching course titles only.")
            return
        }
        do {
            let response = try await client.search(query: query, limit: 100)
            guard searchRequestToken == token, courseSearch.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
            searchResults = response.items.filter {
                ["course", "lesson", "section", "asset", "asset_directory"].contains($0.type)
            }
            searchMessage = searchResults.isEmpty ? "No library items match “\(query)”." : nil
            searchUsesLocalFallback = false
            searchIsLoading = false
        } catch {
            guard searchRequestToken == token else { return }
            applyLocalSearch(query: query, message: "Global search is unavailable — showing matching course titles.")
        }
    }

    private func applyLocalSearch(query: String, message: String) {
        let lower = query.lowercased()
        searchResults = courses.compactMap { course -> SearchResult? in
            guard course.title.lowercased().contains(lower)
                    || CourseName.clean(course.title).lowercased().contains(lower)
                    || (course.originalName?.lowercased().contains(lower) ?? false) else { return nil }
            return SearchResult(id: course.id, type: "course", title: course.title,
                                originalName: course.originalName, courseId: course.id,
                                coursePath: CourseName.clean(course.title), streamUrl: nil,
                                thumbnailUrl: course.thumbnailUrl)
        }
        searchUsesLocalFallback = true
        searchMessage = searchResults.isEmpty ? "\(message) No course titles match “\(query)”." : message
        searchIsLoading = false
    }

    func loadRecent() async {
        let token = UUID()
        recentRequestToken = token
        guard progressEnabled, let client else {
            recentItems = []
            recentIsLoading = false
            return
        }
        recentIsLoading = recentItems.isEmpty
        do {
            let incoming = try await client.recentProgress(profileID: profileIdentifier, limit: 20)
            guard recentRequestToken == token else { return }
            recentItems = incoming.filter { !$0.completed }
            recentMessage = nil
            recentIsLoading = false
        } catch {
            guard recentRequestToken == token else { return }
            recentMessage = "Continue Watching could not be refreshed."
            recentIsLoading = false
        }
    }

    func openSearchResult(_ result: SearchResult) async {
        guard let course = courses.first(where: { $0.id == result.courseId || $0.id == result.id }) else { return }
        await openCourse(course, autoPlay: result.type == "course")
        guard let tree, tree.id == course.id else { return }
        switch result.type {
        case "lesson":
            playLesson(id: result.id)
        case "asset":
            if let item = CourseTree.item(id: result.id, in: tree) { selectAsset(item) }
        case "asset_directory":
            selectItem(id: result.id)
        case "section":
            selectItem(id: result.id)
        default:
            break
        }
    }

    func openRecent(_ item: RecentProgressItem) async {
        guard let course = courses.first(where: { $0.id == item.courseId }) else { return }
        await openCourse(course, autoPlay: false)
        let record = LessonProgress(itemId: item.itemId, positionSeconds: item.positionSeconds,
                                    durationSeconds: item.durationSeconds, completed: item.completed,
                                    updatedAt: item.updatedAt)
        updateLocalProgress(record)
        playLesson(id: item.itemId)
    }

    /// Fetches aggregate course progress for the active profile. Progress is a
    /// best-effort overlay; failures never block browsing or playback.
    func loadProgress(courseID: String) async {
        guard progressEnabled, let client else { return }
        do {
            let incoming = try await client.courseProgress(courseID: courseID, profileID: profileIdentifier)
            guard selectedCourseID == courseID else { return }
            courseProgress = incoming
            updateSelectedCourseSummary(from: incoming)
            outlineRevision &+= 1
        } catch {
            // Keep whatever we had; progress is non-essential.
        }
    }

    private func loadTree(courseID: String, token: UUID) async {
        guard let client else { return }
        if tree?.id != courseID { treeLoadingCourseID = courseID }
        defer {
            if treeRequestToken == token, treeLoadingCourseID == courseID {
                treeLoadingCourseID = nil
            }
        }
        do {
            let incoming = try await client.tree(courseID: courseID)
            guard treeRequestToken == token, selectedCourseID == courseID else { return }
            if let current = tree, current.id == incoming.id {
                tree = CourseTree.preservingCanonicalSections(old: current, new: incoming, scanInProgress: status?.state == "scanning")
            } else { tree = incoming }
            errorMessage = nil
            persistCache()
        } catch {
            guard treeRequestToken == token else { return }
            errorMessage = error.localizedDescription
        }
    }

    func refresh() async {
        guard let client else { await connect(); return }
        do {
            let previousState = status?.state
            let updatedStatus = try await client.indexStatus()
            guard self.client === client else { return }
            var updatedCourses = courses
            if let library = libraries.first {
                updatedCourses = try await client.courses(libraryID: library.id,
                                                          profileID: progressEnabled ? profileIdentifier : nil)
            }
            guard self.client === client else { return }
            status = updatedStatus
            courses = updatedCourses
            if connectionFailed {
                connectionFailed = false
                connectionMessage = "Connected · API \(info?.apiVersion ?? "?")"
                errorMessage = nil
            }
            await loadRecent()
            let refreshTree = updatedStatus.state == "scanning" || (previousState == "scanning" && updatedStatus.state != "scanning")
            if refreshTree, let selectedCourseID {
                await loadTree(courseID: selectedCourseID, token: treeRequestToken)
            }
            persistCache()
        } catch {
            errorMessage = error.localizedDescription
            connectionMessage = "Connection failed"
            connectionFailed = true
        }
    }

    func rescan() async {
        guard let client else { return }
        do { try await client.startScan(); await refresh() }
        catch {
            errorMessage = error.localizedDescription
        }
    }

    private func persistCache() {
        guard let cache else { return }
        cache.save(LibrarySnapshot(savedAt: Date(), libraries: libraries, courses: courses,
                                   trees: tree.map { [$0.id: $0] } ?? [:]))
    }
}

struct LibraryWindow: View {
    @State private var model = LibraryModel()
    @AppStorage(ColorThemePreset.storageKey) private var colorTheme = ColorThemePreset.forest.rawValue
    @State private var showsShortcuts = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Theme.canvas.ignoresSafeArea()
            if model.route == .library {
                LibraryHome(model: model)
                    .transition(.opacity)
            } else {
                CourseFocus(model: model)
                    .transition(.opacity)
            }
        }
        .overlay {
            if showsShortcuts {
                ShortcutsOverlay { showsShortcuts = false }
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.route)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: showsShortcuts)
        .tint(ColorThemePreset(rawValue: colorTheme)?.accent ?? Theme.accentColor)
        .foregroundStyle(Theme.primaryText)
        .onReceive(NotificationCenter.default.publisher(for: .medinaToggleShortcuts)) { _ in
            showsShortcuts.toggle()
        }
        .task {
            if ProcessInfo.processInfo.arguments.contains("--ui-testing-offline") {
                model.connectionMessage = "Offline"
                model.connectionFailed = true
            } else {
                await model.connect()
            }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(model.status?.state == "scanning" ? 1 : 10))
                await model.refresh()
            }
        }
        .sheet(isPresented: $model.showConnectionSheet) {
            ConnectionSetupView(model: model)
                .frame(width: 520, height: 440)
        }
        .alert("Medina", isPresented: Binding(get: { model.errorMessage != nil && !model.showConnectionSheet && !model.connectionFailed }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }
}

struct ConnectionSetupView: View {
    @Bindable var model: LibraryModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Image(systemName: "books.vertical.fill")
                    .font(.system(size: 34)).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Connect to Medina").font(.title2).bold()
                    Text("Enter the address of your self-hosted server.").foregroundStyle(Theme.secondaryText)
                }
                Spacer()
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Server address").font(.headline)
                TextField("http://127.0.0.1:17843", text: $model.origin)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .onSubmit { Task { await model.connect() } }
                Text("Use the server’s origin only (for example, http://192.168.1.20:17843). Medina connects directly; it does not install or start the server.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            }

            if model.isWorking {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Testing connection…").foregroundStyle(Theme.secondaryText)
                }
            } else if let error = model.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.error).fixedSize(horizontal: false, vertical: true)
            } else if model.connectionMessage.hasPrefix("Connected"), let info = model.info {
                VStack(alignment: .leading, spacing: 8) {
                    Label(model.connectionMessage, systemImage: "checkmark.circle.fill").foregroundStyle(Theme.success)
                    Text("Medina \(info.version ?? "") · API \(info.apiVersion ?? "?")").font(.caption).foregroundStyle(Theme.secondaryText)
                    if let capabilities = info.capabilities {
                        Text(capabilitySummary(capabilities)).font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                }
            }

            Spacer(minLength: 0)
            HStack {
                Button("Continue Offline") {
                    model.showConnectionSheet = false
                    dismiss()
                }
                .help("Browse any previously cached library metadata")
                Spacer()
                Button("Connect") { Task { await model.connect() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isWorking)
            }
        }
        .padding(28)
        .background(.regularMaterial)
    }

    private func capabilitySummary(_ capabilities: [String: Bool]) -> String {
        let supported = capabilities.filter(\.value).keys.sorted()
        return supported.isEmpty ? "No optional capabilities reported" : "Available: " + supported.joined(separator: ", ")
    }
}
