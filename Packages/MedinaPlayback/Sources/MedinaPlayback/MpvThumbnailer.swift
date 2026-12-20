import AppKit
import CMpvShim
import CMpvSystem
import Foundation

/// Errors from the headless libmpv thumbnailer.
enum MpvThumbnailError: Error, LocalizedError {
    case create, open, timeout, noVideo, render, encode, cancelled

    init(status: Int32) {
        switch status {
        case Int32(MEDINA_THUMB_ERR_OPEN): self = .open
        case Int32(MEDINA_THUMB_ERR_TIMEOUT): self = .timeout
        case Int32(MEDINA_THUMB_ERR_NO_VIDEO): self = .noVideo
        case Int32(MEDINA_THUMB_ERR_CREATE): self = .create
        case Int32(MEDINA_THUMB_ERR_CANCELLED): self = .cancelled
        default: self = .render
        }
    }

    var errorDescription: String? {
        switch self {
        case .create: "The preview decoder could not start."
        case .open: "The preview decoder could not open this lesson."
        case .timeout: "The preview frame took too long to decode."
        case .noVideo: "This lesson has no video track."
        case .render: "The preview frame could not be rendered."
        case .encode: "The preview frame could not be encoded."
        case .cancelled: "The preview request was cancelled."
        }
    }
}

private struct SendableThumbHandle: @unchecked Sendable {
    let pointer: OpaquePointer
}

/// Thumbfast-style seek previews: a second, headless libmpv instance opens
/// the same stream with audio/subtitles off, seeks to the nearest keyframe,
/// and reads one downscaled frame back with `screenshot-raw`. Decoding goes
/// through mpv's own demuxers, so it works for every format the player
/// plays — no AVFoundation container sniffing.
///
/// All libmpv calls for one source run on a private serial queue; the
/// instance is created lazily on the first request and destroyed when
/// cancelled or deallocated.
final class MpvThumbnailer: @unchecked Sendable {
    static let maxWidth = 440
    static let maxHeight = 248

    private let queue = DispatchQueue(label: "com.medina.seek-preview.mpv", qos: .userInitiated)
    private let stateLock = NSLock()
    private let url: String
    private var thumb: OpaquePointer?
    private var isCancelled = false
    private var buffer = [UInt8](repeating: 0, count: MpvThumbnailer.maxWidth * MpvThumbnailer.maxHeight * 4)
    private var startedAt: Date?
    /// Keyframe spans already decoded: a keyframe seek to `t` landing on `k`
    /// means every time in `k...t` shows the same frame, so later requests in
    /// that span are answered without touching the network.
    private struct Span { let keyframe: Double; var maxRequested: Double; let data: Data }
    private var spans: [Span] = []
    private let spanLimit = 120

    init(url: URL) {
        self.url = url.absoluteString
    }

    /// Immediately wakes any blocked open/seek wait and tears down the
    /// headless libmpv instance so it cannot compete with active playback.
    func cancel() {
        let shouldScheduleDestroy: Bool = stateLock.withLock {
            isCancelled = true
            if let thumb {
                medina_thumb_cancel(thumb)
                return true
            }
            return false
        }
        if shouldScheduleDestroy {
            queue.async { [weak self] in self?.destroyHandleLocked() }
        }
    }

    deinit {
        let handle: SendableThumbHandle? = stateLock.withLock {
            isCancelled = true
            guard let current = thumb else { return nil }
            medina_thumb_cancel(current)
            thumb = nil
            return SendableThumbHandle(pointer: current)
        }
        if let handle {
            queue.async { medina_thumb_destroy(handle.pointer) }
        }
    }

    /// Decodes one frame near `seconds` and returns it as PNG data.
    func frame(at seconds: Double) async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    do { continuation.resume(returning: try renderLocked(seconds)) }
                    catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { [weak self] in
            self?.cancel()
        }
    }

    private func destroyHandleLocked() {
        let handle: OpaquePointer? = stateLock.withLock {
            let current = thumb
            thumb = nil
            return current
        }
        if let handle {
            medina_thumb_destroy(handle)
        }
    }

    private func renderLocked(_ seconds: Double) throws -> Data {
        if stateLock.withLock({ isCancelled }) {
            destroyHandleLocked()
            throw MpvThumbnailError.cancelled
        }
        if let index = spans.firstIndex(where: { $0.keyframe <= seconds && seconds <= $0.maxRequested + 0.001 }) {
            let span = spans.remove(at: index)
            spans.append(span)
            return span.data
        }
        var currentThumb = stateLock.withLock { thumb }
        if currentThumb == nil {
            guard let created = url.withCString({ medina_thumb_create($0) }) else { throw MpvThumbnailError.create }
            let cancelledDuringCreate = stateLock.withLock { () -> Bool in
                if isCancelled { return true }
                thumb = created
                return false
            }
            if cancelledDuringCreate {
                medina_thumb_destroy(created)
                throw MpvThumbnailError.cancelled
            }
            currentThumb = created
        }
        var width: Int32 = 0
        var height: Int32 = 0
        var landed: Double = -1
        // The first call also opens the stream, so allow it more time.
        let timeout: Int32 = startedAt == nil ? 30_000 : 8_000
        startedAt = startedAt ?? Date()
        let status = buffer.withUnsafeMutableBufferPointer { pointer in
            medina_thumb_render(currentThumb, seconds, Int32(Self.maxWidth), Int32(Self.maxHeight),
                                pointer.baseAddress, &width, &height, &landed, timeout)
        }
        if status == Int32(MEDINA_THUMB_ERR_CANCELLED) || stateLock.withLock({ isCancelled }) {
            destroyHandleLocked()
            throw MpvThumbnailError.cancelled
        }
        guard status == Int32(MEDINA_THUMB_OK), width > 0, height > 0 else {
            throw MpvThumbnailError(status: status)
        }
        let data = try Self.encode(buffer, width: Int(width), height: Int(height))
        if landed >= 0, landed <= seconds + 0.5 {
            if let index = spans.firstIndex(where: { abs($0.keyframe - landed) < 0.01 }) {
                spans[index].maxRequested = max(spans[index].maxRequested, seconds)
            } else {
                spans.append(Span(keyframe: landed, maxRequested: seconds, data: data))
                if spans.count > spanLimit { spans.removeFirst() }
            }
        }
        return data
    }

    /// BGRx → PNG. Encoding a 440×248 frame takes a few milliseconds.
    static func encode(_ pixels: [UInt8], width: Int, height: Int) throws -> Data {
        let bytesPerRow = width * 4
        let byteCount = bytesPerRow * height
        guard byteCount <= pixels.count,
              let provider = CGDataProvider(data: Data(pixels.prefix(byteCount)) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue
                                                           | CGImageAlphaInfo.noneSkipFirst.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw MpvThumbnailError.encode }
        return data
    }
}
