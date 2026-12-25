import Foundation
import XCTest
@testable import MedinaCore

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            guard let handler = Self.handler else { throw MedinaAPIError.invalidResponse }
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func bodyData(from request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        guard count > 0 else { break }
        data.append(buffer, count: count)
    }
    return data
}

final class MedinaCoreTests: XCTestCase {
    override func tearDown() {
        MockURLProtocol.handler = nil
        super.tearDown()
    }

    private func mockClient() -> MedinaAPIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        return MedinaAPIClient(
            profile: ServerProfile(origin: URL(string: "http://medina.test:17843")!),
            session: URLSession(configuration: configuration)
        )
    }
    func testNullableAndMissingCollectionsDecode() throws {
        let json = #"{"id":"course","type":"course","title":"Course","items":null,"children":null,"lessons":[{"id":"lesson","type":"lesson","title":"Lesson"}]}"#.data(using: .utf8)!
        let node = try JSONDecoder().decode(TreeNode.self, from: json)
        XCTAssertNil(node.children)
        XCTAssertEqual(node.lessons?.first?.id, "lesson")
        let page = try JSONDecoder().decode(CoursePage.self, from: #"{"items":null,"nextCursor":null}"#.data(using: .utf8)!)
        XCTAssertNil(page.items)
        let missing = try JSONDecoder().decode(TreeNode.self, from: #"{"id":"x","type":"asset_directory","title":"Empty"}"#.data(using: .utf8)!)
        XCTAssertNil(missing.children)
    }

    func testTreeNodeDecodesOptionalBackendDuration() throws {
        let json = #"{"id":"lesson","type":"lesson","title":"Lesson","durationSeconds":1179.5}"#.data(using: .utf8)!
        let lesson = try JSONDecoder().decode(TreeNode.self, from: json)
        XCTAssertEqual(lesson.durationSeconds, 1179.5)
        let olderServerJSON = #"{"id":"legacy","type":"lesson","title":"Legacy"}"#.data(using: .utf8)!
        XCTAssertNil(try JSONDecoder().decode(TreeNode.self, from: olderServerJSON).durationSeconds)
    }

    func testLessonTraversalUsesSharedSiblingPositionsDepthFirst() {
        let lessonA = TreeNode(id: "a", type: "lesson", title: "A", position: 0,
                               assets: [TreeNode(id: "attachment", type: "asset", title: "Notes", position: 0)])
        let nested = TreeNode(id: "nested", type: "lesson", title: "Nested", position: 0)
        let section = TreeNode(id: "s", type: "section", title: "Section", position: 1, lessons: [nested])
        let lessonB = TreeNode(id: "b", type: "lesson", title: "B", position: 2)
        let root = TreeNode(id: "root", type: "course", title: "Root", sections: [section], lessons: [lessonB, lessonA])
        XCTAssertEqual(CourseTree.lessons(in: root).map(\.id), ["a", "nested", "b"])
        XCTAssertEqual(CourseTree.outline(of: root).map(\.id), ["a", "attachment", "s", "nested", "b"])
    }

    func testProvisionalAssetDirectoryDoesNotReplaceCanonicalSection() {
        let previousLesson = TreeNode(id: "lesson", type: "lesson", title: "Saved")
        let previous = TreeNode(id: "section", type: "section", title: "Canonical", lessons: [previousLesson])
        let provisional = TreeNode(id: "section", type: "asset_directory", title: "Provisional", position: 0, children: nil)
        let oldTree = TreeNode(id: "course", type: "course", title: "Course", sections: [previous])
        let newTree = TreeNode(id: "course", type: "course", title: "Course", assets: [provisional])
        let result = CourseTree.preservingCanonicalSections(old: oldTree, new: newTree, scanInProgress: true)
        XCTAssertEqual(result.sections?.first?.type, "section")
        XCTAssertEqual(result.sections?.first?.lessons?.first?.id, "lesson")
    }

    func testQueueBoundariesAndNaturalEOFAdvanceExactlyOnce() {
        let one = TreeNode(id: "one", type: "lesson", title: "One")
        let two = TreeNode(id: "two", type: "lesson", title: "Two")
        var queue = LessonQueue(lessons: [one, two], startingAt: "one")
        XCTAssertNil(queue.previous)
        XCTAssertEqual(queue.naturalEOF(for: "one", autoplay: true)?.id, "two")
        XCTAssertNil(queue.naturalEOF(for: "one", autoplay: true))
        XCTAssertNil(queue.next)
        XCTAssertEqual(queue.movePrevious()?.id, "one")
    }

    func testPausedAutoplaySettingDoesNotChangeQueueAtEOF() {
        let lesson = TreeNode(id: "one", type: "lesson", title: "One")
        var queue = LessonQueue(lessons: [lesson])
        XCTAssertNil(queue.naturalEOF(for: "one", autoplay: true))
        XCTAssertEqual(queue.current?.id, "one")
    }

    func testDisabledAutoplayAtEOFDoesNotConsumeTheNextAdvance() {
        let one = TreeNode(id: "one", type: "lesson", title: "One")
        let two = TreeNode(id: "two", type: "lesson", title: "Two")
        var queue = LessonQueue(lessons: [one, two], startingAt: "one")
        XCTAssertNil(queue.naturalEOF(for: "one", autoplay: false))
        XCTAssertEqual(queue.current?.id, "one")
        XCTAssertEqual(queue.naturalEOF(for: "one", autoplay: true)?.id, "two")
    }

    func testAssetURLsUseTheConfiguredOriginAndEncodeIDs() {
        let profile = ServerProfile(origin: URL(string: "http://medina.local:17843")!)
        let client = MedinaAPIClient(profile: profile)
        XCTAssertEqual(client.assetPreviewURL(id: "file/one").absoluteString,
                       "http://medina.local:17843/api/v1/assets/file%2Fone/preview")
        XCTAssertEqual(client.assetDownloadURL(id: "asset-id").path,
                       "/api/v1/assets/asset-id/download")
        XCTAssertEqual(client.assetArchiveURL(id: "folder-id").path,
                       "/api/v1/assets/folder-id/archive.zip")
    }

    func testOriginNormalizationRejectsPathAndCredentials() throws {
        XCTAssertEqual(try ServerProfile.normalizedOrigin("http://localhost:17843/").absoluteString, "http://localhost:17843")
        XCTAssertThrowsError(try ServerProfile.normalizedOrigin("http://localhost:17843/prefix"))
        XCTAssertThrowsError(try ServerProfile.normalizedOrigin("http://user:pass@localhost:17843"))
    }

    func testLessonProgressFractionAndCompletionRule() {
        var p = LessonProgress(itemId: "a", positionSeconds: 45, durationSeconds: 100)
        XCTAssertEqual(p.fraction, 0.45, accuracy: 0.0001)
        XCTAssertFalse(p.isEffectivelyComplete)
        p.positionSeconds = 95
        XCTAssertTrue(p.isEffectivelyComplete, "reaching the last 5% counts as complete")
        let flagged = LessonProgress(itemId: "b", positionSeconds: 1, durationSeconds: 0, completed: true)
        XCTAssertTrue(flagged.isEffectivelyComplete, "explicit completion wins without a duration")
        XCTAssertEqual(flagged.fraction, 1)
    }

    func testMarkingLessonCompletePreservesSavedPlaybackProgress() {
        let saved = LessonProgress(itemId: "lesson", positionSeconds: 42.5,
                                   durationSeconds: 100, updatedAt: "2026-01-01T00:00:00Z")

        let completed = saved.markingCompleted()

        XCTAssertTrue(completed.completed)
        XCTAssertEqual(completed.positionSeconds, 42.5)
        XCTAssertEqual(completed.durationSeconds, 100)
        XCTAssertEqual(completed.updatedAt, "2026-01-01T00:00:00Z")
        XCTAssertFalse(saved.completed, "marking a copy must not mutate the stored record")
    }

    func testCourseSearchRecentAndThumbnailFieldsDecode() throws {
        let course = try JSONDecoder().decode(Course.self, from: #"{"id":"course","title":"Course","thumbnailUrl":"/thumb","progress":{"completedCount":3,"totalCount":4,"percent":75}}"#.data(using: .utf8)!)
        XCTAssertEqual(course.thumbnailUrl, "/thumb")
        XCTAssertEqual(course.progress?.fraction ?? 0, 0.75, accuracy: 0.0001)

        let node = try JSONDecoder().decode(TreeNode.self, from: #"{"id":"lesson","type":"lesson","title":"Lesson","thumbnailUrl":"/lesson-thumb"}"#.data(using: .utf8)!)
        XCTAssertEqual(node.thumbnailUrl, "/lesson-thumb")

        let search = try JSONDecoder().decode(SearchResponse.self, from: #"{"query":"swift","items":[{"id":"lesson","type":"lesson","title":"Swift","courseId":"course","coursePath":"Course / Intro","streamUrl":"/stream","thumbnailUrl":"/thumb"}]}"#.data(using: .utf8)!)
        XCTAssertEqual(search.items.first?.courseId, "course")
        XCTAssertEqual(search.items.first?.thumbnailUrl, "/thumb")

        let recent = try JSONDecoder().decode(RecentProgressResponse.self, from: #"{"items":[{"itemId":"lesson","title":"Swift","courseId":"course","coursePath":"Course / Intro","positionSeconds":25,"durationSeconds":100,"completed":false,"updatedAt":"2026-01-01T00:00:00Z","streamUrl":"/stream"}]}"#.data(using: .utf8)!)
        XCTAssertEqual(recent.items.first?.fraction ?? 0, 0.25, accuracy: 0.0001)
    }

    func testClientSendsProfileForCoursesAndRecentProgress() async throws {
        let client = mockClient()
        MockURLProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Medina-Profile"), "profile-id")
            let path = request.url?.path ?? ""
            let body: String
            if path.hasSuffix("/courses") {
                body = #"{"items":[{"id":"course","title":"Course","progress":{"completedCount":1,"totalCount":2,"percent":50}}],"nextCursor":null}"#
            } else {
                XCTAssertEqual(path, "/api/v1/progress/recent")
                body = #"{"items":[]}"#
            }
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        let courses = try await client.courses(libraryID: "library", profileID: "profile-id")
        XCTAssertEqual(courses.first?.progress?.percent, 50)
        let recent = try await client.recentProgress(profileID: "profile-id")
        XCTAssertEqual(recent.count, 0)
    }

    func testThumbnailLoaderResolvesRelativeURLAndUsesHTTPImageRequest() async throws {
        let client = mockClient()
        MockURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "http://medina.test:17843/api/v1/lessons/one/thumbnail")
            XCTAssertEqual(request.cachePolicy, .useProtocolCachePolicy)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "image/*")
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                    headerFields: ["Cache-Control": "public, max-age=3600", "ETag": "test"])!,
                    Data([1, 2, 3]))
        }
        let data = try await client.thumbnailData(at: "/api/v1/lessons/one/thumbnail")
        XCTAssertEqual(data, Data([1, 2, 3]))
    }

    func testSearchEncodesQueryAndProgressCompletionIsOptional() async throws {
        let client = mockClient()
        var progressBodies: [[String: Any]] = []
        MockURLProtocol.handler = { request in
            if request.url?.path == "/api/v1/search" {
                let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
                XCTAssertEqual(components?.queryItems?.first(where: { $0.name == "q" })?.value, "swift & ui")
                return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(#"{"query":"swift & ui","items":[]}"#.utf8))
            }
            let object = try JSONSerialization.jsonObject(with: bodyData(from: request)) as! [String: Any]
            progressBodies.append(object)
            let response = #"{"itemId":"lesson","positionSeconds":25,"durationSeconds":100,"completed":false}"#
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(response.utf8))
        }

        _ = try await client.search(query: "swift & ui")
        let record = LessonProgress(itemId: "lesson", positionSeconds: 25, durationSeconds: 100)
        _ = try await client.putLessonProgress(id: "lesson", profileID: "profile", record)
        _ = try await client.putLessonProgress(id: "lesson", profileID: "profile", record, completed: true)
        XCTAssertNil(progressBodies[0]["completed"], "routine updates must omit completed")
        XCTAssertEqual(progressBodies[1]["completed"] as? Bool, true)
    }

    func testCourseProgressFraction() {
        XCTAssertEqual(CourseProgress.empty.fraction, 0)
        XCTAssertEqual(CourseProgress(lessons: [:], completedCount: 9, totalCount: 12).fraction, 0.75, accuracy: 0.0001)
    }

    func testResumeTargetPrefersMostRecentIncompleteLesson() {
        let one = TreeNode(id: "one", type: "lesson", title: "One", position: 0)
        let two = TreeNode(id: "two", type: "lesson", title: "Two", position: 1)
        let three = TreeNode(id: "three", type: "lesson", title: "Three", position: 2)
        let root = TreeNode(id: "course", type: "course", title: "Course", lessons: [one, two, three])
        let progress = CourseProgress(lessons: [
            "one": LessonProgress(itemId: "one", positionSeconds: 100, durationSeconds: 100, completed: true, updatedAt: "2026-01-01T00:00:00Z"),
            "two": LessonProgress(itemId: "two", positionSeconds: 20, durationSeconds: 100, updatedAt: "2026-02-01T00:00:00Z"),
        ], completedCount: 1, totalCount: 3)
        XCTAssertEqual(CourseTree.resumeTarget(in: root, progress: progress)?.id, "two",
                       "the most recently touched incomplete lesson resumes")

        let allDone = CourseProgress(lessons: [
            "one": LessonProgress(itemId: "one", completed: true),
            "two": LessonProgress(itemId: "two", completed: true),
            "three": LessonProgress(itemId: "three", completed: true),
        ], completedCount: 3, totalCount: 3)
        XCTAssertEqual(CourseTree.resumeTarget(in: root, progress: allDone)?.id, "one",
                       "a finished course resumes at the first lesson")
        XCTAssertNil(CourseTree.resumeTarget(in: TreeNode(id: "empty", type: "course", title: "Empty"), progress: .empty))
    }

    func testResumeTargetOrdersFractionalTimestampsChronologically() {
        let wholeSecond = TreeNode(id: "whole", type: "lesson", title: "Whole second", position: 0)
        let fractionalSecond = TreeNode(id: "fraction", type: "lesson", title: "Fractional second", position: 1)
        let root = TreeNode(id: "course", type: "course", title: "Course", lessons: [wholeSecond, fractionalSecond])
        let progress = CourseProgress(lessons: [
            "whole": LessonProgress(itemId: "whole", positionSeconds: 10, durationSeconds: 100,
                                     updatedAt: "2026-01-01T00:00:00Z"),
            "fraction": LessonProgress(itemId: "fraction", positionSeconds: 10, durationSeconds: 100,
                                        updatedAt: "2026-01-01T00:00:00.100000000Z"),
        ], completedCount: 0, totalCount: 2)

        XCTAssertEqual(CourseTree.resumeTarget(in: root, progress: progress)?.id, "fraction")
    }

    func testPlaybackTargetOnOpenUsesFirstPlayableLessonWithoutProgress() {
        let unavailable = TreeNode(id: "unavailable", type: "lesson", title: "Unavailable", position: 0)
        let video = TreeNode(id: "video", type: "lesson", title: "Video", position: 1,
                             streamUrl: "/api/v1/lessons/video/stream")
        let root = TreeNode(id: "course", type: "course", title: "Course", lessons: [unavailable, video])

        XCTAssertEqual(CourseTree.playbackTargetOnOpen(in: root, progress: .empty)?.id, "video")
    }

    func testPlaybackTargetOnOpenResumesLatestPlayableLesson() {
        let first = TreeNode(id: "first", type: "lesson", title: "First", position: 0,
                             streamUrl: "/api/v1/lessons/first/stream")
        let unavailable = TreeNode(id: "unavailable", type: "lesson", title: "Unavailable", position: 1)
        let latestPlayable = TreeNode(id: "latest", type: "lesson", title: "Latest", position: 2,
                                      streamUrl: "/api/v1/lessons/latest/stream")
        let root = TreeNode(id: "course", type: "course", title: "Course",
                            lessons: [first, unavailable, latestPlayable])
        let progress = CourseProgress(lessons: [
            "first": LessonProgress(itemId: "first", positionSeconds: 10, durationSeconds: 100,
                                    updatedAt: "2026-01-01T00:00:00Z"),
            "unavailable": LessonProgress(itemId: "unavailable", positionSeconds: 10, durationSeconds: 100,
                                          updatedAt: "2026-03-01T00:00:00Z"),
            "latest": LessonProgress(itemId: "latest", positionSeconds: 10, durationSeconds: 100,
                                     updatedAt: "2026-02-01T00:00:00Z"),
        ], completedCount: 0, totalCount: 3)

        XCTAssertEqual(CourseTree.playbackTargetOnOpen(in: root, progress: progress)?.id, "latest")
    }

    func testResourceAssetsExcludeSubtitles() {
        let file = TreeNode(id: "f", type: "asset", title: "notes.pdf", position: 1)
        let folder = TreeNode(id: "d", type: "asset_directory", title: "code", position: 0)
        let sub = TreeNode(id: "s", type: "subtitle", title: "lesson.en.srt")
        let lesson = TreeNode(id: "l", type: "lesson", title: "Lesson",
                              assets: [file, folder], subtitles: [sub])
        // Resources: assets only, subtitles dropped, ordered by position.
        XCTAssertEqual(lesson.resourceAssets.map(\.id), ["d", "f"])
        // allAssets still includes subtitles (unchanged legacy behavior).
        XCTAssertTrue(lesson.allAssets.contains(where: { $0.id == "s" }))
    }

    func testSectionGroupsCountCompletionAndExposeResources() {
        let l1 = TreeNode(id: "l1", type: "lesson", title: "L1", position: 0)
        let l2 = TreeNode(id: "l2", type: "lesson", title: "L2", position: 1)
        let secAsset = TreeNode(id: "sa", type: "asset", title: "slides.pdf", position: 0)
        let section = TreeNode(id: "sec", type: "section", title: "Section", position: 1,
                               lessons: [l1, l2], assets: [secAsset])
        // A loose lesson directly under root should form a synthetic leading group.
        let loose = TreeNode(id: "loose", type: "lesson", title: "Intro", position: 0)
        let root = TreeNode(id: "course", type: "course", title: "Course",
                            sections: [section], lessons: [loose])
        let progress = CourseProgress(lessons: [
            "l1": LessonProgress(itemId: "l1", completed: true),
        ], completedCount: 1, totalCount: 3)

        let groups = CourseTree.sectionGroups(of: root, progress: progress)
        XCTAssertEqual(groups.count, 2)
        XCTAssertTrue(groups[0].isSynthetic)
        XCTAssertEqual(groups[0].directLessons.map(\.id), ["loose"])

        let real = groups[1]
        XCTAssertFalse(real.isSynthetic)
        XCTAssertEqual(real.directLessons.map(\.id), ["l1", "l2"])
        XCTAssertEqual(real.completed, 1)
        XCTAssertEqual(real.total, 2)
        XCTAssertFalse(real.isComplete)
        XCTAssertEqual(real.resources.map(\.id), ["sa"])
    }

    func testSectionGroupNestsSubsectionsPreservingOrderAndCounts() {
        // A top-level section with nested subsections must expose each subsection
        // as its own group (sections are essential and stay visible), while the
        // parent's count spans the whole subtree.
        let deep = TreeNode(id: "deep", type: "lesson", title: "Deep", position: 0,
                            assets: [TreeNode(id: "da", type: "asset", title: "deep.txt", position: 0)])
        let subB = TreeNode(id: "subB", type: "section", title: "Sub B", position: 2, lessons: [deep])
        let near = TreeNode(id: "near", type: "lesson", title: "Near", position: 0)
        let subA = TreeNode(id: "subA", type: "section", title: "Sub A", position: 1, lessons: [near])
        // A direct lesson at position 0 should sort ahead of the subsections.
        let direct = TreeNode(id: "direct", type: "lesson", title: "Direct", position: 0)
        let top = TreeNode(id: "top", type: "section", title: "Files Here", position: 0,
                           sections: [subA, subB], lessons: [direct],
                           assets: [TreeNode(id: "topfile", type: "asset", title: "readme.md", position: 0)])
        let root = TreeNode(id: "course", type: "course", title: "Course", sections: [top])

        let groups = CourseTree.sectionGroups(of: root, progress: .empty)
        XCTAssertEqual(groups.count, 1)
        let g = groups[0]
        XCTAssertEqual(g.total, 3, "subtree lesson count")
        // Ordered children: direct lesson, then the two subsections by position.
        XCTAssertEqual(g.children.map(\.id), ["direct", "subA", "subB"])
        XCTAssertEqual(g.directLessons.map(\.id), ["direct"])
        guard case .subsection(let gB) = g.children[2] else { return XCTFail("expected subsection") }
        XCTAssertEqual(gB.directLessons.map(\.id), ["deep"])
        XCTAssertTrue(g.containsLesson(id: "deep"))
        XCTAssertTrue(g.containsLesson(id: "direct"))
        XCTAssertFalse(g.containsLesson(id: "missing"))
        // Parent resources: its own file + its direct lesson's; subsection files
        // belong to the subsection, not duplicated into the parent.
        XCTAssertEqual(Set(g.resources.map(\.id)), ["topfile"])
        XCTAssertEqual(Set(gB.resources.map(\.id)), ["da"])
    }

    func testResourceFileCountAndTotalSizeRecurseFolders() {
        let a = TreeNode(id: "a", type: "asset", title: "a.txt", extension: "txt", sizeBytes: 100)
        let b = TreeNode(id: "b", type: "asset", title: "b.txt", extension: "txt", sizeBytes: 250)
        let inner = TreeNode(id: "inner", type: "asset_directory", title: "inner", children: [b])
        let folder = TreeNode(id: "folder", type: "asset_directory", title: "folder", children: [a, inner])
        XCTAssertEqual(CourseTree.resourceFileCount(of: folder), 2)
        XCTAssertEqual(CourseTree.totalSize(of: folder), 350)
        XCTAssertEqual(CourseTree.resourceFileCount(of: a), 1)
    }

    func testWrapperSubdirectoryPromotesRealSectionsAndMergesCourseResources() {
        let l1 = TreeNode(id: "l1", type: "lesson", title: "Welcome to Data Engineering Essentials",
                          originalName: "001 Welcome to Data Engineering Essentials.mp4", position: 0)
        let l2 = TreeNode(id: "l2", type: "lesson", title: "Overview of Modern Data",
                          originalName: "001 Overview of Modern Data.mp4", position: 0)
        let sec1 = TreeNode(id: "sec1", type: "section", title: "Welcome to Data Engineering Essentials",
                            originalName: "01 - Welcome to Data Engineering Essentials", position: 0, lessons: [l1])
        let sec2 = TreeNode(id: "sec2", type: "section", title: "Overview of Modern Data Architecture",
                            originalName: "02 -Overview of Modern Data Architecture", position: 1, lessons: [l2])
        let bonus = TreeNode(id: "bonus", type: "asset", title: "bonus-lecture",
                             originalName: "bonus-lecture.html", position: 2)
        let wrapper = TreeNode(
            id: "wrapper",
            type: "section",
            title: "data-engineering-essentials-hands-on-sql-python-and-spark",
            originalName: "data-engineering-essentials-hands-on-sql-python-and-spark",
            position: 2,
            sections: [sec1, sec2],
            assets: [bonus]
        )
        let promoURL = TreeNode(id: "url1", type: "asset", title: "[FreeCoursesOnline.Me]",
                                originalName: "[FreeCoursesOnline.Me].url", position: 0)
        let root = TreeNode(
            id: "course",
            type: "course",
            title: "[FreeCourseSite.com] Udemy - Data Engineering Essentials Hands-on - SQL, Python, and Spark",
            originalName: "[FreeCourseSite.com] Udemy - Data Engineering Essentials Hands-on - SQL, Python, and Spark",
            sections: [wrapper],
            assets: [promoURL]
        )

        let groups = CourseTree.sectionGroups(of: root, progress: .empty)
        XCTAssertEqual(groups.map(\.id), ["sec1", "sec2"],
                       "wrapper directory must be collapsed so real sections render as top-level section cards")
        XCTAssertEqual(CourseTree.courseResources(of: root).map(\.id), ["bonus", "url1"],
                       "inner course-level assets and outer root assets should merge into Course resources")
        XCTAssertEqual(CourseTree.lessons(in: root).map(\.id), ["l1", "l2"])
        XCTAssertFalse(CourseTree.outline(of: root).contains(where: { $0.id == "wrapper" }))
    }

    func testChainedWrapperDirectoriesAndCourseNameCleaning() {
        XCTAssertEqual(
            CourseName.clean("[FreeCourseSite.com] Udemy - Data Engineering Essentials Hands-on - SQL, Python, and Spark"),
            "Data Engineering Essentials Hands-on - SQL, Python, and Spark"
        )
        XCTAssertTrue(
            CourseName.isWrapperDirectoryName(
                "data-engineering-essentials-hands-on-sql-python-and-spark",
                forCourse: "[FreeCourseSite.com] Udemy - Data Engineering Essentials Hands-on - SQL, Python, and Spark"
            )
        )
        XCTAssertFalse(CourseName.isWrapperDirectoryName("01 - Welcome", forCourse: "Go Basics"))

        let lesson = TreeNode(id: "l1", type: "lesson", title: "Intro", position: 0)
        let realSection = TreeNode(id: "s1", type: "section", title: "Getting Started",
                                   originalName: "01 - Getting Started", position: 0, lessons: [lesson])
        let innerWrapper = TreeNode(id: "w2", type: "section", title: "go-the-complete-guide",
                                    originalName: "go-the-complete-guide", position: 0, sections: [realSection])
        let outerWrapper = TreeNode(id: "w1", type: "section", title: "[FreeCourseSite.com] Udemy - Go - The Complete Guide",
                                    originalName: "[FreeCourseSite.com] Udemy - Go - The Complete Guide", position: 0, sections: [innerWrapper])
        let root = TreeNode(id: "course", type: "course", title: "[FreeCourseSite.com] Udemy - Go - The Complete Guide",
                            sections: [outerWrapper])

        let groups = CourseTree.sectionGroups(of: root, progress: .empty)
        XCTAssertEqual(groups.map(\.id), ["s1"])
    }
}
