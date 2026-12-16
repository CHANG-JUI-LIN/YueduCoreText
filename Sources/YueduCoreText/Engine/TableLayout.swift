import CoreGraphics
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

/// What sized a table column (`TableLayout.distribute`).
enum TableColumnKind: Equatable {
    /// Its cells' content.
    case auto
    /// A length `width` on a cell or a column element.
    case fixed
    /// A percentage `width` (0…1), of the table's width less its border
    /// spacing (WebKit `AutoTableLayout`).
    case percent(CGFloat)
}

/// A column's column element and the group around it (CSS 2.1 §17.3). They
/// take no room and draw no text; their widths size the column and their
/// backgrounds paint under its cells.
struct TableColumnStyle {
    var column: ComputedStyle?
    var group: ComputedStyle?

    /// The column element's `width`, else its group's.
    var width: CSSLength? {
        for style in [column, group] {
            guard let style else { continue }
            if case .auto = style.width { continue }
            return style.width
        }
        return nil
    }
}

/// Automatic table layout for the separated-borders model (CSS 2.1 §17.5).
///
/// Column max-content widths are measured by BoxTreeBuilder (it owns the font
/// resolver); this stage distributes the table's final content width into the
/// columns, lays each cell out as an ordinary block container at its column
/// width, sizes rows to their tallest cell, and aligns cell content with the
/// row's `vertical-align` chain (cell → row → row group, defaulting to the
/// row's UA `middle`).
///
/// Rows and cells are ordinary block children, so pagination splits between
/// them through the normal PageWalker flow.
enum TableLayout {

