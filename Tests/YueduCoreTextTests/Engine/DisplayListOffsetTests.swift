import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import YueduCoreText

/// `DisplayItem.offsetBy(dx:dy:)` / `DisplayList.offsetBy(dx:dy:)`: a host that
/// composes spreads from single-column pages moves a page's items without losing
/// decorations, emphasis marks, 縦中横 columns, background images, tiling or
/// paint transforms.
@MainActor
struct DisplayListOffsetTests {
    private static func horizontalPage() async throws -> (list: DisplayList, source: String) {
        let html = """
            <html lang="zh-Hant"><body>\
            <p id="t"><span class="u">underlined</span> and <span class="em">emphasised</span> text</p>\
            <div class="box"><span class="rot">boxed</span></div>\
            <p><img src="pic.png" style="width:40px;height:20px;object-fit:contain"/></p>\
            </body></html>
            """
        let css = [
            """
            body { margin: 0; font-size: 18px; line-height: 1.5 }
            .u { text-decoration: underline }
            .em { text-emphasis: filled dot; -webkit-text-emphasis: filled dot }
            .box { margin: 6px 0; padding: 4px; border: 2px solid #333; background-color: #eef; background-image: url(bg.png); background-repeat: repeat; background-size: 8px 8px }
            .rot { display: inline-block; transform: rotate(4deg) }
            """
        ]
        var config = BrowserLayoutConfig(renderWidth: 240, renderHeight: 360, rootFontSize: 18)
        config.contentInsets = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        let picture = BrowserLayoutTestSupport.makeImage(size: CGSize(width: 80, height: 20), color: .systemRed)
        let tile = BrowserLayoutTestSupport.makeImage(size: CGSize(width: 8, height: 8), color: .systemBlue)
        let loader: (String) -> UIImage? = { source in
            switch source {
            case "pic.png": return picture
            case "bg.png": return tile
            default: return nil
            }
        }
        let document = HTMLLayoutDocument(
            input: .currentCompatibility(html: html, cssTexts: css),
            configuration: config,
            imageLoader: loader
        )
        #expect(document.capabilities().supported)
        let session = try document.makePageSession()
        try await session.finish()
        let page = try #require(session.completedPages.first)
        return (DisplayListBuilder.build(for: page, sourceText: session.sourceText), session.sourceText)
    }

    @Test func offsetKeepsEveryInternalField() async throws {
        let (list, source) = try await Self.horizontalPage()
        let dx: CGFloat = 200
        let dy: CGFloat = 30
        let moved = list.offsetBy(dx: dx, dy: dy)
        #expect(moved.items.count == list.items.count)

        var sawUnderline = false
        var sawEmphasis = false
        var sawTransform = false
        var sawBackgroundImage = false
        var sawImageTiling = false

        for (original, shifted) in zip(list.items, moved.items) {
            switch (original, shifted) {
            case (.text(let a), .text(let b)):
                #expect(b.rect.rawValue == a.rect.rawValue.offsetBy(dx: dx, dy: dy))
                #expect(b.baselineY == a.baselineY + dy)
                #expect(b.ctLine === a.ctLine)
                #expect(b.sourceRange == a.sourceRange)
                #expect(b.textDecorations.count == a.textDecorations.count)
                for (da, db) in zip(a.textDecorations, b.textDecorations) {
                    #expect(db.line == da.line && db.color == da.color && db.style == da.style)
                    #expect(db.position == da.position && db.thickness == da.thickness)
                }
                #expect(b.textEmphasis?.mark == a.textEmphasis?.mark)
                #expect(b.textEmphasis?.font == a.textEmphasis?.font)
                #expect(b.textEmphasis?.color == a.textEmphasis?.color)
                #expect(b.textEmphasis?.offset == a.textEmphasis?.offset)
                #expect(b.textEmphasis?.cell == a.textEmphasis?.cell)
                #expect(b.isListCounter == a.isListCounter)
                #expect(b.isAddedContent == a.isAddedContent)
                #expect(b.paintTransform == a.paintTransform?.offsetBy(dx: dx, dy: dy))
                if !a.textDecorations.isEmpty { sawUnderline = true }
                if a.textEmphasis != nil { sawEmphasis = true }
                if a.paintTransform != nil { sawTransform = true }
            case (.fill(let a), .fill(let b)):
                #expect(b.rect.rawValue == a.rect.rawValue.offsetBy(dx: dx, dy: dy))
                #expect(b.followsTextColor == a.followsTextColor)
                #expect(b.borderTop == a.borderTop && b.borderRight == a.borderRight)
                #expect(b.backgroundImage === a.backgroundImage)
                #expect(b.backgroundTiling == a.backgroundTiling?.offsetBy(dx: dx, dy: dy))
                #expect(b.hostDecoration == a.hostDecoration)
                #expect(b.paintTransform == a.paintTransform?.offsetBy(dx: dx, dy: dy))
                if a.backgroundImage != nil, a.backgroundTiling != nil { sawBackgroundImage = true }
            case (.image(let a), .image(let b)):
                #expect(b.rect.rawValue == a.rect.rawValue.offsetBy(dx: dx, dy: dy))
                #expect(b.image === a.image)
                #expect(b.tiling == a.tiling?.offsetBy(dx: dx, dy: dy))
                #expect(b.paintTransform == a.paintTransform?.offsetBy(dx: dx, dy: dy))
                if a.tiling != nil { sawImageTiling = true }
            default:
                Issue.record("offsetBy changed the item kind")
            }
        }
        #expect(sawUnderline)
        #expect(sawEmphasis)
        #expect(sawTransform)
        #expect(sawBackgroundImage)
        #expect(sawImageTiling)

        let range = (source as NSString).range(of: "underlined")
        let expectedRects = list.selectionRects(for: range).map { $0.offsetBy(dx: dx, dy: dy) }
        #expect(moved.selectionRects(for: range) == expectedRects)
    }

