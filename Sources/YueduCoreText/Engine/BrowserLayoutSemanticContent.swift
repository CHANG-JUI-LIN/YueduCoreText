import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

/// Adds speech/media semantics to the existing resolved tree. DOM parsing and
/// source-text construction still have exactly one owner each.
enum BrowserLayoutSemanticContent {
    /// Inline formatting contexts retain paragraph boundaries independently of
    /// the collapsed source text. Never insert separators into persisted offsets
    /// just to let NSString discover paragraphs for selection.
    static func paragraphRanges(in root: BlockBox) -> [NSRange] {
        var ranges: [NSRange] = []
        func walk(_ box: BlockBox) {
            // A paragraph is the text selection reaches; a picture's character is not text.
            let content = box.inlineRuns.filter { $0.atomic == nil }.map(\.sourceRange).filter { $0.length > 0 }
            if let start = content.map(\.location).min(), let end = content.map(NSMaxRange).max() {
                ranges.append(NSRange(location: start, length: end - start))
            }
            for child in box.children { walk(child) }
        }
        walk(root)
        return ranges.sorted { $0.location < $1.location }
    }

    struct MediaTree {
        let root: ComputedStyleNode
        let attachments: [Int: EPUBMediaAttachment]
        let images: [String: PlatformImage]
    }