    @discardableResult
    static func layOut(
        table box: BlockBox,
        containerWidth: CGFloat,
        rootFontSize: CGFloat,
        sourceText: String = "",
        fontResolver: (([String], Int, Bool, CGFloat) -> PlatformFont?)? = nil,
        cjkTypographyStyle: CJKTypographyStyle? = nil,
        fragmentHeight: CGFloat? = nil,
        viewportHeight: CGFloat? = nil,
        viewportWidth: CGFloat? = nil,
        viewport: BrowserViewportLayoutState? = nil
    ) -> CGFloat {
        if box.isTableWrapper {
            return layOutWrapper(
                box, containerWidth: containerWidth, rootFontSize: rootFontSize, sourceText: sourceText,
                fontResolver: fontResolver, cjkTypographyStyle: cjkTypographyStyle, fragmentHeight: fragmentHeight,
                viewportHeight: viewportHeight, viewportWidth: viewportWidth, viewport: viewport)
        }
        let sides = BlockLayout.resolveSides(
            box, containerWidth: containerWidth, rootFontSize: rootFontSize, writingMode: .horizontal
        )
        box.margins = sides.margins
        box.padding = sides.padding
        box.borders = sides.borders
        box.contentSize.width = sides.contentWidth
        box.frame = ParentLocalRect(rawValue: CGRect(x: 0, y: 0, width: sides.borderBoxWidth, height: 0))

        let rows = flattenedRows(of: box)
        let bases = box.tableColumnMaxContent ?? []
        guard !rows.isEmpty, !bases.isEmpty else {
            box.contentSize.height = 0
            box.frame = ParentLocalRect(
                rawValue: CGRect(
                    x: 0, y: 0, width: sides.borderBoxWidth,
                    height: box.borders.vertical + box.padding.vertical
                ))
            return 0
        }

        let spacing = borderSpacing(of: box.style, rootFontSize: rootFontSize)
        let columns = distribute(
            bases: bases, kinds: box.tableColumnKinds,
            spacingH: spacing.horizontal, contentWidth: box.contentSize.width
        )

        var cursorY = spacing.vertical
        for group in box.children {
            let isBareRow = group.style.display == .tableRow
            let groupRows = isBareRow ? [group] : group.children
            var localY: CGFloat = 0
            for row in groupRows {
                var cells: [(box: BlockBox, x: CGFloat, width: CGFloat, contentHeight: CGFloat)] = []
                var x = spacing.horizontal
                var columnCursor = 0
                for cell in row.children {
                    let span = min(max(cell.tableColspan, 1), columns.count - columnCursor)
                    let width =
                        (columnCursor..<(columnCursor + span)).reduce(0) { $0 + columns[$1] }
                        + spacing.horizontal * CGFloat(span - 1)
                    // A cell is as wide as its columns. Its own `width` has sized
                    // the column (BoxTreeBuilder measured it); applied again
                    // inside the column, `width: 25%` would be a quarter of
                    // the column.
                    cell.style.width = .auto
                    let contentHeight = BlockLayout.layOut(
                        root: cell,
                        containerWidth: width,
                        rootFontSize: rootFontSize,
                        writingMode: .horizontal,
                        floatContext: nil,
                        sourceText: sourceText,
                        fontResolver: fontResolver,
                        cjkTypographyStyle: cjkTypographyStyle,
                        fragmentHeight: fragmentHeight,
                        viewportHeight: viewportHeight, viewportWidth: viewportWidth, viewport: viewport
                    )
                    cell.tableUnderlays = underlays(at: columnCursor, of: box)
                        + (isBareRow ? [] : group.tablePartBackground) + row.tablePartBackground
                    cells.append((cell, x, width, contentHeight))
                    x += width + spacing.horizontal
                    columnCursor += span
                }

                // Cell and row heights are minima (CSS 2.1 §17.5.3).
                var rowHeight =
                    CSSLengthResolver.resolve(
                        row.style.height, emBase: row.style.fontSize, remBase: rootFontSize, percentBase: 0,
                        viewportHeight: viewportHeight, viewportWidth: viewportWidth
                    ) ?? 0
                for cell in cells {
                    let specified =
                        CSSLengthResolver.resolve(
                            cell.box.style.height, emBase: cell.box.style.fontSize, remBase: rootFontSize,
                            percentBase: 0, viewportHeight: viewportHeight, viewportWidth: viewportWidth
                        ) ?? 0
                    rowHeight = max(
                        rowHeight,
                        cell.box.borders.vertical + cell.box.padding.vertical + cell.contentHeight,
                        cell.box.borders.vertical + cell.box.padding.vertical + specified
                    )
                }

                for cell in cells {
                    let area = max(0, rowHeight - cell.box.borders.vertical - cell.box.padding.vertical)
                    let slack = area - cell.contentHeight
                    let shift: CGFloat
                    switch alignment(of: cell.box, row: row) {
                    case .middle: shift = max(0, slack / 2)
                    case .bottom: shift = max(0, slack)
                    default: shift = 0
                    }
                    if shift > 0.001 {
                        cell.box.style.paddingTop = .px(cell.box.padding.top + shift)
                        BlockLayout.layOut(
                            root: cell.box,
                            containerWidth: cell.width,
                            rootFontSize: rootFontSize,
                            writingMode: .horizontal,
                            floatContext: nil,
                            sourceText: sourceText,
                            fontResolver: fontResolver,
                            cjkTypographyStyle: cjkTypographyStyle,
                            fragmentHeight: fragmentHeight,
                            viewportHeight: viewportHeight, viewportWidth: viewportWidth, viewport: viewport
                        )
                    }
                    cell.box.contentSize.height = area
                    cell.box.logicalInlineOrigin = cell.x
                    cell.box.logicalBlockOrigin = 0
                    cell.box.frame = ParentLocalRect(
                        rawValue: CGRect(
                            x: cell.x, y: 0, width: cell.width, height: rowHeight
                        ))
                }
                // Row frames are relative to their GROUP's content box; a bare
                // row's group IS the table's content box.
                let rowY = isBareRow ? cursorY : localY
                row.contentSize = CGSize(width: box.contentSize.width, height: rowHeight)
                row.logicalInlineOrigin = 0
                row.logicalBlockOrigin = rowY
                row.frame = ParentLocalRect(
                    rawValue: CGRect(
                        x: 0, y: rowY, width: box.contentSize.width, height: rowHeight
                    ))
                localY += rowHeight + spacing.vertical
            }

            // Group frames span their rows so a styled group background paints
            // over the whole band. Bare rows carry their own background.
            let groupHeight = max(0, localY - spacing.vertical)
            if !isBareRow {
                group.contentSize = CGSize(width: box.contentSize.width, height: groupHeight)
                group.logicalInlineOrigin = 0
                group.logicalBlockOrigin = cursorY
                group.frame = ParentLocalRect(
                    rawValue: CGRect(
                        x: 0, y: cursorY, width: box.contentSize.width, height: groupHeight
                    ))
            }
            cursorY += groupHeight + spacing.vertical
        }

        box.contentSize.height = max(0, cursorY)
        if let used = CSSLengthResolver.resolve(
            box.style.height, emBase: box.style.fontSize, remBase: rootFontSize, percentBase: 0,
            viewportHeight: viewportHeight, viewportWidth: viewportWidth
        ) {
            box.contentSize.height = max(box.contentSize.height, used)
        }
        box.frame = ParentLocalRect(
            rawValue: CGRect(
                x: 0, y: 0, width: sides.borderBoxWidth,
                height: box.borders.vertical + box.padding.vertical + box.contentSize.height
            ))
        return box.contentSize.height
    }

