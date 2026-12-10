import AppKit
import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
public final class SeekPreviewController {
    public typealias Thumbnail = @Sendable (Double) async throws -> Data
    public typealias Factory = (URL) throws -> Thumbnail

    public private(set) var imageData: Data?
    public private(set) var imageTime: Int?
    public private(set) var lastError: String?
    public private(set) var sourceRevision = 0
    public var onDiagnostic: ((Bool, String) -> Void)?

    private let cacheLimit: Int
    private let factory: Factory
    private var sourceURL: URL?
    private var decoder: Thumbnail?
    private var cache: [Int: Data] = [:]
    private var recency: [Int] = []
    private var desiredTime: Int?
    private var requestGeneration = 0
    private var activeTask: Task<Void, Never>?
    private var activeToken: UUID?
    private var reportedRequestBuckets: Set<Int> = []
    private var reportedFailures: Set<String> = []
    private var failureBucketsByCause: [String: Set<Int>] = [:]
    private var failureCount = 0
    private var suppressedFailureCount = 0

    public convenience init(cacheLimit: Int = 60) {
        self.init(cacheLimit: cacheLimit, thumbnailFactory: Self.defaultFactory)
    }

    public init(cacheLimit: Int = 60, thumbnailFactory: @escaping Factory) {
        self.cacheLimit = max(1, cacheLimit)
        self.factory = thumbnailFactory
    }

    public func load(url: URL) {
        flushFailureSummary()
        sourceRevision += 1
        sourceURL = url
        reportedRequestBuckets.removeAll(keepingCapacity: true)
        desiredTime = nil
        imageData = nil
        imageTime = nil
        lastError = nil
        cache.removeAll(keepingCapacity: true)
        recency.removeAll(keepingCapacity: true)
        activeTask?.cancel()
        onDiagnostic?(false, "Seek preview source loaded revision=\(sourceRevision) source=\(Self.safeSourceDescription(url)) generatorSize=440x248 preferredTransform=true")
        do { decoder = try factory(url) }
        catch {
            decoder = nil
            lastError = error.localizedDescription
            onDiagnostic?(false, "Seek preview initialization failed source=\(Self.safeSourceDescription(url)) error=\(Self.diagnosticDescription(for: error))")
        }
    }

    public func request(at time: Double) {
        guard time.isFinite, time >= 0, time < Double(Int.max), sourceURL != nil else { return }
        let bucket = Int(time.rounded(.down))
        desiredTime = bucket
        requestGeneration += 1
        guard decoder != nil else { return }
        lastError = nil
        if let data = cache[bucket] {
            touch(bucket)
            imageData = data
            imageTime = bucket
            return
        }
        imageData = nil
        imageTime = nil
        guard activeTask == nil else { return }
        start(bucket)
    }

    public func dismiss() {
        desiredTime = nil
        imageData = nil
        imageTime = nil
        lastError = nil
        activeTask?.cancel()
    }

    public func unload() {
        flushFailureSummary()
        dismiss()
        sourceRevision += 1
        sourceURL = nil
        decoder = nil
        reportedRequestBuckets.removeAll(keepingCapacity: true)
        cache.removeAll()
        recency.removeAll()
    }

