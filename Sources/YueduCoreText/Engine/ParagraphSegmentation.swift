import Foundation

/// `BrowserLayoutConfig.paragraphSegmenter` on a built box tree, before layout: offers the
/// client the chapter's paragraphs, then turns each paragraph it answers for into a
/// container of anonymous blocks, one per piece.
///
/// Only boxes change. A block boundary writes no character into the source text, and each
/// piece holds the very runs, cut at the piece's edges, that held its characters before, so
/// every offset into the chapter stays where it was. A hidden character keeps its offset in
/// a run of its own, shaped as a box of no size (`InlineRun.ZeroWidthLead.hidden`).
///
/// The walk and the splitting run on a test thread's 512 KB stack in unoptimized builds:
/// the recursive walk holds no style, and the work on a paragraph is in `@inline(never)`
/// functions of its own (`NestingStackTests`).
enum ParagraphSegmentation {
    private struct Candidate {
        let box: BlockBox
        let range: NSRange
    }

    /// Splits the paragraphs the client answers for; the pieces that shrink to fit, for
    /// `measure` once the reader's text styling has run.
    static func apply(to root: BlockBox, sourceText: String, config: BrowserLayoutConfig) -> [BlockBox] {
        guard let segmenter = config.paragraphSegmenter, config.writingMode == .horizontal else { return [] }
        var candidates: [Candidate] = []
        collect(root, into: &candidates)
        guard !candidates.isEmpty else { return [] }
        var shrinking: [BlockBox] = []
        let text = sourceText as NSString
        let paragraphs = candidates.map {
            BrowserParagraph(sourceRange: $0.range, text: text.substring(with: $0.range), tag: $0.box.debugTag.lowercased())
        }
        var answered = Set<Int>()
        for answer in segmenter(paragraphs) where candidates.indices.contains(answer.paragraph) {
            let candidate = candidates[answer.paragraph]
            guard !cutsACluster(answer, in: candidate.range, of: text) else {
                config.onDiagnostic?(CSSFrontendDiagnostic(
                    stage: .style, stylesheet: nil, semanticPath: "node[\(candidate.box.debugNodeID)]",
                    property: nil, message: "paragraphSegmenter cuts a character in two; laid out whole"))
                continue
            }
            guard answered.insert(answer.paragraph).inserted else {
                config.onDiagnostic?(CSSFrontendDiagnostic(
                    stage: .style, stylesheet: nil, semanticPath: "node[\(candidate.box.debugNodeID)]",
                    property: nil, message: "paragraphSegmenter answered a paragraph twice; the first answer kept"))
                continue
            }
            guard let pieces = split(candidate.box, range: candidate.range, by: answer, config: config) else {
                config.onDiagnostic?(CSSFrontendDiagnostic(
                    stage: .style, stylesheet: nil, semanticPath: "node[\(candidate.box.debugNodeID)]",
                    property: nil, message: "paragraphSegmenter pieces do not cover the paragraph; laid out whole"))
                continue
            }
            shrinking += pieces
        }
        return shrinking
    }

    /// Each piece that shrinks to fit as wide as its text, measured as it is shaped: in the
    /// reader's text styling, which may set it larger than its style says.
    @inline(never)
    static func measure(_ pieces: [BlockBox], config: BrowserLayoutConfig) {
        for piece in pieces {
            piece.shrinkToFitContentWidth = BoxTreeBuilder.maxContentWidth(of: piece, available: config.renderWidth,
                                                                           config: config)
        }
    }

    /// The paragraphs under `box`, in document order.
    private static func collect(_ box: BlockBox, into candidates: inout [Candidate]) {
        if let range = paragraphRange(of: box) {
            candidates.append(Candidate(box: box, range: range))
            return
        }
        guard descends(into: box) else { return }
        for child in box.children {
            collect(child, into: &candidates)
        }
    }

