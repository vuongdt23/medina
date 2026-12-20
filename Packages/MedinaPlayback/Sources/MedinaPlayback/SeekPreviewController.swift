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
    /// False when the source's container can't be decoded by AVFoundation
    /// (e.g. MKV/WebM) — the UI then shows a time-only scrub bubble.
    public private(set) var isAvailable = true
    public private(set) var isPlaybackActive = false
    public var onDiagnostic: ((Bool, String) -> Void)?

    private let cacheLimit: Int
    private let factory: (URL, String?) throws -> Thumbnail
    private var sourceURL: URL?
    private var sourceMIMEType: String?
    /// AVFoundation assets stay failed once they fail to open; rebuild a few
    /// times per source rather than failing every later request instantly.
    private var decoderRebuildsRemaining = 2
    /// While an exact frame decodes, keep showing the closest cached frame
    /// (within a window) instead of a spinner — scrubbing stays fluid.
    var showsNearestWhileLoading = false
    private static let nearestWindowSeconds = 45
    private var decoder: Thumbnail?
    private var decoderInitializationFailed = false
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
        self.init(cacheLimit: cacheLimit, sourceFactory: Self.mpvFactory)
        showsNearestWhileLoading = true
    }

    public convenience init(cacheLimit: Int = 60, thumbnailFactory: @escaping Factory) {
        self.init(cacheLimit: cacheLimit, sourceFactory: { url, _ in try thumbnailFactory(url) })
    }

    private init(cacheLimit: Int, sourceFactory: @escaping (URL, String?) throws -> Thumbnail) {
        self.cacheLimit = max(1, cacheLimit)
        self.factory = sourceFactory
    }

    /// MIME type AVFoundation needs to open a stream whose URL has no file
    /// extension and whose server reports `application/octet-stream`.
    /// Returns nil for containers AVFoundation cannot decode.
    public static func previewMIMEType(forExtension rawExtension: String?) -> String? {
        let ext = (rawExtension ?? "").trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
        switch ext {
        case "mp4", "f4v": return "video/mp4"
        case "m4v": return "video/x-m4v"
        case "mov", "qt": return "video/quicktime"
        case "ts", "m2ts", "mts": return "video/mp2t"
        case "3gp": return "video/3gpp"
        case "3g2": return "video/3gpp2"
        default: return nil
        }
    }

    /// Audio-only sources have no frames to preview.
    public static func isUndecodable(extension rawExtension: String?) -> Bool {
        let ext = (rawExtension ?? "").trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
        return ["mp3", "m4a", "aac", "flac", "wav", "ogg", "opus", "wma", "aiff"].contains(ext)
    }

    public func load(url: URL) { load(url: url, sourceExtension: nil) }

    /// Loads a source. `sourceExtension` (from the original filename) lets the
    /// previewer open extension-less stream URLs and skip undecodable formats.
    public func load(url: URL, sourceExtension: String?) {
        flushFailureSummary()
        sourceRevision += 1
        sourceURL = url
        reportedRequestBuckets.removeAll(keepingCapacity: true)
        desiredTime = nil
        imageData = nil
        imageTime = nil
        lastError = nil
        isAvailable = true
        cache.removeAll(keepingCapacity: true)
        recency.removeAll(keepingCapacity: true)
        activeTask?.cancel()
        decoder = nil
        decoderInitializationFailed = false
        sourceMIMEType = Self.previewMIMEType(forExtension: sourceExtension)
        decoderRebuildsRemaining = 2
        if Self.isUndecodable(extension: sourceExtension) {
            isAvailable = false
            onDiagnostic?(false, "Seek preview disabled: container ext=\(sourceExtension ?? "none") is not decodable by AVFoundation")
            return
        }
        onDiagnostic?(false, "Seek preview source registered revision=\(sourceRevision) source=\(Self.safeSourceDescription(url)) decoder=mpv-headless deferred-until-paused size<=440x248")
    }

    /// Suppresses background frame decoding while the main player is loading or
    /// playing. The preview player can open the same remote media and compete
    /// with playback for network and storage bandwidth, so any active or idle
    /// decoder is torn down whenever playback becomes active.
    public func setPlaybackActive(_ active: Bool) {
        guard isPlaybackActive != active else { return }
        isPlaybackActive = active
        if active {
            dismiss()
            decoder = nil
        }
    }

    public func request(at time: Double) {
        guard time.isFinite, time >= 0, time < Double(Int.max), sourceURL != nil else { return }
        guard !isPlaybackActive else { dismiss(); return }
        guard isAvailable else { return }
        let bucket = Int(time.rounded(.down))
        desiredTime = bucket
        requestGeneration += 1
        lastError = nil
        if let data = cache[bucket] {
            touch(bucket)
            imageData = data
            imageTime = bucket
            return
        }
        guard !decoderInitializationFailed else { return }
        if showsNearestWhileLoading,
           let nearest = cache.keys.min(by: { abs($0 - bucket) < abs($1 - bucket) }),
           abs(nearest - bucket) <= Self.nearestWindowSeconds, let data = cache[nearest] {
            imageData = data
            imageTime = nearest
        } else if !showsNearestWhileLoading || imageData == nil || imageTime.map({ abs($0 - bucket) > Self.nearestWindowSeconds }) ?? true {
            imageData = nil
            imageTime = nil
        }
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
        isPlaybackActive = false
        sourceRevision += 1
        sourceURL = nil
        decoder = nil
        reportedRequestBuckets.removeAll(keepingCapacity: true)
        cache.removeAll()
        recency.removeAll()
    }

    private func start(_ bucket: Int) {
        guard activeTask == nil, !isPlaybackActive, let sourceURL else { return }
        if decoder == nil {
            guard !decoderInitializationFailed else { return }
            do {
                decoder = try factory(sourceURL, sourceMIMEType)
            } catch {
                decoderInitializationFailed = true
                lastError = error.localizedDescription
                onDiagnostic?(false, "Seek preview initialization failed source=\(Self.safeSourceDescription(sourceURL)) error=\(Self.diagnosticDescription(for: error))")
                return
            }
        }
        guard let decoder else { return }
        let token = UUID()
        let revision = sourceRevision
        activeToken = token
        let requestVersion = requestGeneration
        let startedAt = ProcessInfo.processInfo.systemUptime
        if reportedRequestBuckets.insert(bucket).inserted {
            onDiagnostic?(true, "Seek preview request started revision=\(revision) time=\(bucket)s source=\(Self.safeSourceDescription(sourceURL))")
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
            if !isPlaybackActive, desiredTime == bucket {
                imageData = data
                imageTime = bucket
                lastError = nil
            }
        } else if revision == sourceRevision, let error {
            let wasCancelled = error is CancellationError || (error as? MpvThumbnailError == .cancelled)
            if wasCancelled {
                decoder = nil
            } else {
                recordFailure(error, bucket: bucket, elapsedMilliseconds: elapsedMilliseconds)
                if error as? MpvThumbnailError == .noVideo {
                    isAvailable = false
                } else if (error as NSError).domain == AVFoundationErrorDomain, decoderRebuildsRemaining > 0, let sourceURL {
                    decoderRebuildsRemaining -= 1
                    if let fresh = try? factory(sourceURL, sourceMIMEType) { decoder = fresh }
                }
                if !isPlaybackActive, desiredTime == bucket {
                    lastError = error.localizedDescription
                    if requestGeneration == requestVersion { desiredTime = nil }
                }
            }
        }
        if !isPlaybackActive, let pending = desiredTime, cache[pending] == nil {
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

    /// Default: thumbfast-style headless libmpv. If mpv cannot produce a frame
    /// for a source (other than a missing video track), fall back to
    /// AVFoundation for the rest of that source's life.
    private static let mpvFactory: (URL, String?) throws -> Thumbnail = { url, mimeType in
        let mpv = MpvThumbnailer(url: url)
        let fallback = FallbackBox()
        return { seconds in
            if let avFoundation = fallback.thumbnail { return try await avFoundation(seconds) }
            do {
                return try await mpv.frame(at: seconds)
            } catch let error as MpvThumbnailError where error == .open || error == .create {
                let avFoundation = try avFoundationThumbnail(url: url, mimeType: mimeType)
                fallback.thumbnail = avFoundation
                return try await avFoundation(seconds)
            }
        }
    }

    nonisolated private static func avFoundationThumbnail(url: URL, mimeType: String?) throws -> Thumbnail {
        // Without a MIME hint AVFoundation refuses extension-less HTTP URLs
        // served as application/octet-stream ("Cannot Open").
        let options: [String: Any] = mimeType.map { [AVURLAssetOverrideMIMETypeKey: $0] } ?? [:]
        let asset = AVURLAsset(url: url, options: options)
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

private final class FallbackBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: SeekPreviewController.Thumbnail?
    var thumbnail: SeekPreviewController.Thumbnail? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
