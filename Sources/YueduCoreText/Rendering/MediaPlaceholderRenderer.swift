#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

public enum MediaPlaceholderRenderer {
    public static func videoImage(maxWidth: CGFloat, intrinsicSize: CGSize?) -> PlatformImage {
        let aspect: CGFloat = {
            if let size = intrinsicSize, size.width > 0, size.height > 0 {
                // Clamp to a sane range so a malformed size can't make a sliver or a tower.
                return min(max(size.height / size.width, 0.4), 1.4)
            }
            return 9.0 / 16.0
        }()
        let cap = min(maxWidth, 640)
        let width = max(200, min(cap, intrinsicSize?.width ?? cap))
        let height = max(120, width * aspect)

        return PlatformGraphics.image(size: CGSize(width: width, height: height), opaque: false) {
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            PlatformColor(red: 0.11, green: 0.12, blue: 0.14, alpha: 1).setFill()
            PlatformBezierPath(roundedRect: bounds, cornerRadius: 10).fill()

            // Play button: a light disc with a dark triangle, optically nudged right.
            let diameter = min(width, height) * 0.30
            let disc = CGRect(
                x: (width - diameter) / 2,
                y: (height - diameter) / 2,
                width: diameter,
                height: diameter
            )
            PlatformColor.white.withAlphaComponent(0.92).setFill()
            PlatformBezierPath(ovalIn: disc).fill()

            let t = diameter * 0.42
            let cx = disc.midX + t * 0.12
            let cy = disc.midY
            let triangle = PlatformBezierPath()
            triangle.move(to: CGPoint(x: cx - t * 0.5, y: cy - t * 0.6))
            triangle.addLine(to: CGPoint(x: cx - t * 0.5, y: cy + t * 0.6))
            triangle.addLine(to: CGPoint(x: cx + t * 0.64, y: cy))
            triangle.close()
            PlatformColor(white: 0.1, alpha: 1).setFill()
            triangle.fill()
        }
    }
    /// A replaced box's size when it gives none (300 by 150, as WebKit's frames and canvases).
    public static let frameSize = CGSize(width: 300, height: 150)

    /// The largest `width` or `height` a placeholder takes from a book, in points.
    static let maxDimension: CGFloat = 20_000
    /// The most pixels a placeholder is drawn with: past it, it is drawn coarser at the
    /// same size in points, however large a size the book asks for.
    static let maxPixels: CGFloat = 4_000_000

    /// The scale to draw a placeholder of `size` points at: the screen's (nil), unless
    /// that makes more than `maxPixels` pixels.
    static func drawingScale(for size: CGSize) -> CGFloat? {
        let area = max(1, size.width) * max(1, size.height)
        guard area * 9 > maxPixels else { return nil }
        return (maxPixels / area).squareRoot()
    }

    /// A box with nothing in it: a canvas, an embed, an object that loads nothing. One
    /// pixel a point is enough for nothing, and fewer past `maxPixels`.
    public static func emptyImage(size: CGSize) -> PlatformImage {
        let box = CGSize(width: min(maxDimension, max(1, size.width)), height: min(maxDimension, max(1, size.height)))
        let area = box.width * box.height
        return PlatformGraphics.image(size: box, scale: area > maxPixels ? (maxPixels / area).squareRoot() : 1,
                                      opaque: false) {}
    }

    /// An `audio` with controls: WebKit's 250 by 31 control bar, with a play button
    /// and the title.
    public static func audioImage(title: String?) -> PlatformImage {
        let width: CGFloat = 250
        let height: CGFloat = 31
        return PlatformGraphics.image(size: CGSize(width: width, height: height), opaque: false) {
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            PlatformColor(white: 0.93, alpha: 1).setFill()
            PlatformBezierPath(roundedRect: bounds, cornerRadius: height / 2).fill()
            let diameter = height - 10
            let disc = CGRect(x: 5, y: 5, width: diameter, height: diameter)
            PlatformColor(white: 0.15, alpha: 1).setFill()
            PlatformBezierPath(ovalIn: disc).fill()
            playTriangle(in: disc, color: .white)
            let textLeft = disc.maxX + 10
            let room = CGRect(x: textLeft, y: 0, width: max(0, width - textLeft - 14), height: height)
            let label = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if label.isEmpty {
                PlatformColor(white: 0.55, alpha: 1).setFill()
                PlatformBezierPath(roundedRect: CGRect(x: room.minX, y: height / 2 - 1.5, width: room.width, height: 3),
                                   cornerRadius: 1.5).fill()
            } else {
                draw(label, in: CGRect(x: room.minX, y: (height - 16) / 2, width: room.width, height: 16),
                     size: 12, color: PlatformColor(white: 0.15, alpha: 1))
            }
        }
    }