    /// Whether a paragraph inside `box` is in the chapter's normal flow.
    @inline(never)
    private static func descends(into box: BlockBox) -> Bool {
        !box.isOutOfFlow && !box.styleIsTable && !box.styleIsFlexContainer && !box.isInlineBlock
            && box.imageAttachment == nil
    }

    /// The characters of a block of nothing but text, contiguous in the source text, whose
    /// runs each hold their characters one to one; nil for any other box.
    @inline(never)
    private static func paragraphRange(of box: BlockBox) -> NSRange? {
        guard box.children.isEmpty, !box.inlineRuns.isEmpty, descends(into: box), !box.styleIsListItem,
              box.listMarkers.isEmpty, box.unanchoredListMarker == nil else { return nil }
        var end: Int?
        for run in box.inlineRuns {
            guard !run.isAtomicUnit, !run.isGeneratedText, run.decorationEdge == nil, run.inlineDecorations.isEmpty,
                  run.sourceRange.length > 0, run.text.utf16.count == run.sourceRange.length else { return nil }
            if let end, run.sourceRange.location != end { return nil }
            end = NSMaxRange(run.sourceRange)
        }
        guard let start = box.inlineRuns.first?.sourceRange.location, let end else { return nil }
        return NSRange(location: start, length: end - start)
    }

    /// Replaces `box`'s runs with one anonymous block per piece, and returns those that shrink
    /// to fit. nil, changing nothing, when the pieces do not cover `range` in order or cut a
    /// character in two.
    @inline(never)
    private static func split(_ box: BlockBox, range: NSRange, by answer: BrowserParagraphSegmentation,
                              config: BrowserLayoutConfig) -> [BlockBox]? {
        guard !answer.pieces.isEmpty else { return [] }
        var location = range.location
        for piece in answer.pieces {
            guard piece.sourceRange.location == location, piece.sourceRange.length > 0 else { return nil }
            location = NSMaxRange(piece.sourceRange)
        }
        guard location == NSMaxRange(range) else { return nil }
        var pieces: [BlockBox] = []
        var shrinking: [BlockBox] = []
        for piece in answer.pieces {
            guard let runs = runs(of: box.inlineRuns, in: piece.sourceRange, hidden: answer.hiddenRanges,
                                  textDeclarations: piece.textDeclarations, config: config) else { return nil }
            let made = pieceBox(piece, runs: runs, in: box, config: config)
            pieces.append(made)
            if piece.shrinksToFit { shrinking.append(made) }
        }
        box.inlineRuns = []
        box.children = pieces
        box.isSplitParagraph = true
        // The reader's paragraph spacing follows a paragraph's last line, once: the pieces
        // take none, and the paragraph keeps it below them, as room no margin collapses through.
        if box.styleParagraphSpacing > 0 {
            box.style.paddingBottom = BrowserLayoutSemanticContent.grown(
                box.style.paddingBottom, by: box.styleParagraphSpacing, fontSize: box.style.fontSize,
                rootFontSize: config.rootFontSize)
        }
        return shrinking
    }

    @inline(never)
    private static func pieceBox(_ piece: BrowserParagraphPiece, runs: [InlineRun], in box: BlockBox,
                                 config: BrowserLayoutConfig) -> BlockBox {
        var style = BoxTreeBuilder.anonymousBlockStyle(inheriting: box.style)
        ComputedStylePropertyApplier.applyClientDeclarations(piece.textDeclarations, to: &style, parent: box.style,
                                                             config: config)
        ComputedStylePropertyApplier.applyClientDeclarations(piece.boxDeclarations, to: &style, parent: box.style,
                                                             config: config)
        style.configParagraphSpacing = 0
        let result = BlockBox(style: style, boxType: .anonymous, inlineRuns: runs, ownsFirstFormattedLine: true)
        result.parentBox = box
        result.debugNodeID = box.debugNodeID
        result.hostDecoration = piece.decoration
        return result
    }

