import SwiftUI
import AppKit
import QuickLookUI
import MedinaCore

/// How a selected asset should be previewed inline in the inspector.
enum PreviewKind {
    /// `sniff`: unknown or octet-stream files — fetch raw bytes and show them
    /// as text when they decode cleanly. `shortcut`: `.url`/`.webloc` links.
    case image, pdf, markdown, code, web, shortcut, sniff, unsupported
}

/// The item inspector: an editorial header plus a rich inline preview chosen by
/// file kind — zoomable image, inline PDF, rendered Markdown, highlighted code,
/// or a sandboxed web view for HTML/SVG — with Quick Look and download actions.
struct ItemDetail: View {
    let item: TreeNode
    let client: MedinaAPIClient?
    let progress: LessonProgress?
    var onPlay: (TreeNode) -> Void
    var onClose: (() -> Void)? = nil

    @Environment(\.colorScheme) private var scheme
    @State private var isWorking = false
    @State private var isDownloading = false
    @State private var errorMessage: String?
    @State private var technicalError: String?
    @State private var canRetryPreview = false
    @State private var previewData: Data?
    @State private var webMimeType: String = "text/html"
    @State private var localPreviewURL: URL?
    @State private var showingPreview = false
    /// Text recovered from raw content when the server won't preview a file.
    @State private var sniffedText: String?
    @State private var sniffedSyntax: String?
    @State private var shortcutURL: URL?