    /// Rows in paint order: header groups, body groups and bare rows, footer
    /// groups (build-time order is already reordered per CSS 2.1 §17.2.1).
    private static func flattenedRows(of table: BlockBox) -> [BlockBox] {
        var rows: [BlockBox] = []
        for group in table.children {
            if group.style.display == .tableRow {
                rows.append(group)
            } else {
                rows.append(contentsOf: group.children)
            }
        }
        return rows
    }

    /// Grows or shrinks the measured columns into the table's final content
    /// width. A column a `width` sized keeps it while the others take up the
    /// difference, proportionally to their bases. Room left over goes as WebKit
    /// gives it (`AutoTableLayout::layout`): to the columns sized by their
    /// content, else to the ones sized by a length, else to the percentages.
    /// When the sized ones alone do not fit, all of them scale.
    static func distribute(bases: [CGFloat], kinds: [TableColumnKind], spacingH: CGFloat, contentWidth: CGFloat) -> [CGFloat] {
        let available = contentWidth - spacingH * CGFloat(bases.count + 1)
        func kind(_ index: Int) -> TableColumnKind { kinds.indices.contains(index) ? kinds[index] : .auto }
        // A percentage is of the width the table has now.
        let bases = bases.indices.map { index -> CGFloat in
            if case .percent(let fraction) = kind(index) { return max(0, fraction * available) }
            return bases[index]
        }
        let baseSum = bases.reduce(0, +)
        let slack = available - baseSum
        guard abs(slack) > 0.001, baseSum > 0 else { return bases }
        func isPercent(_ index: Int) -> Bool {
            if case .percent = kind(index) { return true }
            return false
        }
        func scaled(_ takers: [Int], into room: CGFloat) -> [CGFloat] {
            let takerSum = takers.reduce(0) { $0 + bases[$1] }
            let scale = room / takerSum
            return bases.indices.map { takers.contains($0) ? bases[$0] * scale : bases[$0] }
        }
        if slack > 0 {
            let order: [(Int) -> Bool] = [{ kind($0) == .auto }, { kind($0) == .fixed }, isPercent]
            for taking in order {
                let takers = bases.indices.filter { taking($0) && bases[$0] > 0 }
                let takerSum = takers.reduce(0) { $0 + bases[$1] }
                if takerSum > 0 { return scaled(takers, into: takerSum + slack) }
            }
        } else {
            let autos = bases.indices.filter { kind($0) == .auto }
            let autoSum = autos.reduce(0) { $0 + bases[$1] }
            let sizedSum = baseSum - autoSum
            if autoSum > 0, autos.count < bases.count, sizedSum < available {
                return scaled(autos, into: available - sizedSum)
            }
        }
        return bases.map { max(0, $0 + slack * $0 / baseSum) }
    }

    /// How wide the columns want to be, spacing aside (WebKit
    /// `AutoTableLayout::computeIntrinsicLogicalWidths`): their content, and wide
    /// enough that a percentage column holding its content is that share of the
    /// table, and that the other columns fit in what the percentages leave.
    static func preferredWidth(bases: [CGFloat], kinds: [TableColumnKind]) -> CGFloat {
        let sum = bases.reduce(0, +)
        var widestPercent: CGFloat = 0, others: CGFloat = 0, remaining: CGFloat = 1
        var hasPercent = false
        let epsilon: CGFloat = 1e-6
        for (index, base) in bases.enumerated() {
            if kinds.indices.contains(index), case .percent(let fraction) = kinds[index] {
                hasPercent = true
                let share = min(max(fraction, 0), remaining)
                widestPercent = max(widestPercent, base / max(share, epsilon))
                remaining -= share
            } else {
                others += base
            }
        }
        guard hasPercent else { return sum }
        // Columns left no room (the percentages reach 100%) make the table as wide
        // as it may be: its container caps it.
        let forOthers = others > 0 ? others / max(remaining, epsilon) : 0
        return max(sum, widestPercent, forOthers)
    }

    /// What paints under a cell in its first column: the column's group, then
    /// the column, where they have a background.
    private static func underlays(at column: Int, of table: BlockBox) -> [ComputedStyle] {
        guard table.tableColumnStyles.indices.contains(column) else { return [] }
        let styles = table.tableColumnStyles[column]
        return [styles.group, styles.column].compactMap { style in
            guard let style, style.backgroundColor != nil || style.backgroundImage != nil else { return nil }
            return style
        }
    }

