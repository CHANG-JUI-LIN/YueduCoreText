import Foundation

/// Admission boundary for the table subset (CSS 2.1 §17, separated borders
/// and collapsed borders). Anything BoxTreeBuilder/TableLayout cannot honor
/// exactly keeps the chapter on the webview path. The validator mirrors the
/// structure buildTable consumes: table → (captions | column groups | columns |
/// row groups | rows) → cells, in either writing mode, at most `maximumTableNesting`
/// tables deep, no foster-parented text.
enum TableSupport {

    /// Raw `display` values that compute into the layout.
    static let supportedDisplayValues: Set<String> = [
        "table", "table-row-group", "table-header-group",
        "table-footer-group", "table-row", "table-cell",
        "table-caption", "table-column", "table-column-group",
        // A table on the line when it holds rows or cells of its own
        // (`laysOutAsInlineTable`), else an inline-block around its content.
        "inline-table",
    ]

    static func validate(root: ComputedStyleNode) -> [UnsupportedFeature] {
        // The root is built as a block whatever its display (`BoxTreeBuilder.buildBlock`):
        // as a table it would lay out none of its rows.
        if takesTableRole(root) { return [.table] }
        var rejected = false
        walk(root, insideTable: false, tablesAround: 0, rejected: &rejected)
        return rejected ? [.table] : []
    }

    /// The most tables, one in another's cell or caption, the layout takes:
    /// each level stands on the last with two `BlockLayout.layOut` frames and
    /// a `TableLayout.layOut` frame, 55 KB in an unoptimized build (Xcode 27),
    /// on threads with a 512 KB stack (`NestingStackTests`). A cell aligned in
    /// its row is laid out again, its tables with it, so this also bounds how
    /// many times the innermost table is laid out.
    static let maximumTableNesting = 2

    /// `root` with every table past `maximumTableNesting`, or over the grid budget, laid out as
    /// blocks: the table, its row groups, rows, cells and captions stack in source order, its
    /// columns show nothing. A table in one of those cells counts the tables around it as
    /// before. Every character stays and stays in order; the layout stays within its stack and
    /// its time. A root of a table role is a block, as the box tree builds it, its content
    /// wrapped as a block's (`ComputedStyleTreeBuilder.buildTree`). Admission reports such a
    /// chapter (`UnsupportedFeature.table`).
    static func flatteningTablesPastLimits(_ root: ComputedStyleNode) -> ComputedStyleNode {
        var root = root
        if takesTableRole(root) {
            var style = root.style
            style.display = .block
            style.isInlineTable = false
            root = ComputedStyleNode(tag: root.tag, semanticElement: root.semanticElement, style: style,
                                     children: root.children, nodeID: root.nodeID, linkTarget: root.linkTarget,
                                     anchorID: root.anchorID, listItemOrdinal: root.listItemOrdinal)
        }
        guard exceedsLayoutLimits(root) else { return root }
        return flattening(root, tablesAround: 0, inFlattened: false)
    }

    @inline(never)
    private static func flattening(_ node: ComputedStyleNode, tablesAround: Int, inFlattened: Bool) -> ComputedStyleNode {
        let isTable = node.style.display == .table || laysOutAsInlineTable(node)
        var style = node.style
        var around = tablesAround
        var flattensChildren = false
        if isTable, tablesAround >= maximumTableNesting || !withinGridBudget(node) {
            style.display = .block
            style.isInlineTable = false
            flattensChildren = true
        } else if inFlattened {
            switch style.display {
            case .tableRowGroup, .tableHeaderGroup, .tableFooterGroup, .tableRow:
                style.display = .block
                flattensChildren = true
            case .tableCell, .tableCaption:
                style.display = .block
            case .tableColumn, .tableColumnGroup:
                style.display = .none
            default:
                break
            }
        } else if isTable {
            around += 1
        }
        let children = node.children.map { child -> StyleTreeChild in
            guard case .element(let element) = child else { return child }
            return .element(flattening(element, tablesAround: around, inFlattened: flattensChildren))
        }
        return ComputedStyleNode(tag: node.tag, semanticElement: node.semanticElement, style: style,
                                 children: children, nodeID: node.nodeID, linkTarget: node.linkTarget,
                                 anchorID: node.anchorID, listItemOrdinal: node.listItemOrdinal)
    }

