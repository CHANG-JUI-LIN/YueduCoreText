import Testing
import UIKit
@testable import YueduCoreText

/// 繁簡轉換 (`BrowserLayoutConfig.textConversion`): the chapter is laid out, searched and
/// read aloud as converted, and every offset into it means what it meant before.
@Suite("Converting a chapter's text")
@MainActor
struct TextConversionTests {
    private struct Laid {
        let pages: [PageFragments]
        let sourceText: String
        let diagnostics: [CSSFrontendDiagnostic]
    }

    private func layout(_ body: String, conversion: ((String) -> String)?) async throws -> Laid {
        var config = BrowserLayoutConfig(
            renderWidth: 300, renderHeight: 400, rootFontSize: 17,
            fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
        config.textConversion = conversion
        var diagnostics: [CSSFrontendDiagnostic] = []
        config.onDiagnostic = { diagnostics.append($0) }
        let doc = HTMLLayoutDocument(
            input: .currentCompatibility(html: "<html><body>\(body)</body></html>", cssTexts: []),
            configuration: config, imageLoader: { _ in nil })
        let session = try doc.makePageSession()
        try await session.finish()
        return Laid(pages: session.completedPages, sourceText: session.sourceText, diagnostics: diagnostics)
    }

    @Test("the text is converted as one string, across inline elements, and keeps its offsets")
    func convertsAcrossInlineElements() async throws {
        // Converts a word only whole, as a converter reading context does (复制 → 複製,
        // where 制 alone stays 制).
        let convert: (String) -> String = { $0.replacingOccurrences(of: "复制", with: "複製") }
        let body = "<p>先<b>复</b>制，再<i>粘贴</i>。</p><p>制度</p>"
        let original = try await layout(body, conversion: nil)
        let converted = try await layout(body, conversion: convert)
        #expect(converted.sourceText == original.sourceText.replacingOccurrences(of: "复制", with: "複製"))
        #expect((converted.sourceText as NSString).length == (original.sourceText as NSString).length)
        let shown = BrowserLayoutTestSupport.visibleText(converted.pages, sourceText: converted.sourceText)
        #expect(shown.contains("複製"))
        #expect(shown.contains("制度"))
        let rendered = BrowserLayoutTestSupport.allTextFragments(converted.pages)
        let originalRendered = BrowserLayoutTestSupport.allTextFragments(original.pages)
        #expect(rendered.map(\.sourceRange) == originalRendered.map(\.sourceRange))
    }

    @Test("a conversion that changes the text's length leaves the chapter as written")
    func lengthChangeLeavesTheTextAsWritten() async throws {
        let body = "<p>门<b>口</b></p>"
        let laid = try await layout(body, conversion: { $0 + "！" })
        #expect(laid.sourceText == "门口")
        #expect(laid.diagnostics.contains { $0.message.hasPrefix("textConversion returned") })
    }
}
