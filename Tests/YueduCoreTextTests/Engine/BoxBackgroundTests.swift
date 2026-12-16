import Testing
import UIKit
@testable import YueduCoreText

/// An element's own `background-image` is painted with its box: over its
/// background colour, under its border, positioned in its padding box and
/// clipped to its border box (CSS Backgrounds 3 §3). Only the page's (html/body)
/// used to be drawn; every other element's image was dropped.
@MainActor
struct BoxBackgroundTests {

    private static let loader: @Sendable (String) -> UIImage? = { source in
        source == "a.png" ? BrowserLayoutTestSupport.makeImage(size: CGSize(width: 40, height: 20), color: .red) : nil
    }

    /// The fills of `pages` that carry a background image, as the display list draws them.
    private static func paintedBackgrounds(_ pages: [PageFragments]) -> [DisplayFillItem] {
        pages.flatMap { page in
            DisplayListBuilder.build(for: page).items.compactMap { item -> DisplayFillItem? in
                guard case .fill(let fill) = item, fill.backgroundImage != nil else { return nil }
                return fill
            }
        }
    }

    @Test func blockImageIsPlacedInThePaddingBoxAndClippedToTheBorderBox() async throws {
        let layout = try await BrowserLayoutTestSupport.layout(
            #"<html><body><div class="b">text</div></body></html>"#,
            cssTexts: ["body { margin: 0 } .b { background: #eee url(a.png) no-repeat right bottom; border: 5px solid black; padding: 10px }"],
            imageLoader: Self.loader)
        let fill = try #require(Self.paintedBackgrounds(layout.pages).first)
        let tiling = try #require(fill.backgroundTiling)
        let box = fill.rect.rawValue
        #expect(tiling.clip == box)
        #expect(!tiling.repeatsX && !tiling.repeatsY)
        #expect(tiling.tile.size == CGSize(width: 40, height: 20))
        // `right bottom` puts the image's far corner on the padding box's, inside the border.
        #expect(abs(tiling.tile.maxX - (box.maxX - 5)) < 0.01)
        #expect(abs(tiling.tile.maxY - (box.maxY - 5)) < 0.01)
        #expect(fill.color != .clear)
        #expect(fill.hasVisibleBorder)
    }

    @Test func boxWithOnlyAnImageGetsAFill() async throws {
        let layout = try await BrowserLayoutTestSupport.layout(
            #"<html><body><p>before</p><hr class="t"/><p>after</p></body></html>"#,
            cssTexts: ["hr.t { background: url(a.png) no-repeat center; height: 1em; border: none; margin: 0.5em 0 }"],
            imageLoader: Self.loader)
        let fill = try #require(Self.paintedBackgrounds(layout.pages).first)
        let tiling = try #require(fill.backgroundTiling)
        #expect(fill.color == .clear)
        #expect(abs(tiling.tile.midX - fill.rect.rawValue.midX) < 0.01)
        #expect(abs(tiling.tile.midY - fill.rect.rawValue.midY) < 0.01)
    }

    @Test func percentagesAndRepeatsFollowTheBox() async throws {
        let layout = try await BrowserLayoutTestSupport.layout(
            #"<html><body><div class="b">text</div></body></html>"#,
            cssTexts: ["body { margin: 0 } .b { background-image: url(a.png); background-repeat: repeat-x; background-size: 25% auto; height: 100px }"],
            imageLoader: Self.loader)
        let fill = try #require(Self.paintedBackgrounds(layout.pages).first)
        let tiling = try #require(fill.backgroundTiling)
        #expect(abs(tiling.tile.width - fill.rect.rawValue.width / 4) < 0.01)
        #expect(tiling.repeatsX && !tiling.repeatsY)
        #expect(tiling.tiles().count == 4)
    }

    @Test func inlineElementPaintsItsImage() async throws {
        let layout = try await BrowserLayoutTestSupport.layout(
            #"<html><body><p>a <span class="m">marked</span> b</p></body></html>"#,
            cssTexts: [".m { background: url(a.png) }"], imageLoader: Self.loader)
        #expect(!Self.paintedBackgrounds(layout.pages).isEmpty)
    }

    @Test func missingImageDrawsTheColourAlone() async throws {
        let layout = try await BrowserLayoutTestSupport.layout(
            #"<html><body><div class="b">text</div></body></html>"#,
            cssTexts: [".b { background: #eee url(missing.png) }"], imageLoader: Self.loader)
        #expect(Self.paintedBackgrounds(layout.pages).isEmpty)
        let fills = layout.pages.flatMap { DisplayListBuilder.build(for: $0).items }.compactMap { item -> DisplayFillItem? in
            if case .fill(let fill) = item, fill.color != .clear { return fill }
            return nil
        }
        #expect(!fills.isEmpty)
    }

    @Test func pageBackgroundStaysThePagesOwn() async throws {
        let layout = try await BrowserLayoutTestSupport.layout(
            #"<html><body><p>text</p></body></html>"#,
            cssTexts: ["body { background: url(a.png) }"], imageLoader: Self.loader)
        #expect(Self.paintedBackgrounds(layout.pages).isEmpty)
        #expect(BrowserLayoutTestSupport.allImageFragments(layout.pages).contains { $0.isBackgroundPaint })
    }

    @Test func scrollDocumentPaintsTheImage() throws {
        let config = BrowserLayoutConfig(renderWidth: 320, renderHeight: 600, rootFontSize: 17)
        let input = HTMLLayoutDocument(input: .currentCompatibility(
                                           html: #"<html><body><div class="b">text</div></body></html>"#,
                                           cssTexts: [".b { background: url(a.png) no-repeat; padding: 20px }"]),
                                       configuration: config, imageLoader: Self.loader)
        let document = try input.prepareContinuous(validateCapabilities: false).makeDocument()
        let painted = document.displayList.items.contains { item in
            if case .fill(let fill) = item { return fill.backgroundImage != nil && fill.backgroundTiling != nil }
            return false
        }
        #expect(painted)
    }

    @Test func evaluationListsTheSourcesOfDisplayedElements() throws {
        let html = #"<html><body style="background: url(page.png)"><p class="a">x</p><p class="h">y</p><p class="a">z</p></body></html>"#
        let css = ".a { background: url(a.png) } .h { display: none; background: url(hidden.png) }"
        let config = BrowserLayoutConfig(renderWidth: 320, renderHeight: 600, rootFontSize: 17)
        let evaluation = try BrowserChapterDocument(input: .currentCompatibility(html: html, cssTexts: [css]))
            .evaluate(configuration: config)
        #expect(evaluation.backgroundImageSources == ["page.png", "a.png"])
    }
}
