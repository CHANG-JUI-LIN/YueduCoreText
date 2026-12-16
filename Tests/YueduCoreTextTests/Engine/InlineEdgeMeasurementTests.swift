import Testing
import UIKit
@testable import YueduCoreText

/// A shrink-to-fit box measures an inline box's padding and border as the room they take
/// on the line. It measured the edges' placeholder characters as text instead, so a
/// float holding a padded label came out narrower or wider than its line.
@Suite("Inline box edges in intrinsic widths")
@MainActor
struct InlineEdgeMeasurementTests {
    private func floatWidth(_ span: String) async throws -> CGFloat {
        let result = try await BrowserLayoutTestSupport.layout(
            "<div style='float: left; background-color: #00f'>\(span)</div><p>after</p>",
            cssTexts: ["body, p { margin: 0; font-size: 20px; line-height: 30px; }"])
        var widths: [CGFloat] = []
        func walk(_ fragments: [Fragment]) {
            for fragment in fragments {
                switch fragment {
                case .fill(let fill) where !fill.isBackgroundPaint: widths.append(fill.rect.rawValue.width)
                case .group(let children): walk(children)
                default: break
                }
            }
        }
        result.pages.forEach { walk($0.fragments) }
        return try #require(widths.max())
    }

    @Test("a float is as wide as its line with the padding and border")
    func shrinkToFitCountsPaddingAndBorder() async throws {
        let plain = try await floatWidth("<span>abc</span>")
        let padded = try await floatWidth("<span style='padding: 0 12px'>abc</span>")
        let bordered = try await floatWidth("<span style='border-left: 5px solid red; padding-right: 3px'>abc</span>")
        #expect(abs(padded - plain - 24) < 0.5)
        #expect(abs(bordered - plain - 8) < 0.5)
    }
}