    /// A frame's web page before the reader starts it: a dark card with a play
    /// button, the title and the address's host, so a player can be told from an
    /// advert before it loads.
    public static func webPageImage(size: CGSize, title: String?, address: String) -> PlatformImage {
        let width = min(maxDimension, max(80, size.width))
        let height = min(maxDimension, max(60, size.height))
        let canvas = CGSize(width: width, height: height)
        return PlatformGraphics.image(size: canvas, scale: drawingScale(for: canvas), opaque: false) {
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            PlatformColor(red: 0.11, green: 0.12, blue: 0.14, alpha: 1).setFill()
            PlatformBezierPath(roundedRect: bounds, cornerRadius: 10).fill()
            let diameter = min(width, height) * 0.28
            let disc = CGRect(x: (width - diameter) / 2, y: (height - diameter) / 2 - 8, width: diameter, height: diameter)
            PlatformColor.white.withAlphaComponent(0.92).setFill()
            PlatformBezierPath(ovalIn: disc).fill()
            playTriangle(in: disc, color: PlatformColor(white: 0.1, alpha: 1))
            let host = address.lowercased().hasPrefix("data:") ? "" : (URL(string: address)?.host ?? "")
            let label = [title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", host]
                .filter { !$0.isEmpty }.joined(separator: " · ")
            if !label.isEmpty {
                draw(label, in: CGRect(x: 12, y: disc.maxY + 8, width: width - 24, height: 18), size: 13,
                     color: PlatformColor.white.withAlphaComponent(0.85), centred: true)
            }
        }
    }

    /// `inner` inside a frame's border box. An inline picture paints no border of
    /// its own, so a frame's (html.css: 2px inset) is part of its picture: each side
    /// a trapezoid meeting its neighbours on the diagonal, inset and outset shaded
    /// as the painter shades them (`BorderEdge.paintedBevel`).
    static func framed(_ inner: PlatformImage?, content: CGSize, top: BorderEdge, right: BorderEdge,
                       bottom: BorderEdge, left: BorderEdge) -> PlatformImage {
        // Each side, and the whole, within `maxDimension`: a book's CSS can give a border
        // any width, and the bitmap must stay within `maxPixels`.
        func bounded(_ value: CGFloat) -> CGFloat { value.isFinite ? min(max(0, value), maxDimension) : 0 }
        let (t, r, b, l) = (bounded(top.width), bounded(right.width), bounded(bottom.width), bounded(left.width))
        let size = CGSize(width: max(1, bounded(content.width + l + r)), height: max(1, bounded(content.height + t + b)))
        return PlatformGraphics.image(size: size, scale: drawingScale(for: size), opaque: false) {
            inner?.draw(in: CGRect(x: l, y: t, width: content.width, height: content.height))
            let (w, h) = (size.width, size.height)
            let sides: [(BorderEdge, Bool, [CGPoint])] = [
                (top, true, [CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: w - r, y: t), CGPoint(x: l, y: t)]),
                (left, true, [CGPoint(x: 0, y: 0), CGPoint(x: l, y: t), CGPoint(x: l, y: h - b), CGPoint(x: 0, y: h)]),
                (bottom, false, [CGPoint(x: 0, y: h), CGPoint(x: l, y: h - b), CGPoint(x: w - r, y: h - b), CGPoint(x: w, y: h)]),
                (right, false, [CGPoint(x: w, y: 0), CGPoint(x: w, y: h), CGPoint(x: w - r, y: h - b), CGPoint(x: w - r, y: t)]),
            ]
            for (edge, topOrLeft, points) in sides where edge.width > 0 && edge.style != .none {
                let path = PlatformBezierPath()
                path.move(to: points[0])
                points.dropFirst().forEach { path.addLine(to: $0) }
                path.close()
                edge.paintedBevel(topOrLeft: topOrLeft).color.setFill()
                path.fill()
            }
        }
    }

    private static func playTriangle(in disc: CGRect, color: PlatformColor) {
        let t = disc.width * 0.42
        let cx = disc.midX + t * 0.12
        let cy = disc.midY
        let triangle = PlatformBezierPath()
        triangle.move(to: CGPoint(x: cx - t * 0.5, y: cy - t * 0.6))
        triangle.addLine(to: CGPoint(x: cx - t * 0.5, y: cy + t * 0.6))
        triangle.addLine(to: CGPoint(x: cx + t * 0.64, y: cy))
        triangle.close()
        color.setFill()
        triangle.fill()
    }

    private static func draw(_ text: String, in rect: CGRect, size: CGFloat, color: PlatformColor, centred: Bool = false) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = centred ? .center : .natural
        NSAttributedString(string: text, attributes: [
            .font: PlatformFont.systemFont(ofSize: size), .foregroundColor: color, .paragraphStyle: paragraph,
        ]).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
    }
}