    private var kind: PreviewKind { Self.previewKind(for: item) }
    /// Decoded UTF-8 text for code/markdown; nil for binary kinds.
    private var previewText: String? {
        if let sniffedText { return sniffedText }
        guard kind == .code || kind == .markdown, let data = previewData else { return nil }
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Theme.hairline.frame(height: 1)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .font(Theme.body(13))
        .task(id: item.id) { await loadPreviewData() }
        .sheet(isPresented: $showingPreview, onDismiss: removePreviewFile) {
            if let localPreviewURL {
                NativeQuickLookPreview(url: localPreviewURL)
                    .frame(minWidth: 700, minHeight: 500)
            }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Chip(typeLabel, systemImage: typeIcon,
                     tint: item.type == "lesson" ? Theme.accentText : Theme.secondaryText)
                if let lang = CodeViewer.language(for: item.fileExtension) {
                    Chip(lang.uppercased(), tint: Theme.accentText)
                }
                if progress?.isEffectivelyComplete == true {
                    Chip("Completed", systemImage: "checkmark", tint: Theme.doneText)
                }
                Spacer()
                if let onClose {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 30, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Return to course")
                    .help("Close preview and return to the course")
                }
            }
            Text(item.title)
                .font(Theme.display(25, .semibold))
                .lineLimit(3)
            HStack(spacing: 10) {
                if let name = item.originalName, name != item.title {
                    Label(name, systemImage: "doc.text")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                }
                if let size = item.sizeBytes {
                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        .font(Theme.label(10)).foregroundStyle(.tertiary)
                }
            }
            actions
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 19)
        .background(Theme.card)
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 10) {
            switch item.type {
            case "lesson":
                Button { onPlay(item) } label: {
                    Label(resumeLabel, systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent).tint(Theme.accentColor)
            case "asset_directory":
                Button { Task { await downloadAsset() } } label: {
                    actionLabel(isDownloading ? "Downloading…" : "Download folder as ZIP",
                                systemImage: "archivebox")
                }.disabled(isWorking || client == nil)
            case "asset":
                if supportsQuickLook {
                    Button { Task { await loadPreview() } } label: {
                        Label("Open Fullscreen", systemImage: "arrow.up.left.and.arrow.down.right")
                    }.disabled(isWorking || client == nil)
                }
                if let text = previewText {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    } label: { Label("Copy", systemImage: "doc.on.doc") }
                }
                Button { Task { await downloadAsset() } } label: {
                    actionLabel(isDownloading ? "Downloading…" : "Download",
                                systemImage: "arrow.down.to.line")
                }.disabled(isWorking || client == nil)
            default:
                EmptyView()
            }
        }
    }

    private func actionLabel(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 6) {
            if isDownloading { ProgressView().controlSize(.small) }
            Label(title, systemImage: systemImage)
        }
        .frame(minWidth: 112, alignment: .center)
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if item.type == "lesson" {
            centered {
                VStack(spacing: 8) {
                    Image(systemName: item.mediaKind == "audio" ? "music.note" : "play.rectangle")
                        .font(.system(size: 40)).foregroundStyle(Theme.accentText)
                    Text(resumeLabel).font(Theme.body(13)).foregroundStyle(Theme.secondaryText)
                }
            }
        } else if let errorMessage {
            centered {
                VStack(spacing: 12) {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.secondaryText).font(.callout)
                        .multilineTextAlignment(.center)
                    if canRetryPreview {
                        Button("Retry preview") { Task { await loadPreviewData() } }
                            .disabled(isWorking)
                    }
                    if let technicalError {
                        DisclosureGroup("Technical details") {
                            Text(technicalError)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                        }
                        .font(Theme.body(11))
                    }
                }
            }
        } else if isWorking && previewData == nil {
            centered { ProgressView("Loading…").controlSize(.small) }
        } else {
            preview
        }
    }

    @ViewBuilder private var preview: some View {
        switch kind {
        case .image:
            if let data = previewData, let image = NSImage(data: data) {
                ImagePreview(image: image).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { unsupportedState }
        case .pdf:
            if let data = previewData {
                PDFPreview(data: data).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { unsupportedState }
        case .markdown:
            if let text = previewText {
                MarkdownPreview(text: text).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { unsupportedState }
        case .code:
            if let text = previewText {
                CodeViewer(code: text, fileExtension: item.fileExtension)
            } else { unsupportedState }
        case .web:
            if let data = previewData {
                WebDocumentPreview(data: data, mimeType: webMimeType)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { unsupportedState }
        case .shortcut:
            if let shortcutURL { shortcutCard(shortcutURL) }
            else if let sniffedText { CodeViewer(code: sniffedText, fileExtension: nil) }
            else { unsupportedState }
        case .sniff:
            if let sniffedText {
                CodeViewer(code: sniffedText, fileExtension: sniffedSyntax)
            } else { unsupportedState }
        case .unsupported:
            unsupportedState
        }
    }

    /// Binary or unknown files: say what the file is and offer the one useful
    /// action, rather than presenting it as an error.
    private var unsupportedState: some View {
        let (symbol, tint) = FileTypeIcon.resolve(fileExtension: item.fileExtension, name: item.originalName ?? item.title)
        let ext = (item.fileExtension ?? "").trimmingCharacters(in: CharacterSet(charactersIn: ". ")).uppercased()
        return centered {
            VStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 72, height: 72)
                    .background(tint.opacity(scheme == .dark ? 0.2 : 0.1), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                VStack(spacing: 4) {
                    Text(ext.isEmpty ? "Binary file" : "\(ext) file")
                        .font(Theme.display(17, .semibold))
                    Text("This file can’t be shown inline. Download it to open it in the app it belongs to.")
                        .font(Theme.body(12))
                        .foregroundStyle(Theme.secondaryText)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 280)
                }
                Button { Task { await downloadAsset() } } label: {
                    Label(isDownloading ? "Downloading…" : "Download", systemImage: "arrow.down.to.line")
                }
                .buttonStyle(.borderedProminent)
                    .tint(Theme.accentColor)
                .disabled(isWorking || client == nil)
            }
        }
    }

    /// `.url` / `.webloc` files are just links: show where they go.
    private func shortcutCard(_ url: URL) -> some View {
        centered {
            VStack(spacing: 14) {
                Image(systemName: "link")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Theme.accentText)
                    .frame(width: 72, height: 72)
                    .background(Theme.accent.opacity(scheme == .dark ? 0.22 : 0.1), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                VStack(spacing: 4) {
                    Text(url.host() ?? url.absoluteString)
                        .font(Theme.display(17, .semibold))
                    Text(url.absoluteString)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                        .frame(maxWidth: 320)
                }
                HStack(spacing: 10) {
                    Button { NSWorkspace.shared.open(url) } label: {
                        Label("Open in browser", systemImage: "safari")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accentColor)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    } label: { Label("Copy link", systemImage: "doc.on.doc") }
                }
            }
        }
    }

    private func centered<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        VStack { Spacer(); content(); Spacer() }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
    }

    // MARK: Derived

    private var typeLabel: String { item.type.replacingOccurrences(of: "_", with: " ").capitalized }
    private var typeIcon: String {
        switch item.type {
        case "lesson": return "play.rectangle"
        case "asset_directory": return "folder"
        default: return "doc"
        }
    }
    private var resumeLabel: String {
        if let p = progress, p.positionSeconds > 1, !p.isEffectivelyComplete,
           let at = Duration.lessonLabel(seconds: p.positionSeconds) {
            return "Play (last at \(at))"
        }
        return "Play from beginning"
    }
    /// Quick Look is only offered where fullscreen adds something the inline
    /// preview can't: images (zoom/pan at full resolution) and PDFs (full
    /// reader). Code, Markdown, and web already render fully inline, so a
    /// Quick Look button there is redundant.
    private var supportsQuickLook: Bool {
        kind == .image || kind == .pdf
    }

    /// Classifies an asset into the inline preview to render. Extension is the
    /// primary signal (the server's mime database is incomplete — `.kt`, `.webp`
    /// and others often arrive as `application/octet-stream`), with MIME as a
    /// fallback. Mirrors the server's widened `previewable` allowlist.
    static func previewKind(for item: TreeNode) -> PreviewKind {
        guard item.type == "asset" else { return .unsupported }
        let ext = (item.fileExtension ?? "").trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
        let mime = (item.mimeType ?? "").split(separator: ";", maxSplits: 1).first.map(String.init)?.lowercased() ?? ""
        if ["html", "htm", "xhtml", "svg", "svgz"].contains(ext) || mime == "text/html"
            || mime == "application/xhtml+xml" || mime == "image/svg+xml" { return .web }
        if Self.imageExtensions.contains(ext) || mime.hasPrefix("image/") { return .image }
        if ext == "pdf" || mime == "application/pdf" { return .pdf }
        if ext == "md" || ext == "markdown" { return .markdown }
        if CodeViewer.supports(extension: item.fileExtension, mimeType: item.mimeType) || mime.hasPrefix("text/") {
            return .code
        }
        if ["url", "webloc"].contains(ext) { return .shortcut }
        if Self.binaryExtensions.contains(ext) || mime.hasPrefix("video/") || mime.hasPrefix("audio/") {
            return .unsupported
        }
        // Unknown/octet-stream: config files like `.classpath` or `*.prefs`
        // are usually text. Sniff small files; leave large ones alone.
        if (item.sizeBytes ?? 0) <= Self.sniffLimit { return .sniff }
        return .unsupported
    }

    private static let sniffLimit: Int64 = 2 * 1024 * 1024

    /// Extensions known to be binary, never worth sniffing.
    private static let binaryExtensions: Set<String> = [
        "class", "jar", "war", "ear", "zip", "gz", "tgz", "tar", "rar", "7z", "bz2", "xz", "exe", "dll", "so",
        "dylib", "o", "a", "lib", "bin", "dat", "iso", "dmg", "pkg", "msi", "deb", "rpm", "apk", "ipa",
        "mp4", "mov", "mkv", "avi", "webm", "mp3", "wav", "flac", "aac", "m4a", "ogg", "ttf", "otf", "woff",
        "woff2", "eot", "psd", "ai", "sketch", "fig", "xd", "doc", "docx", "xls", "xlsx", "ppt", "pptx",
        "odt", "ods", "odp", "key", "pages", "numbers", "db", "sqlite", "pyc", "pdb", "idx", "pack",
    ]

    /// Decodes bytes as text only when they look like text: no NULs and few
    /// control characters in the first 8 KB.
    static func decodeText(_ data: Data) -> String? {
        let head = data.prefix(8192)
        if head.contains(0) { return nil }
        let controls = head.filter { $0 < 0x09 || ($0 > 0x0D && $0 < 0x20) }.count
        if !head.isEmpty, Double(controls) / Double(head.count) > 0.02 { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    /// A syntax hint for sniffed text so highlighting still helps.
    static func syntaxGuess(for text: String, name: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<?xml") || (trimmed.hasPrefix("<") && trimmed.hasSuffix(">")) { return "xml" }
        if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")) {
            if (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) != nil { return "json" }
        }
        let lower = name.lowercased()
        if lower.hasSuffix("prefs") || lower.hasSuffix("properties") || lower.hasSuffix(".cfg") { return "properties" }
        let lines = trimmed.split(separator: "\n").prefix(20)
        if !lines.isEmpty, lines.filter({ $0.contains("=") || $0.hasPrefix("#") }).count * 10 >= lines.count * 8 {
            return "properties"
        }
        return nil
    }

    /// Reads the target of a Windows `.url` (INI `URL=`) or macOS `.webloc` (plist).
    static func shortcutTarget(in data: Data) -> URL? {
        if let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let raw = plist["URL"] as? String, let url = URL(string: raw) {
            return url
        }
        guard let text = decodeText(data) else { return nil }
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("url="),
               let url = URL(string: String(trimmed.dropFirst(4))),
               let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
                return url
            }
        }
        return nil
    }

    /// Raster/vector image extensions renderable by `NSImage`; kept in sync with
    /// the server's `imageExtensions`. SVG is routed to the web view instead.
    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "bmp", "avif", "tiff", "tif", "ico", "heic", "heif",
    ]

    // MARK: Loading

    @MainActor private func loadPreviewData() async {
        previewData = nil
        sniffedText = nil
        sniffedSyntax = nil
        shortcutURL = nil
        errorMessage = nil
        technicalError = nil
        canRetryPreview = false
        guard item.type == "asset", let client else { return }
        let kind = self.kind
        guard kind != .unsupported else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            switch kind {
            case .web:
                // HTML/SVG are 415 on /preview; fetch raw bytes from /content.
                let (data, mime) = try await client.fetchContent(id: item.id)
                previewData = data
                webMimeType = mime ?? (item.mimeType ?? "text/html")
            case .shortcut:
                let (data, _) = try await client.fetchContent(id: item.id)
                shortcutURL = Self.shortcutTarget(in: data)
                if shortcutURL == nil, let text = Self.decodeText(data) { sniffedText = text }
            case .sniff:
                let (data, _) = try await client.fetchContent(id: item.id)
                if let text = Self.decodeText(data) {
                    sniffedText = text
                    sniffedSyntax = Self.syntaxGuess(for: text, name: item.originalName ?? item.title)
                }
            case .code, .markdown:
                do {
                    previewData = try await client.previewAsset(id: item.id)
                } catch let MedinaAPIError.httpStatus(status, _) where status == 415 {
                    // The server's preview allowlist is narrower than what is
                    // readable as text; fall back to the raw bytes.
                    let (data, _) = try await client.fetchContent(id: item.id)
                    if let text = Self.decodeText(data) { sniffedText = text } else { previewData = nil }
                }
            default:
                previewData = try await client.previewAsset(id: item.id)
            }
        } catch let MedinaAPIError.httpStatus(status, _) where status == 415 {
            errorMessage = "The server does not allow inline preview for this file. Download the original instead."
            technicalError = "HTTP 415"
        } catch let MedinaAPIError.httpStatus(status, _) where status == 404 {
            errorMessage = "This file is no longer available. Rescan the library to refresh its contents."
            technicalError = "HTTP 404"
        } catch {
            errorMessage = "The preview could not be loaded. Check the server connection and try again."
            technicalError = error.localizedDescription
            canRetryPreview = true
        }
    }

    @MainActor private func loadPreview() async {
        guard let client else { return }
        isWorking = true; errorMessage = nil; technicalError = nil; canRetryPreview = false
        defer { isWorking = false }
        do {
            localPreviewURL = try await AssetActions.fetchPreviewFile(item, client: client)
            showingPreview = true
        } catch let MedinaAPIError.httpStatus(status, _) where status == 415 {
            errorMessage = "The server does not allow inline preview for this file. Download the original instead."
            technicalError = "HTTP 415"
        } catch {
            errorMessage = "The preview could not be opened. Try downloading the original file."
            technicalError = error.localizedDescription
        }
    }

    @MainActor private func downloadAsset() async {
        guard let client else { return }
        isWorking = true; errorMessage = nil; technicalError = nil; canRetryPreview = false
        isDownloading = true
        defer { isWorking = false; isDownloading = false }
        do {
            try await AssetActions.download(item, client: client)
        } catch {
            errorMessage = "The download failed. Check the server connection and try again."
            technicalError = error.localizedDescription
        }
    }

    private var suggestedFilename: String { AssetActions.suggestedFilename(for: item) }

    private func removePreviewFile() {
        if let localPreviewURL { try? FileManager.default.removeItem(at: localPreviewURL) }
        localPreviewURL = nil
    }
}

struct NativeQuickLookPreview: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> NSView {
        guard let view = QLPreviewView(frame: .zero, style: .normal) else {
            return NSTextField(labelWithString: "Quick Look is unavailable for this file.")
        }
        view.previewItem = url as NSURL
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {
        (view as? QLPreviewView)?.previewItem = url as NSURL
    }
}