    private func start(_ bucket: Int) {
        guard activeTask == nil, let decoder else { return }
        let token = UUID()
        let revision = sourceRevision
        activeToken = token
        let requestVersion = requestGeneration
        let startedAt = ProcessInfo.processInfo.systemUptime
        if reportedRequestBuckets.insert(bucket).inserted {
            onDiagnostic?(true, "Seek preview request started revision=\(revision) time=\(bucket)s source=\(sourceURL.map(Self.safeSourceDescription) ?? "unknown")")
        }
        activeTask = Task { [weak self] in
            do {
                let data = try await decoder(Double(bucket))
                let elapsedMilliseconds = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000)
                self?.finish(token: token, revision: revision, bucket: bucket, requestVersion: requestVersion, data: data,
                             error: nil, elapsedMilliseconds: elapsedMilliseconds)
            } catch {
                let elapsedMilliseconds = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000)
                self?.finish(token: token, revision: revision, bucket: bucket, requestVersion: requestVersion, data: nil,
                             error: error, elapsedMilliseconds: elapsedMilliseconds)
            }
        }
    }

    private func finish(token: UUID, revision: Int, bucket: Int, requestVersion: Int, data: Data?, error: Error?, elapsedMilliseconds: Int) {
        guard activeToken == token else { return }
        activeToken = nil
        activeTask = nil
        if revision == sourceRevision, let data {
            insert(data, at: bucket)
            onDiagnostic?(true, "Seek preview decoded revision=\(revision) time=\(bucket)s elapsed=\(elapsedMilliseconds)ms bytes=\(data.count)")
            if desiredTime == bucket {
                imageData = data
                imageTime = bucket
                lastError = nil
            }
        } else if revision == sourceRevision, let error {
            recordFailure(error, bucket: bucket, elapsedMilliseconds: elapsedMilliseconds)
            if desiredTime == bucket {
                lastError = error.localizedDescription
                if requestGeneration == requestVersion { desiredTime = nil }
            }
        }
        if let pending = desiredTime, cache[pending] == nil {
            start(pending)
        }
    }

    private func recordFailure(_ error: Error, bucket: Int, elapsedMilliseconds: Int) {
        let nsError = error as NSError
        let cause = "\(nsError.domain)(\(nsError.code))"
        let details = Self.diagnosticDescription(for: error)
        let key = "\(bucket)|\(details)"
        failureCount += 1
        failureBucketsByCause[cause, default: []].insert(bucket)
        guard reportedFailures.insert(key).inserted else {
            suppressedFailureCount += 1
            return
        }
        let source = sourceURL.map(Self.safeSourceDescription) ?? "unknown"
        onDiagnostic?(false, "Seek preview failed revision=\(sourceRevision) time=\(bucket)s elapsed=\(elapsedMilliseconds)ms source=\(source) error=\(details)")
    }

    private func flushFailureSummary() {
        guard failureCount > 0 else { return }
        let causes = failureBucketsByCause.keys.sorted().map { cause in
            "\(cause):\(failureBucketsByCause[cause]?.count ?? 0) buckets"
        }.joined(separator: ",")
        let source = sourceURL.map(Self.safeSourceDescription) ?? "unknown"
        onDiagnostic?(false, "Seek preview failure summary source=\(source) attempts=\(failureCount) uniqueFailures=\(reportedFailures.count) suppressedRepeats=\(suppressedFailureCount) causes=[\(causes)]")
        reportedFailures.removeAll(keepingCapacity: true)
        failureBucketsByCause.removeAll(keepingCapacity: true)
        failureCount = 0
        suppressedFailureCount = 0
    }

    private static func safeSourceDescription(_ url: URL) -> String {
        if url.isFileURL { return "file://local ext=\(url.pathExtension.isEmpty ? "none" : url.pathExtension.lowercased())" }
        let scheme = url.scheme?.lowercased() ?? "unknown"
        let host = url.host ?? "unknown"
        let ext = url.pathExtension.isEmpty ? "none" : url.pathExtension.lowercased()
        return "\(scheme)://\(host) ext=\(ext)"
    }

    private static func diagnosticDescription(for error: Error) -> String {
        var components: [String] = []
        var current: NSError? = error as NSError
        var depth = 0
        while let item = current, depth < 4 {
            var component = "\(item.domain)(\(item.code)): \(redactURLs(item.localizedDescription))"
            if let reason = item.localizedFailureReason, !reason.isEmpty {
                component += "; reason=\(redactURLs(reason))"
            }
            if let suggestion = item.localizedRecoverySuggestion, !suggestion.isEmpty {
                component += "; recovery=\(redactURLs(suggestion))"
            }
            components.append(component)
            let underlying = item.userInfo[NSUnderlyingErrorKey] as? NSError
            if underlying === item { break }
            current = underlying
            depth += 1
        }
        return components.joined(separator: " <- ")
    }

    private static func redactURLs(_ text: String) -> String {
        text.replacingOccurrences(of: #"https?://[^\s"<>]+"#, with: "<redacted-url>", options: .regularExpression)
    }

    private func insert(_ data: Data, at bucket: Int) {
        cache[bucket] = data
        touch(bucket)
        while recency.count > cacheLimit {
            cache.removeValue(forKey: recency.removeFirst())
        }
    }

    private func touch(_ bucket: Int) {
        recency.removeAll { $0 == bucket }
        recency.append(bucket)
    }

    private static let defaultFactory: Factory = { url in
        let asset = AVURLAsset(url: url)
        let generator = AssetImageGenerator(generator: AVAssetImageGenerator(asset: asset))
        generator.generator.appliesPreferredTrackTransform = true
        generator.generator.maximumSize = CGSize(width: 440, height: 248)
        return { seconds in
            let (image, _) = try await generator.generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600))
            let bitmap = NSBitmapImageRep(cgImage: image)
            guard let data = bitmap.representation(using: .png, properties: [:]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            return data
        }
    }
}

private final class AssetImageGenerator: @unchecked Sendable {
    let generator: AVAssetImageGenerator
    init(generator: AVAssetImageGenerator) { self.generator = generator }
}