    /// Whether a tree holds a table past `maximumTableNesting` or over the grid
    /// budget: the limits that keep layout within its stack and its time. Layout
    /// sets such a table as blocks (`flatteningTablesPastLimits`), in either writing mode.
    static func exceedsLayoutLimits(_ root: ComputedStyleNode) -> Bool {
        func exceeds(_ node: ComputedStyleNode, tablesAround: Int) -> Bool {
            let isTable = node.style.display == .table || laysOutAsInlineTable(node)
            if isTable, tablesAround >= maximumTableNesting || !withinGridBudget(node) { return true }
            return node.children.contains { child in
                guard case .element(let element) = child else { return false }
                return exceeds(element, tablesAround: tablesAround + (isTable ? 1 : 0))
            }
        }
        return exceeds(root, tablesAround: 0)
    }

    /// Elements the box tree builds as pictures or embeds, never as a table part: given
    /// a table role, one would lose its picture and the U+FFFC it holds in the text.
    private static let pictureTags: Set<String> = [
        "img", "svg", "video", "audio", "iframe", "embed", "object", "canvas", "math",
    ]

    /// Whether `display` makes the node a table or a part of one.
    private static func takesTableRole(_ node: ComputedStyleNode) -> Bool {
        switch node.style.display {
        case .table, .tableRowGroup, .tableHeaderGroup, .tableFooterGroup, .tableRow, .tableCell,
             .tableCaption, .tableColumn, .tableColumnGroup:
            return true
        default:
            return laysOutAsInlineTable(node)
        }
    }

    private static func walk(
        _ node: ComputedStyleNode,
        insideTable: Bool,
        tablesAround: Int,
        rejected: inout Bool
    ) {
        guard !rejected else { return }
        if pictureTags.contains(node.tag), takesTableRole(node) {
            rejected = true
            return
        }
        let display = node.style.display

        // An inline-table around plain content is one anonymous cell: a
        // shrink-to-fit box on the line, which is what an inline-block is. One
        // with rows or cells of its own is a table on the line.
        let isTable = display == .table || laysOutAsInlineTable(node)
        if isTable {
            guard !insideTable, tablesAround < maximumTableNesting,
                  withinGridBudget(node) else {
                rejected = true
                return
            }
            for child in node.children {
                if !acceptable(child, roles: [.tableRowGroup, .tableHeaderGroup, .tableFooterGroup, .tableRow,
                                              .tableCaption, .tableColumnGroup, .tableColumn]) {
                    rejected = true
                    return
                }
            }
        } else if display == .tableRow {
            guard insideTable else {
                rejected = true
                return
            }
            for child in node.children where !acceptable(child, roles: [.tableCell]) {
                rejected = true
                return
            }
        } else if display == .tableRowGroup || display == .tableHeaderGroup || display == .tableFooterGroup {
            guard insideTable else {
                rejected = true
                return
            }
            for child in node.children where !acceptable(child, roles: [.tableRow]) {
                rejected = true
                return
            }
        } else if display == .tableCaption || display == .tableColumn || display == .tableColumnGroup {
            // Only a table's own child takes these roles; anywhere else CSS
            // wraps it in an anonymous table, which the box tree does not build.
            guard insideTable else {
                rejected = true
                return
            }
            // Columns are no boxes: what they hold is never rendered.
            if display != .tableCaption { return }
        } else if display == .tableCell {
            guard insideTable else {
                rejected = true
                return
            }
            // colspan="0", as any value that does not parse to one or more, is 1 in HTML
            // (§4.9.11), as the box tree takes it (`BoxTreeBuilder.tableColspan`).
        }

        // What a cell or a caption holds is flow content again: a table in it
        // is a table of its own, laid out in the cell's width; a row or a cell
        // there would need a table around it.
        let holdsFlow = display == .tableCell || display == .tableCaption
        let inside = holdsFlow ? false : insideTable || isTable
        for child in node.children {
            guard case .element(let element) = child else { continue }
            walk(element, insideTable: inside, tablesAround: tablesAround + (isTable ? 1 : 0),
                 rejected: &rejected)
        }
    }

