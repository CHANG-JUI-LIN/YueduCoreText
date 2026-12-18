import Testing
import UIKit
@testable import YueduCoreText

/// A gaiji picture in a ruby's base: Japanese books draw characters no font has as small
/// pictures and set a reading over them (the app's fixtures S037 and S037a). The picture is
/// drawn on the base's line at its own used size, the reading over it, and it keeps its one
/// character of the source text, as every picture does.
struct RubyPictureTests {
    private static let gaiji: UIImage = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { context in
        UIColor.black.setFill()
        context.fill(CGRect(x: 8, y: 8, width: 48, height: 48))
    }

    private static let css = "p { margin: 0; } img.gaiji { width: 1em; height: 1em; }"

    private func tree(_ body: String, writingMode: ReaderWritingMode = .horizontal) throws -> ComputedStyleNode {
        var metrics = LayoutMetrics()
        return try LegacyCSSFrontend().buildStyleTree(
            html: "<html><body>\(body)</body></html>",
            cssTexts: [],
            config: BrowserLayoutConfig(writingMode: writingMode),
            metrics: &metrics
        ).rootNode
    }

    private func layout(_ body: String, vertical: Bool = false) async throws -> (pages: [PageFragments], doc: BrowserLayoutDocument) {
        try await BrowserLayoutTestSupport.webKitReference(
            body, css: Self.css, vertical: vertical, lang: "ja",
            imageLoader: { $0 == "gaiji.png" ? Self.gaiji : nil })
    }

    @Test func aPictureInARubysBaseIsAccepted() throws {
        for body in [
            "<p><ruby><img class='gaiji' src='gaiji.png'/><rt>かん</rt></ruby></p>",
            "<p><ruby>漢<img class='gaiji' src='gaiji.png'/><rt>かんじ</rt></ruby></p>",
            "<p><ruby><span><img class='gaiji' src='gaiji.png'/></span><rt>かん</rt></ruby></p>",
        ] {
            #expect(HorizontalRubySupport.validate(try tree(body)).isSupported, "\(body)")
            #expect(VerticalTextSupport.accepts(try tree(body, writingMode: .verticalRTL)), "\(body)")
        }
    }

    @Test func aPictureInAReadingIsRejected() throws {
        for body in [
            "<p><ruby>漢<rt><img class='gaiji' src='gaiji.png'/></rt></ruby></p>",
            "<p><ruby><img style='float:left' src='gaiji.png'/><rt>かん</rt></ruby></p>",
            "<p><ruby><svg width='10' height='10'><rect width='10' height='10'/></svg><rt>かん</rt></ruby></p>",
        ] {
            #expect(!HorizontalRubySupport.validate(try tree(body)).isSupported, "\(body)")
            #expect(!VerticalTextSupport.accepts(try tree(body, writingMode: .verticalRTL)), "\(body)")
        }
    }

    @Test func aGaijiBaseIsDrawnAsAPictureUnderItsReading() async throws {
        let result = try await layout("<p>前<ruby><img class='gaiji' src='gaiji.png'/><rt>かん</rt></ruby>後</p>")
        let source = result.doc.lastSourceText as NSString
        let picture = try #require(BrowserLayoutTestSupport.allImageFragments(result.pages).first)
        #expect(picture.source == "gaiji.png")
        // 1em of 17px, its bottom on the line's baseline.
        #expect(abs(picture.rect.rawValue.width - 17) < 0.01)
        #expect(abs(picture.rect.rawValue.height - 17) < 0.01)
        #expect(source.substring(with: picture.sourceRange) == "\u{FFFC}")
        let before = try #require(BrowserLayoutTestSupport.fragment("前", in: result))
        let after = try #require(BrowserLayoutTestSupport.fragment("後", in: result))
        #expect(abs(picture.rect.rawValue.maxY - before.baselineY) < 0.5)
        #expect(picture.rect.rawValue.minX >= before.rect.rawValue.maxX - 0.5)
        #expect(after.rect.rawValue.minX >= picture.rect.rawValue.maxX - 0.5)
        // The reading over it, centred on it.
        let reading = try #require(BrowserLayoutTestSupport.allTextFragments(result.pages).first {
            $0.renderedTextOverride == "かん" || ($0.sourceRange == picture.sourceRange && $0.rect.rawValue.maxY <= picture.rect.rawValue.minY + 0.5)
        })
        #expect(reading.rect.rawValue.maxY <= picture.rect.rawValue.minY + 0.5)
        #expect(abs(reading.rect.rawValue.midX - picture.rect.rawValue.midX) < 1)
        // No text fragment draws the picture's character.
        #expect(!BrowserLayoutTestSupport.allTextFragments(result.pages).contains {
            $0.sourceRange == picture.sourceRange && $0.rect.rawValue.minY >= picture.rect.rawValue.minY - 0.5
                && $0.renderedTextOverride == nil
        })
    }

    @Test func textAndAGaijiShareOneBase() async throws {
        let result = try await layout("<p><ruby>漢<img class='gaiji' src='gaiji.png'/><rt>かんじ</rt></ruby></p>")
        let picture = try #require(BrowserLayoutTestSupport.allImageFragments(result.pages).first)
        let han = try #require(BrowserLayoutTestSupport.fragment("漢", in: result))
        #expect(abs(picture.rect.rawValue.minX - han.rect.rawValue.maxX) < 0.5)
        #expect(abs(picture.rect.rawValue.maxY - han.baselineY) < 0.5)
    }

    @Test func aGaijiStandsUprightInAVerticalBase() async throws {
        let result = try await layout("<p>前<ruby><img class='gaiji' src='gaiji.png'/><rt>かん</rt></ruby>後</p>", vertical: true)
        let picture = try #require(BrowserLayoutTestSupport.allImageFragments(result.pages).first)
        #expect(picture.writingMode == .verticalRTL)
        #expect(abs(picture.documentRect.rawValue.width - 17) < 0.01)
        #expect(abs(picture.documentRect.rawValue.height - 17) < 0.01)
    }

    @Test func aGaijiThatDoesNotLoadKeepsItsCharacter() async throws {
        let result = try await BrowserLayoutTestSupport.webKitReference(
            "<p>前<ruby><img class='gaiji' src='missing.png'/><rt>かん</rt></ruby>後</p>",
            css: Self.css, lang: "ja", imageLoader: { _ in nil })
        let source = result.doc.lastSourceText as NSString
        #expect(source.range(of: "前\u{FFFC}後").location != NSNotFound)
        #expect(BrowserLayoutTestSupport.allImageFragments(result.pages).isEmpty)
        #expect(BrowserLayoutTestSupport.fragment("後", in: result) != nil)
    }
}
