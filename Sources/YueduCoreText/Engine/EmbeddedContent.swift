import Foundation
import SwiftSoup

/// What an embedding element shows, decided in one place for admission
/// (`BrowserChapterAdmission`) and for the media pass
/// (`BrowserLayoutSemanticContent.prepareMedia`), so the two never disagree.
///
/// Measured in WKWebView on iOS 27.2 with content scripts off, as the reader and
/// the fidelity reference read a book: none of these elements ever shows its
/// children except an `object` that loads nothing.
/// - `audio` with controls: a 250 by 31 control bar, with a source or without.
///   The host plays one with a source (`.audio`).
/// - `iframe`: a box with a 2px inset border, 300 by 150 unless sized. A video file
///   plays as a `video`; a web page (`http`, `https`, or a page a book source built
///   as `data:text/html`) is a card the host loads live (`.webPage`); anything else,
///   and a tracker of a pixel or less, is an empty box.
/// - `object` and `embed` of a picture type show the picture. Any other type has no
///   player: an `object` shows its fallback content, an `embed` an empty box.
/// - `canvas`: an empty box (no script draws on it), 300 by 150 unless sized.
enum EmbeddedContent {
    enum Frame: Equatable {
        case video(src: String)
        case webPage(src: String)
        case empty
    }

    /// File extensions that mean a frame's `src` is the video itself.
    static let videoExtensions: Set<String> = ["mp4", "m4v", "mov", "webm", "m3u8"]
    static let pictureExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "tif", "tiff", "heic"]

    static func frame(_ element: HTMLDOMElementSnapshot) -> Frame {
        let src = (element.attribute("src") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !src.isEmpty else { return .empty }
        let lower = src.lowercased()
        let web = lower.hasPrefix("https://") || lower.hasPrefix("http://")
        if !lower.hasPrefix("data:"), let ext = pathExtension(src), videoExtensions.contains(ext) { return .video(src: src) }
        guard web || lower.hasPrefix("data:text/html"), !isTracker(element) else { return .empty }
        return .webPage(src: src)
    }

    /// The source an `audio` plays: its `src`, else its first `source` child's.
    static func audioSource(_ element: HTMLDOMElementSnapshot, sources: [HTMLDOMElementSnapshot]) -> HTMLDOMElementSnapshot? {
        if !(element.attribute("src") ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return element }
        return sources.first { !($0.attribute("src") ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// The picture an `object` (`data`) or `embed` (`src`) shows, when its type,
    /// or without one the address's extension, is a picture.
    static func picture(_ element: HTMLDOMElementSnapshot) -> String? {
        let key = element.tagName == "object" ? "data" : "src"
        let address = (element.attribute(key) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return nil }
        let type = (element.attribute("type") ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !type.isEmpty { return type.hasPrefix("image/") ? address : nil }
        guard let ext = pathExtension(address), pictureExtensions.contains(ext) else { return nil }
        return address
    }

    /// What the host has to play for the chapter to lay out here: one kind per
    /// element that becomes a card.
    static func requiredMediaKinds(in document: Document) -> Set<EPUBMediaKind> {
        var kinds: Set<EPUBMediaKind> = []
        for element in (try? document.select("audio[controls], iframe[src]").array()) ?? [] {
            let snapshot = SwiftSoupHTMLSemanticAdapter.snapshot(element)
            if snapshot.tagName == "audio" {
                let sources = ((try? element.select("source").array()) ?? []).map(SwiftSoupHTMLSemanticAdapter.snapshot)
                if audioSource(snapshot, sources: sources) != nil { kinds.insert(.audio) }
            } else {
                switch frame(snapshot) {
                case .video: kinds.insert(.video)
                case .webPage: kinds.insert(.webPage)
                case .empty: break
                }
            }
        }
        return kinds
    }

    /// A frame whose `width` or `height` attribute is a pixel or less: a tracker,
    /// an empty box rather than a card.
    private static func isTracker(_ element: HTMLDOMElementSnapshot) -> Bool {
        ["width", "height"].contains { key in
            guard let raw = element.attribute(key)?.lowercased().replacingOccurrences(of: "px", with: ""),
                  let value = Double(raw.trimmingCharacters(in: .whitespaces)) else { return false }
            return value <= 1
        }
    }

    private static func pathExtension(_ address: String) -> String? {
        let path = (URL(string: address)?.path ?? address).lowercased()
        guard let dot = path.lastIndex(of: "."), path[dot...].count > 1 else { return nil }
        let ext = String(path[path.index(after: dot)...])
        return ext.contains("/") ? nil : ext
    }
}
