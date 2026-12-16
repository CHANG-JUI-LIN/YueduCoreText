import Testing
import UIKit
@testable import YueduCoreText

/// A margin adjoining an unforced page break is discarded (CSS Fragmentation §4.2),
/// whichever box it belongs to: the next box's block-start margin, or the previous
/// box's block-end margin that collapsed with it. Only the first was discarded, so a
/// page after a break began with the gap the previous box left under itself.
@Suite("Margins adjoining a page break")
@MainActor
struct BreakMarginTests {
    private static let page = CGSize(width: 300, height: 200)

    private func pages(_ body: String, css: String) async throws -> [PageFragments] {
        let image = BrowserLayoutTestSupport.makeImage(size: CGSize(width: 20, height: 10), color: .gray)
        let config = BrowserLayoutConfig(
            renderWidth: Self.page.width, renderHeight: Self.page.height, rootFontSize: 17,
            fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
        let doc = HTMLLayoutDocument(
            input: .currentCompatibility(html: "<html><body>\(body)</body></html>",
                                         cssTexts: ["body { margin: 0; } " + css]),
            configuration: config, imageLoader: { _ in image })
        let session = try doc.makePageSession()
        try await session.finish()
        return session.completedPages
    }

    /// The top of the highest thing a page draws: its text and its boxes.
    private func inkTop(_ page: PageFragments) -> CGFloat? {
        var tops: [CGFloat] = BrowserLayoutTestSupport.allTextFragments([page]).map(\.rect.minY)
        func walk(_ fragments: [Fragment]) {
            for fragment in fragments {
                switch fragment {
                case .fill(let fill) where !fill.isBackgroundPaint: tops.append(fill.rect.minY)
                case .group(let children): walk(children)
                default: break
                }
            }
        }
        walk(page.fragments)
        return tops.min()
    }

    private func expectEveryLaterPageStartsAtTop(_ pages: [PageFragments],
                                                 sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(pages.count > 2, sourceLocation: sourceLocation)
        for (index, page) in pages.enumerated().dropFirst() {
            let top = inkTop(page)
            #expect(top.map { $0 < 1 } ?? false, "page \(index) starts \(top.map { "\($0)" } ?? "empty")pt down",
                    sourceLocation: sourceLocation)
        }
    }

    @Test("a paragraph's block-end margin does not carry onto the next page")
    func blockEndMarginIsDiscarded() async throws {
        // Each box is 170pt and its margin 40pt on a 200pt page: every margin crosses
        // a break, 10pt of it onto the next page, then 20pt, and so on.
        let paragraph = "<p>每一段只有下邊距。</p>"
        expectEveryLaterPageStartsAtTop(try await pages(String(repeating: paragraph, count: 12),
                                                        css: "p { margin: 0 0 40px; height: 170px; }"))
    }

    @Test("a box drawn with nothing keeps its height after the break")
    func emptyBoxBetweenKeepsItsHeight() async throws {
        // The first box ends at 150pt, its margin at 190pt; the spacer runs to 220pt, so
        // 20pt of it is on the second page and the next paragraph starts below that.
        // The margin is above the spacer and is not the break's to discard there.
        let pages = try await pages("""
            <p style='height: 150px'>第一段。</p><div style='height: 30px'></div><p>第二段。</p>
            """, css: "p { margin: 0 0 40px; } div { margin: 0; }")
        #expect(pages.count == 2)
        let second = try #require(BrowserLayoutTestSupport.allTextFragments(Array(pages.dropFirst())).first)
        #expect(abs(second.rect.minY - 20) < 0.5, "the paragraph starts \(second.rect.minY)pt down")
    }

    /// yesteryear: `hr.transition` paints only a centred image; once it painted, the
    /// page after it began with its 0.5em block-end margin.
    @Test("a rule painted with an image does not push the next page down")
    func paintedRuleMarginIsDiscarded() async throws {
        let section = "<p>一段文字，接著一條只畫背景圖的分隔線。</p><hr class='transition'/>"
        expectEveryLaterPageStartsAtTop(try await pages(String(repeating: section, count: 20), css: """
            p { margin: 0; }
            hr.transition { background: url('dots.png') no-repeat center; height: 1em; border: none; margin: 0.5em 0; }
            """))
    }
}
