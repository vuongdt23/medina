import XCTest
import AppKit
@testable import MedinaPlayback

private actor ControlledThumbnails {
    private(set) var times: [Double] = []
    private var continuation: CheckedContinuation<Data, any Error>?

    func generate(_ time: Double) async throws -> Data {
        times.append(time)
        return try await withCheckedThrowingContinuation { continuation = $0 }
    }

    func finish(_ value: String) {
        let current = continuation
        continuation = nil
        current?.resume(returning: Data(value.utf8))
    }

    func fail(_ error: Error = CocoaError(.fileReadUnknown)) {
        let current = continuation
        continuation = nil
        current?.resume(throwing: error)
    }
}

@MainActor
final class SeekPreviewControllerTests: XCTestCase {
    private let url = URL(string: "https://example.invalid/lesson/content")!

    private func waitUntil(_ predicate: () async -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<15000 {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTFail("Timed out waiting for thumbnail worker", file: file, line: line)
    }

    func testPreviewMIMETypeMapsDecodableContainers() {
        XCTAssertEqual(SeekPreviewController.previewMIMEType(forExtension: "mp4"), "video/mp4")
        XCTAssertEqual(SeekPreviewController.previewMIMEType(forExtension: ".MOV"), "video/quicktime")
        XCTAssertEqual(SeekPreviewController.previewMIMEType(forExtension: "m4v"), "video/x-m4v")
        XCTAssertNil(SeekPreviewController.previewMIMEType(forExtension: "mkv"))
        XCTAssertNil(SeekPreviewController.previewMIMEType(forExtension: nil))
    }

    @MainActor
    func testUndecodableContainerDisablesPreviewWithoutDecoding() async throws {
        var factoryCalls = 0
        let preview = SeekPreviewController(cacheLimit: 2) { _ in
            factoryCalls += 1
            return { _ in Data() }
        }
        preview.load(url: URL(string: "https://example.invalid/lesson")!, sourceExtension: "mp3")
        XCTAssertFalse(preview.isAvailable)
        XCTAssertEqual(factoryCalls, 0)
        preview.load(url: URL(string: "https://example.invalid/lesson")!, sourceExtension: "mp4")
        XCTAssertTrue(preview.isAvailable)
        XCTAssertEqual(factoryCalls, 1)
    }

    func testCoalescesRequestsRejectsStaleFrameAndCachesBySecond() async throws {
        let decoder = ControlledThumbnails()
        let preview = SeekPreviewController(cacheLimit: 2) { _ in
            { try await decoder.generate($0) }
        }
        preview.load(url: url)
        preview.request(at: 1.2)
        try await waitUntil { await decoder.times == [1] }
        preview.request(at: 2)
        preview.request(at: 3.9)
        await decoder.finish("one")
        try await waitUntil { await decoder.times == [1, 3] }
        XCTAssertNil(preview.imageData)
        await decoder.finish("three")
        try await waitUntil { preview.imageTime == 3 }
        XCTAssertEqual(preview.imageData, Data("three".utf8))
        preview.request(at: 1.8)
        XCTAssertEqual(preview.imageData, Data("one".utf8))
        let times = await decoder.times
        XCTAssertEqual(times, [1, 3])
        preview.unload()
    }

    func testDismissAndReenterWaitsForOldWorkerAndPublishesOnlyNewResult() async throws {
        let decoder = ControlledThumbnails()
        let preview = SeekPreviewController(cacheLimit: 2) { _ in
            { try await decoder.generate($0) }
        }
        preview.load(url: url)
        preview.request(at: 4)
        try await waitUntil { await decoder.times.count == 1 }
        preview.dismiss()
        XCTAssertNil(preview.imageData)
        preview.request(at: 4)
        let times = await decoder.times
        XCTAssertEqual(times, [4]) // No second decode while cancellation drains.
        await decoder.fail()
        try await waitUntil { await decoder.times == [4, 4] }
        await decoder.finish("fresh")
        try await waitUntil { preview.imageData == Data("fresh".utf8) }
        preview.unload()
    }

    func testReloadSameURLInvalidatesOldResultAndCache() async throws {
        let decoder = ControlledThumbnails()
        let preview = SeekPreviewController(cacheLimit: 2) { _ in
            { try await decoder.generate($0) }
        }
        preview.load(url: url)
        preview.request(at: 1)
        try await waitUntil { await decoder.times.count == 1 }
        await decoder.finish("cached")
        try await waitUntil { preview.imageTime == 1 }
        preview.request(at: 2)
        try await waitUntil { await decoder.times.count == 2 }
        preview.load(url: url)
        preview.request(at: 1)
        await decoder.finish("old lesson")
        try await waitUntil { await decoder.times == [1, 2, 1] }
        XCTAssertNil(preview.imageData)
        await decoder.finish("new lesson")
        try await waitUntil { preview.imageData == Data("new lesson".utf8) }
        preview.unload()
    }

    func testCacheIsBoundedAndUsesLeastRecentlyUsedEviction() async throws {
        let decoder = ControlledThumbnails()
        let preview = SeekPreviewController(cacheLimit: 2) { _ in
            { try await decoder.generate($0) }
        }
        preview.load(url: url)
        for time in [1.0, 2.0] {
            preview.request(at: time)
            try await waitUntil { await decoder.times.last == time }
            await decoder.finish("\(time)")
            try await waitUntil { preview.imageTime == Int(time) }
        }
        preview.request(at: 1) // Touch 1, making 2 the eviction candidate.
        preview.request(at: 3)
        try await waitUntil { await decoder.times.last == 3 }
        await decoder.finish("three")
        try await waitUntil { preview.imageTime == 3 }
        preview.request(at: 1)
        XCTAssertEqual(preview.imageTime, 1)
        preview.request(at: 2)
        try await waitUntil { await decoder.times == [1, 2, 3, 2] }
        await decoder.finish("two again")
        try await waitUntil { preview.imageTime == 2 }
        preview.unload()
    }

    func testFailureCanRetryAndInvalidTimesAreIgnored() async throws {
        let decoder = ControlledThumbnails()
        let preview = SeekPreviewController(cacheLimit: 2) { _ in
            { try await decoder.generate($0) }
        }
        preview.load(url: url)
        for time in [Double.nan, .infinity, -1, Double(Int.max)] { preview.request(at: time) }
        await Task.yield()
        let times = await decoder.times
        XCTAssertTrue(times.isEmpty)
        preview.request(at: 0)
        try await waitUntil { await decoder.times.count == 1 }
        await decoder.fail()
        try await waitUntil { preview.lastError != nil }
        let failedAttempts = await decoder.times
        XCTAssertEqual(failedAttempts, [0]) // A failed target must not auto-retry.

        preview.request(at: 0)
        try await waitUntil { await decoder.times.count == 2 }
        await decoder.finish("retry")
        try await waitUntil { preview.imageData != nil }
        preview.unload()
    }

    func testFailureStatusDoesNotLeakFromSupersededRequest() async throws {
        let decoder = ControlledThumbnails()
        let preview = SeekPreviewController(cacheLimit: 2) { _ in
            { try await decoder.generate($0) }
        }
        var diagnostics: [String] = []
        preview.onDiagnostic = { _, message in
            if message.contains("Seek preview failed") { diagnostics.append(message) }
        }
        preview.load(url: url)
        preview.request(at: 1)
        try await waitUntil { await decoder.times == [1] }
        preview.request(at: 2)
        await decoder.fail()
        try await waitUntil { await decoder.times == [1, 2] }
        XCTAssertNil(preview.lastError)
        XCTAssertEqual(diagnostics.count, 1)
        await decoder.fail()
        try await waitUntil { preview.lastError != nil }
        XCTAssertEqual(diagnostics.count, 2)
        preview.request(at: 2)
        XCTAssertNil(preview.lastError)
        try await waitUntil { await decoder.times == [1, 2, 2] }
        await decoder.finish("recovered")
        try await waitUntil { preview.imageData != nil }
        XCTAssertNil(preview.lastError)
        preview.unload()
    }

    func testFactoryFailureIsVisibleAndReported() {
        let preview = SeekPreviewController(cacheLimit: 2) { _ in
            throw CocoaError(.fileReadUnknown)
        }
        var diagnostics: [String] = []
        preview.onDiagnostic = { _, message in
            if message.contains("initialization failed") { diagnostics.append(message) }
        }
        preview.load(url: url)
        preview.request(at: 1)
        XCTAssertNotNil(preview.lastError)
        XCTAssertNil(preview.imageData)
        XCTAssertEqual(diagnostics.count, 1)
        preview.unload()
        XCTAssertNil(preview.lastError)
    }

    func testFailureDiagnosticsIncludeNSErrorChainAndRedactSourceURL() async throws {
        let decoder = ControlledThumbnails()
        let preview = SeekPreviewController(cacheLimit: 2) { _ in
            { try await decoder.generate($0) }
        }
        var diagnostics: [String] = []
        preview.onDiagnostic = { _, message in diagnostics.append(message) }
        let privateURL = URL(string: "https://user:password@example.invalid/private/movie.mp4?token=secret")!
        preview.load(url: privateURL)
        preview.request(at: 12.7)
        try await waitUntil { await decoder.times == [12] }
        let underlying = NSError(domain: NSURLErrorDomain, code: -1009,
                                 userInfo: [NSLocalizedDescriptionKey: "The Internet connection appears to be offline."])
        let failure = NSError(domain: "AVFoundationErrorDomain", code: -11828,
                              userInfo: [NSLocalizedDescriptionKey: "Cannot Open",
                                        NSLocalizedFailureReasonErrorKey: "Unable to open https://example.invalid/private/movie.mp4?token=secret",
                                        NSUnderlyingErrorKey: underlying])
        await decoder.fail(failure)
        try await waitUntil { preview.lastError != nil }
        preview.request(at: 12.9)
        try await waitUntil { await decoder.times == [12, 12] }
        await decoder.fail(failure)
        try await waitUntil { preview.lastError != nil }

        let sourceLog = try XCTUnwrap(diagnostics.first { $0.contains("Seek preview source loaded") })
        let failureLogs = diagnostics.filter { $0.contains("Seek preview failed") }
        XCTAssertEqual(failureLogs.count, 1)
        XCTAssertTrue(failureLogs[0].contains("AVFoundationErrorDomain(-11828)"))
        XCTAssertTrue(failureLogs[0].contains("NSURLErrorDomain(-1009)"))
        XCTAssertTrue(failureLogs[0].contains("time=12s"))
        XCTAssertTrue(sourceLog.contains("https://example.invalid ext=mp4"))
        XCTAssertFalse(diagnostics.joined().contains("password"))
        XCTAssertFalse(diagnostics.joined().contains("token=secret"))
        preview.unload()
        let summary = try XCTUnwrap(diagnostics.first { $0.contains("failure summary") })
        XCTAssertTrue(summary.contains("attempts=2"))
        XCTAssertTrue(summary.contains("suppressedRepeats=1"))
    }

    func testRealThumbnailLeavesPlaybackSessionIdle() async throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fixtureURL = root.appendingPathComponent("testdata/Go Fundamentals/01 - Getting Started/01 - Welcome.mp4")
        let environment = ProcessInfo.processInfo.environment
        let mediaURL = environment["MEDINA_PREVIEW_TEST_URL"].flatMap(URL.init(string:)) ?? fixtureURL
        let time = environment["MEDINA_PREVIEW_TEST_TIME"].flatMap(Double.init) ?? 0
        let session = PlaybackSession()
        session.seekPreview.load(url: mediaURL)
        session.seekPreview.request(at: time)
        try await waitUntil { session.seekPreview.imageData != nil || session.seekPreview.lastError != nil }
        XCTAssertNil(session.seekPreview.lastError)
        let data = try XCTUnwrap(session.seekPreview.imageData)
        XCTAssertEqual(Array(data.prefix(8)), [137, 80, 78, 71, 13, 10, 26, 10])
        XCTAssertNotNil(NSImage(data: data))
        XCTAssertNil(session.mpvEngine)
        XCTAssertEqual(session.state, .idle)
        XCTAssertEqual(session.currentTime, 0)
        await session.shutdown()
        XCTAssertNil(session.seekPreview.imageData)
    }
}
