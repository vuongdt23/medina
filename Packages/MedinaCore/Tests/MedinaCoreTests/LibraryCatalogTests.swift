import XCTest
@testable import MedinaCore

final class LibraryCatalogTests: XCTestCase {
    func testRecentPartialCourseIsInProgressEvenWithZeroCompletedLessons() {
        let course = Course(
            id: "partial",
            title: "Partially watched",
            progress: CourseProgressSummary(completedCount: 0, totalCount: 4, percent: 0, startedCount: 1)
        )

        XCTAssertEqual(LibraryCatalog.state(of: course), .inProgress)
    }

    func testCompletionWinsOverRecentCourseClassification() {
        let countComplete = Course(
            id: "count-complete",
            title: "Count complete",
            progress: CourseProgressSummary(completedCount: 3, totalCount: 2, percent: 0, startedCount: 3)
        )
        let percentComplete = Course(
            id: "percent-complete",
            title: "Percent complete",
            progress: CourseProgressSummary(completedCount: 0, totalCount: 0, percent: 100, startedCount: 2)
        )

        XCTAssertEqual(LibraryCatalog.state(of: countComplete, recentCourseIDs: [countComplete.id]), .completed)
        XCTAssertEqual(LibraryCatalog.state(of: percentComplete, recentCourseIDs: [percentComplete.id]), .completed)
    }

    func testTitleSortUsesCleanedNaturalCaseInsensitiveNames() {
        let courses = [
            Course(id: "ten", title: "Course 10"),
            Course(id: "two", title: "[FreeCourseSite.com] Udemy - Course 2"),
            Course(id: "one", title: "course 1"),
        ]

        XCTAssertEqual(
            LibraryCatalog.courses(courses, filter: .all, sort: .title).map(\.id),
            ["one", "two", "ten"]
        )
    }

    func testDescendingTitleSortUsesCleanedNaturalNamesAndStableTies() {
        let courses = [
            Course(id: "one", title: "course 1"),
            Course(id: "ten", title: "Course 10"),
            Course(id: "two", title: "[FreeCourseSite.com] Udemy - Course 2"),
        ]

        XCTAssertEqual(
            LibraryCatalog.courses(courses, filter: .all, sort: .titleDescending).map(\.id),
            ["ten", "two", "one"]
        )
    }

    func testRecentlyWatchedSortUsesRecentOrderAndPreservesUnrankedLibraryOrder() {
        let courses = [
            Course(id: "unseen-a", title: "Unseen A"),
            Course(id: "second", title: "Second"),
            Course(id: "unseen-b", title: "Unseen B"),
            Course(id: "first", title: "First"),
        ]

        XCTAssertEqual(
            LibraryCatalog.courses(
                courses, filter: .all, sort: .recentlyWatched,
                recentCourseOrder: ["first", "second", "first"]
            ).map(\.id),
            ["first", "second", "unseen-a", "unseen-b"]
        )
    }

    func testProgressAscendingSortUsesTitleAsTieBreaker() {
        let courses = [
            Course(id: "high", title: "High", progress: CourseProgressSummary(completedCount: 3, totalCount: 4)),
            Course(id: "b", title: "Course 2", progress: CourseProgressSummary(completedCount: 1, totalCount: 4)),
            Course(id: "a", title: "Course 2", progress: CourseProgressSummary(completedCount: 1, totalCount: 4)),
            Course(id: "zero", title: "Zero", progress: CourseProgressSummary()),
        ]

        XCTAssertEqual(
            LibraryCatalog.courses(courses, filter: .all, sort: .progressAscending).map(\.id),
            ["zero", "a", "b", "high"]
        )
    }

    func testDuplicateTitlesUseIDAsDeterministicTieBreaker() {
        let courses = [
            Course(id: "z-course", title: "Same title"),
            Course(id: "a-course", title: "Same title"),
        ]

        XCTAssertEqual(
            LibraryCatalog.courses(courses, filter: .all, sort: .title).map(\.id),
            ["a-course", "z-course"]
        )
    }

    func testProgressSortIsDescendingWithTitleAndIDTies() {
        let courses = [
            Course(id: "zero", title: "Zero", progress: CourseProgressSummary()),
            Course(id: "b", title: "Course 2", progress: CourseProgressSummary(completedCount: 1, totalCount: 4)),
            Course(id: "a", title: "Course 2", progress: CourseProgressSummary(completedCount: 1, totalCount: 4)),
            Course(id: "high", title: "Course 10", progress: CourseProgressSummary(completedCount: 3, totalCount: 4)),
        ]

        XCTAssertEqual(
            LibraryCatalog.courses(courses, filter: .all, sort: .progress).map(\.id),
            ["high", "a", "b", "zero"]
        )
    }