    static func prepareMedia(in root: ComputedStyleNode, renderWidth: CGFloat,
                             mediaKinds: Set<EPUBMediaKind> = [.video],
                             textColor: PlatformColor = .black) -> MediaTree {
        var attachments: [Int: EPUBMediaAttachment] = [:]
        var images: [String: PlatformImage] = [:]
        /// The element as a picture at `src`, keeping its style and attributes.
        func picture(_ node: ComputedStyleNode, _ element: HTMLDOMElementSnapshot, src: String) -> ComputedStyleNode {
            var attributes = element.attributes
            attributes["src"] = src
            return ComputedStyleNode(
                tag: "img",
                semanticElement: HTMLDOMElementSnapshot(
                    semanticPath: element.semanticPath, tagName: "img", namespace: element.namespace,
                    attributes: attributes, svgRenderability: nil
                ),
                style: node.style, children: [], nodeID: node.nodeID,
                linkTarget: node.linkTarget, anchorID: node.anchorID,
                listItemOrdinal: node.listItemOrdinal
            )
        }
        /// A card the reader starts: the media goes to the host, the card is a
        /// picture under a synthetic key (the real href stays in the media registry
        /// and is resolved by the publication adapter).
        func card(_ node: ComputedStyleNode, _ element: HTMLDOMElementSnapshot, media: EPUBMediaAttachment,
                  image: PlatformImage) -> ComputedStyleNode {
            attachments[node.nodeID] = media
            let key = "browser-\(media.kind.rawValue)-placeholder:\(node.nodeID)"
            images[key] = image
            return picture(node, element, src: key)
        }
        func dimension(_ element: HTMLDOMElementSnapshot, _ name: String) -> CGFloat? {
            element.attribute(name).flatMap { Double($0.lowercased().replacingOccurrences(of: "px", with: "")
                .trimmingCharacters(in: .whitespaces)) }.map { CGFloat(max(0, $0)) }
        }
        /// Both `width` and `height`, when both are positive (a video's placeholder).
        func size(_ element: HTMLDOMElementSnapshot) -> CGSize? {
            guard let width = dimension(element, "width"), let height = dimension(element, "height"),
                  width > 0, height > 0 else { return nil }
            return CGSize(width: width, height: height)
        }
        /// A replaced box's size: each of `width` and `height`, else html's 300 by 150.
        func box(_ element: HTMLDOMElementSnapshot) -> CGSize {
            CGSize(width: dimension(element, "width") ?? MediaPlaceholderRenderer.frameSize.width,
                   height: dimension(element, "height") ?? MediaPlaceholderRenderer.frameSize.height)
        }
        /// A picture with nothing to start, under a synthetic key.
        func still(_ node: ComputedStyleNode, _ element: HTMLDOMElementSnapshot, image: PlatformImage) -> ComputedStyleNode {
            let key = "browser-\(node.tag)-box:\(node.nodeID)"
            images[key] = image
            return picture(node, element, src: key)
        }
        /// A frame's picture, its border drawn in (`MediaPlaceholderRenderer.framed`):
        /// the node's border goes, and a length it was sized by grows by the border.
        func framed(_ node: ComputedStyleNode, content: CGSize, inner: PlatformImage?) -> (ComputedStyleNode, PlatformImage) {
            var style = node.style
            let currentColor = style.color ?? textColor
            func edge(_ width: CGFloat, _ borderStyle: BorderStyle, _ color: PlatformColor?) -> BorderEdge {
                BorderEdge(width: borderStyle == .none ? 0 : width, color: color ?? currentColor, style: borderStyle)
            }
            let top = edge(style.borderTopWidth, style.borderTopStyle, style.borderTopColor)
            let right = edge(style.borderRightWidth, style.borderRightStyle, style.borderRightColor)
            let bottom = edge(style.borderBottomWidth, style.borderBottomStyle, style.borderBottomColor)
            let left = edge(style.borderLeftWidth, style.borderLeftStyle, style.borderLeftColor)
            let image = MediaPlaceholderRenderer.framed(inner, content: content, top: top, right: right,
                                                        bottom: bottom, left: left)
            if case .px(let width) = style.width { style.width = .px(width + left.width + right.width) }
            if case .px(let height) = style.height { style.height = .px(height + top.width + bottom.width) }
            style.borderTopWidth = 0; style.borderRightWidth = 0; style.borderBottomWidth = 0; style.borderLeftWidth = 0
            style.borderTopStyle = .none; style.borderRightStyle = .none
            style.borderBottomStyle = .none; style.borderLeftStyle = .none
            let restyled = ComputedStyleNode(tag: node.tag, semanticElement: node.semanticElement, style: style,
                                             children: node.children, nodeID: node.nodeID, linkTarget: node.linkTarget,
                                             anchorID: node.anchorID, listItemOrdinal: node.listItemOrdinal)
            return (restyled, image)
        }
        func hidden(_ node: ComputedStyleNode, _ element: HTMLDOMElementSnapshot) -> ComputedStyleNode {
            var style = node.style
            style.display = .none
            style.isHidden = true
            return ComputedStyleNode(tag: node.tag, semanticElement: element, style: style, children: [],
                                     nodeID: node.nodeID, linkTarget: node.linkTarget,
                                     anchorID: node.anchorID, listItemOrdinal: node.listItemOrdinal)
        }
        func sources(_ node: ComputedStyleNode) -> [HTMLDOMElementSnapshot] {
            node.children.compactMap { child -> HTMLDOMElementSnapshot? in
                guard case .element(let source) = child, source.tag == "source" else { return nil }
                return source.semanticElement
            }
        }
        func title(_ element: HTMLDOMElementSnapshot) -> String? {
            element.attribute("title") ?? element.attribute("aria-label")
        }
        func transform(_ node: ComputedStyleNode) -> ComputedStyleNode {
            guard !node.style.isHidden, node.style.display != .none else { return node }
            if let element = node.semanticElement {
                switch node.tag {
                case "video":
                    let direct = element.attribute("src")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let source = direct.isEmpty
                        ? sources(node).first { !($0.attribute("src") ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                        : element
                    if let source, let href = source.attribute("src"), !href.isEmpty {
                        let media = EPUBMediaAttachment(
                            kind: .video, sourceHref: href,
                            mediaType: source.attribute("type"), title: element.attribute("title"),
                            posterHref: element.attribute("poster")
                        )
                        return card(node, element, media: media, image: MediaPlaceholderRenderer.videoImage(
                            maxWidth: renderWidth, intrinsicSize: size(element)))
                    }
                case "audio":
                    // html.css shows an audio only with controls (`ComputedStyleTreeBuilder`
                    // hides the rest): a control bar, never its children.
                    let source = EmbeddedContent.audioSource(element, sources: sources(node))
                    let image = MediaPlaceholderRenderer.audioImage(title: title(element))
                    if mediaKinds.contains(.audio), let source, let href = source.attribute("src") {
                        let media = EPUBMediaAttachment(kind: .audio, sourceHref: href,
                                                        mediaType: source.attribute("type"), title: title(element))
                        return card(node, element, media: media, image: image)
                    }
                    // No source: the bar shows, with nothing to play. With one, admission
                    // turns the chapter away unless the host plays audio.
                    return still(node, element, image: image)
                case "iframe":
                    let frame = box(element)
                    switch EmbeddedContent.frame(element) {
                    case .video(let src) where mediaKinds.contains(.video):
                        let media = EPUBMediaAttachment(kind: .video, sourceHref: src, title: title(element))
                        let (restyled, image) = framed(node, content: frame, inner: MediaPlaceholderRenderer.videoImage(
                            maxWidth: frame.width, intrinsicSize: frame))
                        return card(restyled, element, media: media, image: image)
                    case .webPage(let src) where mediaKinds.contains(.webPage):
                        let media = EPUBMediaAttachment(kind: .webPage, sourceHref: src, title: title(element))
                        let (restyled, image) = framed(node, content: frame, inner: MediaPlaceholderRenderer.webPageImage(
                            size: frame, title: media.title, address: src))
                        return card(restyled, element, media: media, image: image)
                    default:
                        let (restyled, image) = framed(node, content: frame, inner: nil)
                        return still(restyled, element, image: image)
                    }
                case "object", "embed":
                    if let src = EmbeddedContent.picture(element) {
                        return picture(node, element, src: src)
                    }
                    // An object that loads nothing shows its fallback content (below);
                    // an embed has none and keeps its box.
                    if node.tag == "embed" {
                        guard element.attribute("width") != nil || element.attribute("height") != nil else {
                            return hidden(node, element)
                        }
                        return still(node, element, image: MediaPlaceholderRenderer.emptyImage(size: box(element)))
                    }
                case "canvas":
                    // Nothing draws on it: an empty box of its `width` and `height`
                    // (its own size, not presentational hints), never its children.
                    return still(node, element, image: MediaPlaceholderRenderer.emptyImage(size: box(element)))
                default:
                    break
                }
            }
            var changed = false
            let children = node.children.map { child -> StyleTreeChild in
                guard case .element(let element) = child else { return child }
                let transformed = transform(element)
                changed = changed || transformed !== element
                return .element(transformed)
            }
            guard changed else { return node }
            return ComputedStyleNode(
                tag: node.tag, semanticElement: node.semanticElement, style: node.style,
                children: children, nodeID: node.nodeID,
                linkTarget: node.linkTarget, anchorID: node.anchorID,
                listItemOrdinal: node.listItemOrdinal
            )
        }
        let transformed = transform(root)
        return MediaTree(root: transformed, attachments: attachments, images: images)
    }

    static func pronunciationHints(root: ComputedStyleNode, box: BlockBox, sourceText: String) -> [TTSPronunciationHint] {
        var ipaByNode: [Int: String] = [:]
        func visit(_ node: ComputedStyleNode, inheritedIPA: String?) {
            let alphabet = node.semanticElement?.attribute("ssml:alphabet")?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let authored = node.semanticElement?.attribute("ssml:ph")?.trimmingCharacters(in: .whitespacesAndNewlines)
            let ipa = (alphabet == nil || alphabet == "ipa") && authored?.isEmpty == false ? authored : inheritedIPA
            ipaByNode[node.nodeID] = ipa
            for child in node.children {
                if case .element(let element) = child { visit(element, inheritedIPA: ipa) }
            }
        }
        visit(root, inheritedIPA: nil)
        let attributed = ipaByNode.isEmpty ? nil : NSMutableAttributedString(string: sourceText)
        var rubyHints: [TTSPronunciationHint] = []
        func record(_ range: NSRange, nodeID: Int) {
            guard let attributed, range.length > 0, NSMaxRange(range) <= attributed.length,
                  let ipa = ipaByNode[nodeID] else { return }
            attributed.addAttribute(BrowserTextAttributes.ipaPronunciation, value: ipa, range: range)
        }
        func walk(_ box: BlockBox) {
            for run in box.inlineRuns {
                if let unit = run.inlineBlock {
                    walk(unit)
                } else if let ruby = run.ruby {
                    for piece in ruby.base { record(piece.sourceRange, nodeID: piece.nodeID) }
                    let reading = ruby.reading.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !reading.isEmpty {
                        rubyHints.append(TTSPronunciationHint(range: ruby.sourceRange, reading: reading))
                    }
                } else { record(run.sourceRange, nodeID: run.nodeID) }
            }
            for child in box.children { walk(child) }
        }
        walk(box)
        let ipaHints = attributed.map {
            AuthoredPronunciation.hints(in: $0)
        } ?? []
        return (ipaHints + rubyHints.filter { ruby in
            !ipaHints.contains { NSIntersectionRange($0.range, ruby.range).length > 0 }
        }).sorted { $0.range.location < $1.range.location }
    }
}

extension DisplayTextItem {
    /// A list item's counter (`listMarkerStep`): the only text the engine draws
    /// that owns no source characters, placed at a zero-length range where its
    /// item's first line starts. A bullet is a fill, not text. Ruby annotations
    /// carry their base's range, so they never match; generated content
    /// (`::before`), once drawn, would, and needs its own test then.
    var isListMarker: Bool {
        sourceRange.length == 0 && renderedTextOverride != nil
    }
}

extension DisplayList {
    /// What VoiceOver reads for a page or scroll tile that draws this list.
    /// `pageText` is the source text at `pageRange`, and `paragraphRanges` the
    /// chapter's (`BrowserContinuousLayout.paragraphRanges`), as the host
    /// already holds both for selection.
    ///
    /// - The source has nothing between two blocks ("序幕" and "那天" run
    ///   together), so each paragraph that starts on the page starts a line.
    /// - A counter drawn here is read where its item starts, as "1." or "一、"
    ///   (list-marker design §14, decision 1): on a line of its own start,
    ///   without the suffix's trailing space, a space before the text. Bullets
    ///   are shapes and say nothing.
    /// - What starts at the end of `pageRange` belongs to the next page. A
    ///   scroll tile also draws the edge lines of its neighbours, so counting
    ///   the end would read the next tile's first number twice. An item with no
    ///   text at the very end of a page therefore goes unread; it has nothing
    ///   to say.
    /// - A picture's U+FFFC says nothing, unless `alternatives` names its source:
    ///   then it reads that text. A host passes the alternative texts of what it drew
    ///   (`BrowserExternalRenderRequest.sourceKey` → `altText`), so a formula is read.
    ///
    /// For speech only. Offsets, search and listening (TTS) use the source
    /// text, which this leaves alone.
    public func spokenText(pageText: String, pageRange: NSRange, paragraphRanges: [NSRange],
                           alternatives: [String: String] = [:]) -> String {
        let page = pageText as NSString
        func offset(_ location: Int) -> Int? {
            let offset = location - pageRange.location
            return offset >= 0 && offset < page.length ? offset : nil
        }
        // What the source does not say, by where it is said: a line break, and
        // the numbers of the items starting there. Two can start at one place
        // (`<li><ol><li>`, or an empty item and the next); markers are drawn in
        // document order, and each place keeps it.
        var breaks: [Int: [Substring]] = [:]
        for paragraph in paragraphRanges {
            if let offset = offset(paragraph.location), breaks[offset] == nil { breaks[offset] = [] }
        }
        for case .text(let text) in items where text.isListMarker {
            guard let drawn = text.renderedTextOverride, let offset = offset(text.sourceRange.location) else { continue }
            var number = Substring(drawn)
            while number.last?.isWhitespace == true { number.removeLast() }
            breaks[offset, default: []].append(number)
        }
        // A named picture's text stands for its U+FFFC.
        var spokenPictures: [Int: String] = [:]
        if !alternatives.isEmpty {
            for case .image(let image) in items where !image.isBackgroundPaint {
                guard let alt = alternatives[image.source], !alt.isEmpty,
                      let offset = offset(image.sourceRange.location),
                      page.character(at: offset) == 0xFFFC else { continue }
                spokenPictures[offset] = alt
            }
        }
        var spoken = ""
        var cursor = 0
        for offset in Set(breaks.keys).union(spokenPictures.keys).sorted() where offset >= cursor {
            spoken += page.substring(with: NSRange(location: cursor, length: offset - cursor))
            cursor = offset
            if let numbers = breaks[offset] {
                spoken += "\n" + numbers.map { "\($0) " }.joined(separator: "\n")
            }
            if let alt = spokenPictures[offset] {
                spoken += " \(alt) "
                cursor = offset + 1
            }
        }
        spoken += page.substring(from: cursor)
        return spoken.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