    /// The parts of `runs` inside `range`, cut at its edges and restyled, each hidden
    /// character in a run of its own shaped with no width; nil when an edge falls inside a
    /// character.
    @inline(never)
    private static func runs(of runs: [InlineRun], in range: NSRange, hidden: [NSRange], textDeclarations: String,
                             config: BrowserLayoutConfig) -> [InlineRun]? {
        var result: [InlineRun] = []
        for run in runs {
            let overlap = NSIntersectionRange(run.sourceRange, range)
            guard overlap.length > 0 else { continue }
            let units = Array(run.text.utf16)
            var style = run.style
            if !textDeclarations.isEmpty {
                ComputedStylePropertyApplier.applyClientDeclarations(textDeclarations, to: &style, parent: run.style,
                                                                     config: config)
            }
            for part in parts(of: overlap, hidden: hidden, units: units, unitsStart: run.sourceRange.location) {
                let offset = part.range.location - run.sourceRange.location
                let text = String(decoding: units[offset..<(offset + part.range.length)], as: UTF16.self)
                var cut = InlineRun(text: text, style: style, sourceRange: part.range, nodeID: run.nodeID,
                                    linkTarget: run.linkTarget, isHardBreak: run.isHardBreak)
                if part.hidden {
                    cut.zeroWidthLead = .hidden
                } else if part.range.location == run.sourceRange.location {
                    cut.zeroWidthLead = run.zeroWidthLead
                }
                // A piece starts a line of its own, where a collapsible space has no width
                // (CSS Text 3 §4.1.2); it stays in the source text, as one that collapses
                // across an element's edge does.
                if result.isEmpty, !part.hidden, text.first == " ", collapsesSpaces(style) {
                    cut.zeroWidthLead = .collapsedSpace
                }
                result.append(cut)
            }
        }
        return result
    }

    /// `range` cut so that each hidden UTF-16 unit is a part of its own. A character outside
    /// the Basic Multilingual Plane is two units and stays shown.
    private static func parts(of range: NSRange, hidden: [NSRange], units: [UInt16],
                              unitsStart: Int) -> [(range: NSRange, hidden: Bool)] {
        var result: [(range: NSRange, hidden: Bool)] = []
        var shownStart = range.location
        for location in range.location..<NSMaxRange(range) {
            let unit = units[location - unitsStart]
            guard !UTF16.isLeadSurrogate(unit), !UTF16.isTrailSurrogate(unit),
                  hidden.contains(where: { NSLocationInRange(location, $0) }) else { continue }
            if location > shownStart {
                result.append((NSRange(location: shownStart, length: location - shownStart), false))
            }
            result.append((NSRange(location: location, length: 1), true))
            shownStart = location + 1
        }
        if NSMaxRange(range) > shownStart {
            result.append((NSRange(location: shownStart, length: NSMaxRange(range) - shownStart), false))
        }
        return result
    }

    /// Whether a piece's edge, or a hidden range's inside the paragraph, falls inside a
    /// character as the reader sees it: a surrogate pair, a letter and its combining marks,
    /// an emoji sequence.
    @inline(never)
    private static func cutsACluster(_ answer: BrowserParagraphSegmentation, in paragraph: NSRange,
                                     of text: NSString) -> Bool {
        let hidden = answer.hiddenRanges.map { NSIntersectionRange($0, paragraph) }.filter { $0.length > 0 }
        let edges = answer.pieces.flatMap { [$0.sourceRange.location, NSMaxRange($0.sourceRange)] }
            + hidden.flatMap { [$0.location, NSMaxRange($0)] }
        return edges.contains { edge in
            edge > paragraph.location && edge < NSMaxRange(paragraph)
                && text.rangeOfComposedCharacterSequence(at: edge).location != edge
        }
    }

    private static func collapsesSpaces(_ style: ComputedStyle) -> Bool {
        switch style.whiteSpace {
        case .normal, .nowrap, .preLine: return true
        case .pre, .preWrap: return false
        }
    }
}
