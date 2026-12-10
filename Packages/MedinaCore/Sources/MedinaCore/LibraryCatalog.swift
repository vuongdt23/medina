import Foundation

public enum LibraryFilter: String, CaseIterable, Hashable, Sendable {
    case all
    case inProgress
    case notStarted
    case completed

    public var title: String {
        switch self {
        case .all: "All"
        case .inProgress: "In Progress"
        case .notStarted: "Not Started"
        case .completed: "Completed"
        }
    }

    public var symbol: String {
        switch self {
        case .all: "books.vertical"
        case .inProgress: "play.circle"
        case .notStarted: "circle"
        case .completed: "checkmark.circle"
        }
    }
}

public enum LibrarySort: String, CaseIterable, Hashable, Sendable {
    case libraryOrder
    case title
    case progress

    public var title: String {
        switch self {
        case .libraryOrder: "Library Order"
        case .title: "Title"
        case .progress: "Progress"
        }
    }
}

public enum LibraryCatalog {
    public static func adjacentIndex(currentIndex: Int?, count: Int, forward: Bool) -> Int? {
        guard count > 0 else { return nil }
        guard let currentIndex else { return forward ? 0 : count - 1 }
        let current = min(max(currentIndex, 0), count - 1)
        return min(max(current + (forward ? 1 : -1), 0), count - 1)
    }

    /// Returns the neighboring recent-item index, clamped to the shelf bounds.
    public static func adjacentRecentIndex(currentIndex: Int, count: Int, forward: Bool) -> Int? {
        adjacentIndex(currentIndex: currentIndex, count: count, forward: forward)
    }

    public static func courses(
        _ courses: [Course],
        filter: LibraryFilter,
        sort: LibrarySort,
        recentCourseIDs: Set<String> = []
    ) -> [Course] {
        let filtered = filter == .all ? courses : courses.filter {
            state(of: $0, recentCourseIDs: recentCourseIDs) == filter
        }
        switch sort {
        case .libraryOrder:
            return filtered
        case .title:
            return filtered.sorted(by: titlePrecedes)
        case .progress:
            return filtered.sorted { lhs, rhs in
                let leftFraction = lhs.progress?.fraction ?? 0
                let rightFraction = rhs.progress?.fraction ?? 0
                if leftFraction != rightFraction { return leftFraction > rightFraction }
                return titlePrecedes(lhs, rhs)
            }
        }
    }

    private static func titlePrecedes(_ lhs: Course, _ rhs: Course) -> Bool {
        let leftTitle = CourseName.clean(lhs.title)
        let rightTitle = CourseName.clean(rhs.title)
        let comparison = leftTitle.compare(
            rightTitle,
            options: [.numeric, .caseInsensitive],
            range: nil,
            locale: Locale(identifier: "en_US_POSIX")
        )
        if comparison != .orderedSame { return comparison == .orderedAscending }
        return lhs.id < rhs.id
    }

    /// Returns nil when the available progress data cannot support a truthful
    /// state. A bounded recent feed can identify some started courses, but it
    /// cannot prove that courses absent from that feed have not been started.
    public static func state(of course: Course, recentCourseIDs: Set<String> = []) -> LibraryFilter? {
        if let progress = course.progress {
            let isComplete = progress.totalCount > 0
                ? progress.completedCount >= progress.totalCount
                : progress.totalCount <= 0 && progress.percent >= 100
            if isComplete { return .completed }
            guard progress.totalCount > 0 else { return nil }
            if progress.completedCount > 0 { return .inProgress }
            if let startedCount = progress.startedCount {
                return startedCount > 0 ? .inProgress : .notStarted
            }
        }
        return recentCourseIDs.contains(course.id) ? .inProgress : nil
    }
}