    @Test func offsetDrawsLikeATranslatedContext() async throws {
        let (list, _) = try await Self.horizontalPage()
        let dx: CGFloat = 200
        let dy: CGFloat = 30
        let size = CGSize(width: 480, height: 420)

        func render(_ body: (CGContext) -> Void) throws -> Data {
            let context = try #require(CGContext(
                data: nil, width: Int(size.width), height: Int(size.height),
                bitsPerComponent: 8, bytesPerRow: Int(size.width) * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.setFillColor(UIColor.white.cgColor)
            context.fill(CGRect(origin: .zero, size: size))
            body(context)
            let image = try #require(context.makeImage())
            return try #require(image.dataProvider?.data) as Data
        }

        let translated = try render { context in
            context.saveGState()
            context.translateBy(x: dx, y: dy)
            list.draw(in: context)
            context.restoreGState()
        }
        let offset = try render { context in
            list.offsetBy(dx: dx, dy: dy).draw(in: context)
        }
        #expect(offset == translated)
    }

    @Test func verticalOffsetShiftsBaselineAlongXAndKeepsCombinedColumn() async throws {
        let html = "<html lang='ja'><body><p>第<span class='tcy'>12</span>回</p></body></html>"
        let css = ["html { writing-mode: vertical-rl }", "p { margin: 0; font-size: 20px } .tcy { text-combine-upright: all }"]
        var config = BrowserLayoutConfig(renderWidth: 200, renderHeight: 300, rootFontSize: 20)
        config.writingMode = .verticalRTL
        let document = HTMLLayoutDocument(input: .currentCompatibility(html: html, cssTexts: css), configuration: config)
        #expect(document.capabilities().supported)
        let session = try document.makePageSession()
        try await session.finish()
        let page = try #require(session.completedPages.first)
        let list = DisplayListBuilder.build(for: page, sourceText: session.sourceText)
        let dx: CGFloat = -40
        let dy: CGFloat = 15
        let moved = list.offsetBy(dx: dx, dy: dy)

        var sawVertical = false
        var sawCombined = false
        for (original, shifted) in zip(list.items, moved.items) {
            guard case .text(let a) = original, case .text(let b) = shifted else { continue }
            // Vertical runs carry the column's x in `baselineY`; a 縦中横 cell is
            // drawn horizontally (`writingMode == .horizontal`) with its glyphs' y.
            #expect(b.baselineY == a.baselineY + (a.writingMode == .horizontal ? dy : dx))
            #expect(b.combinedUpright?.rect == a.combinedUpright?.rect.offsetBy(dx: dx, dy: dy))
            if a.writingMode == .verticalRTL { sawVertical = true }
            if a.isCombinedUpright {
                sawCombined = true
                #expect(b.isCombinedUpright)
            }
        }
        #expect(sawVertical)
        #expect(sawCombined)
        let cellRange = (session.sourceText as NSString).range(of: "12")
        #expect(moved.selectionRects(for: cellRange) == list.selectionRects(for: cellRange).map { $0.offsetBy(dx: dx, dy: dy) })
    }
}