    func testLibraryOrderPreservesInputAndEmptyInputStaysEmpty() {
        let courses = [
            Course(id: "later-position", title: "Later", position: 20),
            Course(id: "first-position", title: "First", position: 1),
        ]

        XCTAssertEqual(
            LibraryCatalog.courses(courses, filter: .all, sort: .libraryOrder).map(\.id),
            ["later-position", "first-position"]
        )
        XCTAssertTrue(LibraryCatalog.courses([], filter: .all, sort: .progress).isEmpty)
    }

    func testCourseFilteringUsesStateAndRecentIDs() {
        let notStarted = Course(id: "new", title: "New")
        let recent = Course(id: "recent", title: "Recent")
        let complete = Course(
            id: "done",
            title: "Done",
            progress: CourseProgressSummary(completedCount: 2, totalCount: 2)
        )
        let courses = [notStarted, recent, complete]

        XCTAssertEqual(
            LibraryCatalog.courses(courses, filter: .inProgress, sort: .libraryOrder,
                                   recentCourseIDs: [recent.id]).map(\.id),
            ["recent"]
        )
        XCTAssertEqual(
            LibraryCatalog.courses(courses, filter: .completed, sort: .libraryOrder).map(\.id),
            ["done"]
        )
    }

    func testNilProgressIsUnknownButKnownZeroLessonProgressIsNotStarted() {
        let nilProgress = Course(id: "nil", title: "Nil progress")
        let zeroProgress = Course(
            id: "zero",
            title: "Zero progress",
            progress: CourseProgressSummary(completedCount: 0, totalCount: 4, percent: 0, startedCount: 0)
        )

        XCTAssertNil(LibraryCatalog.state(of: nilProgress))
        XCTAssertEqual(LibraryCatalog.state(of: zeroProgress), .notStarted)
    }

    func testLegacyProgressAndBoundedRecentFeedDoNotClaimUnstartedForUnseenCourses() {
        let legacy = Course(
            id: "legacy",
            title: "Legacy progress",
            progress: CourseProgressSummary(completedCount: 0, totalCount: 4, percent: 0)
        )
        let recent = Course(id: "recent", title: "Recent")

        XCTAssertNil(LibraryCatalog.state(of: legacy))
        XCTAssertEqual(LibraryCatalog.state(of: recent, recentCourseIDs: [recent.id]), .inProgress)
        XCTAssertNil(LibraryCatalog.state(of: recent))
    }

    func testResourceOnlyCourseIsNotClassifiedAsNotStarted() {
        let resourceOnly = Course(
            id: "resources",
            title: "Reference materials",
            progress: CourseProgressSummary(completedCount: 0, totalCount: 0, percent: 0, startedCount: 0)
        )

        XCTAssertNil(LibraryCatalog.state(of: resourceOnly))
    }

    func testCompletedLessonsImplyStartedEvenWhenStartedCountIsZero() {
        let course = Course(
            id: "partial-complete",
            title: "Partial completion",
            progress: CourseProgressSummary(completedCount: 1, totalCount: 4, percent: 25, startedCount: 0)
        )

        XCTAssertEqual(LibraryCatalog.state(of: course), .inProgress)
    }

    func testRecentShelfNavigationClampsToAvailableItems() {
        XCTAssertEqual(LibraryCatalog.adjacentRecentIndex(currentIndex: 0, count: 3, forward: false), 0)
        XCTAssertEqual(LibraryCatalog.adjacentRecentIndex(currentIndex: 2, count: 3, forward: true), 2)
        XCTAssertEqual(LibraryCatalog.adjacentRecentIndex(currentIndex: 8, count: 3, forward: false), 1)
        XCTAssertNil(LibraryCatalog.adjacentRecentIndex(currentIndex: 0, count: 0, forward: true))
    }

    func testSearchResultNavigationStartsAtNearestEndAndClamps() {
        XCTAssertEqual(LibraryCatalog.adjacentIndex(currentIndex: nil, count: 3, forward: true), 0)
        XCTAssertEqual(LibraryCatalog.adjacentIndex(currentIndex: nil, count: 3, forward: false), 2)
        XCTAssertEqual(LibraryCatalog.adjacentIndex(currentIndex: 0, count: 3, forward: false), 0)
        XCTAssertNil(LibraryCatalog.adjacentIndex(currentIndex: nil, count: 0, forward: true))
    }
}