    /// A table-structure child is either whitespace or an element playing one
    /// of the expected roles. Anything else would be foster-parented by a
    /// browser — text lifted out of the table — which the box tree never does.
    private static func acceptable(_ child: StyleTreeChild, roles: Set<CSSDisplay>) -> Bool {
        switch child {
        case .text(let raw):
            return InlineLayout.collapseText(raw, mode: .normal).allSatisfy { $0 == " " || $0 == "\t" }
        case .element(let element):
            // An element that is not displayed makes no box at all.
            return element.style.display == .none || roles.contains(element.style.display)
        }
    }

    /// The most row slots a table's cells may cover together, each cell as many
    /// as the rows it spans: what the layout keeps per row of cells
    /// (`CollapsedTableBorders`) grows with it. A table of ten thousand rows
    /// and three columns covers thirty thousand.
    static let maximumCoveredRowSlots = 1_000_000
    /// The most columns a table may have: the layout keeps a width and a kind
    /// per column. colspan="1000" on a hundred cells of one row makes this many.
    static let maximumColumns = 100_000

    /// Whether the table's grid is within the budget the layout is sized for.
    /// Counted as `BoxTreeBuilder.assignTableGrid` places the cells: a span is
    /// cut at its row group's end, colspan is 1 to 1000 and rowspan 1 to 65534.
    private static func withinGridBudget(_ table: ComputedStyleNode) -> Bool {
        func elements(_ node: ComputedStyleNode) -> [ComputedStyleNode] {
            node.children.compactMap { if case .element(let element) = $0, element.style.display != .none { return element }; return nil }
        }
        var sections: [[ComputedStyleNode]] = [], bare: [ComputedStyleNode] = []
        for child in elements(table) {
            switch child.style.display {
            case .tableRow: bare.append(child)
            case .tableRowGroup, .tableHeaderGroup, .tableFooterGroup:
                if !bare.isEmpty { sections.append(bare); bare = [] }
                sections.append(elements(child).filter { $0.style.display == .tableRow })
            default: continue
            }
        }
        if !bare.isEmpty { sections.append(bare) }
        var slots = 0
        for rows in sections {
            // The columns a row reaches: its own cells, beside the cells above it
            // that span down into it.
            var reaching: [(across: Int, through: Int)] = []
            for (index, row) in rows.enumerated() {
                reaching.removeAll { $0.through < index }
                var columns = reaching.reduce(0) { $0 + $1.across }
                for cell in elements(row) where cell.style.display == .tableCell {
                    let across = min(max(1, integerAttribute("colspan", of: cell) ?? 1), 1000)
                    let down = min(max(1, integerAttribute("rowspan", of: cell) ?? 1), 65534, rows.count - index)
                    columns += across
                    slots += down
                    if down > 1 { reaching.append((across, index + down - 1)) }
                }
                guard columns <= maximumColumns, slots <= maximumCoveredRowSlots else { return false }
            }
        }
        return true
    }

    /// An `inline-table` holding rows, row groups or columns of its own (cells
    /// standing alone in it get their row from the style tree): laid out as a
    /// table, placed on the line as one box.
    static func laysOutAsInlineTable(_ node: ComputedStyleNode) -> Bool {
        node.style.isInlineTable && node.children.contains {
            guard case .element(let child) = $0 else { return false }
            switch child.style.display {
            case .tableRow, .tableRowGroup, .tableHeaderGroup, .tableFooterGroup, .tableColumn, .tableColumnGroup,
                 .tableCaption, .tableCell: return true
            default: return false
            }
        }
    }

    private static func integerAttribute(_ name: String, of node: ComputedStyleNode) -> Int? {
        guard let raw = node.semanticElement?.attribute(name) else { return nil }
        return Int(raw.trimmingCharacters(in: .whitespaces))
    }
}