    /// A table with captions (`BoxTreeBuilder.tableWrapper`): the table box
    /// and the captions stacked in the wrapper, each as wide as it. The
    /// wrapper establishes a block formatting context, so its children's
    /// margins stay inside it and collapse only with each other.
    @inline(never)
    private static func layOutWrapper(
        _ wrapper: BlockBox,
        containerWidth: CGFloat,
        rootFontSize: CGFloat,
        sourceText: String,
        fontResolver: (([String], Int, Bool, CGFloat) -> PlatformFont?)?,
        cjkTypographyStyle: CJKTypographyStyle?,
        fragmentHeight: CGFloat?,
        viewportHeight: CGFloat?,
        viewportWidth: CGFloat?,
        viewport: BrowserViewportLayoutState?
    ) -> CGFloat {
        let sides = BlockLayout.resolveSides(
            wrapper, containerWidth: containerWidth, rootFontSize: rootFontSize, writingMode: .horizontal
        )
        wrapper.margins = sides.margins
        wrapper.padding = sides.padding
        wrapper.borders = sides.borders
        wrapper.contentSize.width = sides.contentWidth
        let width = sides.contentWidth
        var cursor: CGFloat = 0
        var previousMarginBottom: CGFloat?
        for child in wrapper.children {
            let contentHeight: CGFloat
            if child.styleIsTable {
                contentHeight = layOut(
                    table: child, containerWidth: width, rootFontSize: rootFontSize, sourceText: sourceText,
                    fontResolver: fontResolver, cjkTypographyStyle: cjkTypographyStyle,
                    fragmentHeight: fragmentHeight, viewportHeight: viewportHeight,
                    viewportWidth: viewportWidth, viewport: viewport)
            } else {
                contentHeight = BlockLayout.layOut(
                    root: child, containerWidth: width, rootFontSize: rootFontSize, writingMode: .horizontal,
                    floatContext: nil, sourceText: sourceText, fontResolver: fontResolver,
                    cjkTypographyStyle: cjkTypographyStyle, fragmentHeight: fragmentHeight,
                    viewportHeight: viewportHeight, viewportWidth: viewportWidth, viewport: viewport)
            }
            let top = previousMarginBottom.map { Margins.collapse($0, child.margins.top) - $0 } ?? child.margins.top
            cursor += top
            let height = child.borders.vertical + child.padding.vertical + contentHeight
            child.logicalInlineOrigin = child.margins.left
            child.logicalBlockOrigin = cursor
            child.frame = ParentLocalRect(rawValue: CGRect(
                x: child.margins.left, y: cursor, width: child.borderBoxWidth, height: height))
            cursor += height + child.margins.bottom
            previousMarginBottom = child.margins.bottom
        }
        wrapper.contentSize.height = cursor
        wrapper.frame = ParentLocalRect(rawValue: CGRect(x: 0, y: 0, width: sides.borderBoxWidth, height: cursor))
        return cursor
    }

    /// `vertical-align` is not inherited, so the UA chain (rows middle, cells
    /// `inherit`) is resolved structurally: the cell's own top/middle/bottom,
    /// else the row's, else middle. An authored `baseline` on a cell therefore
    /// renders as middle — first-baseline row alignment is outside the subset.
    /// `super`/`sub` act as `baseline` on a cell (CSS 2.1 §17.5.3).
    private static func alignment(of cell: BlockBox, row: BlockBox) -> CSSVerticalAlign {
        for align in [cell.style.verticalAlign, row.style.verticalAlign] {
            switch align {
            case .top, .middle, .bottom: return align
            case .baseline, .sup, .sub: continue
            }
        }
        return .middle
    }

    /// Resolved border-spacing; em resolves against the table's own font size.
    /// Percentages are invalid for this property and compute to zero here.
    static func borderSpacing(
        of style: ComputedStyle,
        rootFontSize: CGFloat
    ) -> (horizontal: CGFloat, vertical: CGFloat) {
        func resolve(_ length: CSSLength?) -> CGFloat {
            guard let length else { return 0 }
            return CSSLengthResolver.resolve(
                length, emBase: style.fontSize, remBase: rootFontSize, percentBase: 0
            ).map { max(0, $0) } ?? 0
        }
        return (resolve(style.borderSpacingHorizontal), resolve(style.borderSpacingVertical))
    }
}
