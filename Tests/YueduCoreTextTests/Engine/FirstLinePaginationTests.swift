import Testing
import UIKit
@testable import YueduCoreText

/// No break falls between a box's content edge and its first line (CSS Fragmentation §4.1):
/// a box whose first line does not fit under its top goes to the next page whole, its border
/// and padding with it, as WebKit moves it. A bordered or padded box used to leave its top on
/// the page, a strip of background with nothing in it, and a 對話氣泡 its name alone.
@Suite("A box's top and its first line on one page")
@MainActor
struct FirstLinePaginationTests {
    private static let page = CGSize(width: 300, height: 200)

    private func layout(_ body: String) async throws -> [PageFragments] {
        let config = BrowserLayoutConfig(
            renderWidth: Self.page.width, renderHeight: Self.page.height, rootFontSize: 17,
            fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
        let doc = HTMLLayoutDocument(
            input: .currentCompatibility(html: "<html><body>\(body)</body></html>",
                                         cssTexts: ["body { margin: 0; } p { margin: 0; }"]),
            configuration: config, imageLoader: { _ in nil })
        let session = try doc.makePageSession()
        try await session.finish()
        return session.completedPages
    }

    /// The boxes the chapter paints on a page, without the page background.
    private func boxes(on page: PageFragments) -> [FillFragment] {
        var result: [FillFragment] = []
        func walk(_ fragments: [Fragment]) {
            for fragment in fragments {
                switch fragment {
                case .fill(let fill) where !fill.isBackgroundPaint: result.append(fill)
                case .group(let children): walk(children)
                default: break
                }
            }
        }
        walk(page.fragments)
        return result
    }

    private func box(_ top: CGFloat, padding: CGFloat) -> String {
        "<div style=\"height: \(top)px\"></div>"
            + "<p style=\"padding-top: \(padding)px; background-color: #CCCCCC\">第一行</p>"
    }

    @Test("a box whose first line does not fit under its top goes to the next page whole")
    func boxMovesWithItsFirstLine() async throws {
        let pages = try await layout(box(160, padding: 30))
        try #require(pages.count == 2)
        #expect(boxes(on: pages[0]).isEmpty)
        let fill = try #require(boxes(on: pages[1]).first)
        let line = try #require(BrowserLayoutTestSupport.allTextFragments([pages[1]]).first)
        #expect(abs(fill.rect.minY) < 0.5)
        #expect(fill.fragmentPosition == .single)
        #expect(line.rect.rawValue.minY >= fill.rect.minY + 30 - 0.5)
    }

    @Test("a box whose first line fits under its top stays")
    func boxThatFitsStays() async throws {
        let pages = try await layout(box(100, padding: 30))
        #expect(pages.count == 1)
        let fill = try #require(boxes(on: pages[0]).first)
        #expect(abs(fill.rect.minY - 100) < 0.5)
    }

    @Test("a box whose top and first line fit no page breaks at its first line as before")
    func tallTopStillBreaks() async throws {
        let pages = try await layout(box(20, padding: 190))
        try #require(pages.count == 2)
        let first = try #require(boxes(on: pages[0]).first)
        #expect(abs(first.rect.minY - 20) < 0.5)
        #expect(first.fragmentPosition == .first)
        #expect(BrowserLayoutTestSupport.allTextFragments([pages[0]]).isEmpty)
        #expect(!BrowserLayoutTestSupport.allTextFragments([pages[1]]).isEmpty)
    }
}
