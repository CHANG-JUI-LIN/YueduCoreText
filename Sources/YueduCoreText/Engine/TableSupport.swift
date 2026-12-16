import Foundation

/// Admission boundary for the table subset (CSS 2.1 §17, separated borders
/// and collapsed borders). Anything BoxTreeBuilder/TableLayout cannot honor
/// exactly keeps the chapter on the webview path. The validator mirrors the
/// structure buildTable consumes: table → (captions | column groups | columns |
/// row groups | rows) → cells, horizontal only, no nesting, no rowspan, no
/// foster-parented text.
enum TableSupport {

    /// Raw `display` values that compute into the layout.
    static let supportedDisplayValues: Set<String> = [
        "table", "table-row-group", "table-header-group",
        "table-footer-group", "table-row", "table-cell",
        "table-caption", "table-column", "table-column-group",
        // Laid out as an inline-block when it holds no table structure of its
        // own (`ComputedStyle.isInlineTable`); `validate` rejects the rest.
        "inline-table",
    ]

    static func validate(root: ComputedStyleNode, writingMode: ReaderWritingMode) -> [UnsupportedFeature] {
        var rejected = false
        walk(root, insideTable: false, writingMode: writingMode, rejected: &rejected)
        return rejected ? [.table] : []
    }

    private static func walk(
        _ node: ComputedStyleNode,
        insideTable: Bool,
        writingMode: ReaderWritingMode,
        rejected: inout Bool
    ) {
        guard !rejected else { return }
        let display = node.style.display

        if node.style.isInlineTable {
            // An inline-table around plain content is one anonymous cell: a
            // shrink-to-fit box on the line, which is what an inline-block is.
            // One with rows or cells of its own needs an inline table layout.
            let holdsStructure = node.children.contains {
                if case .element(let child) = $0 { return child.style.display.isTableInternal || child.style.display == .table }
                return false
            }
            guard !holdsStructure else {
                rejected = true
                return
            }
        }
        if display == .table {
            guard !insideTable, writingMode == .horizontal else {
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
            // rowspan spans rows; colspan: 0 spans to the table's end. Neither
            // is in the subset. Unparseable values compute to 1 in HTML.
            if let span = integerAttribute("rowspan", of: node), span > 1 {
                rejected = true
                return
            }
            if let span = integerAttribute("colspan", of: node), span < 1 {
                rejected = true
                return
            }
        }

        let entersTable = display == .table
        for child in node.children {
            guard case .element(let element) = child else { continue }
            walk(element, insideTable: insideTable || entersTable, writingMode: writingMode, rejected: &rejected)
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

    private static func integerAttribute(_ name: String, of node: ComputedStyleNode) -> Int? {
        guard let raw = node.semanticElement?.attribute(name) else { return nil }
        return Int(raw.trimmingCharacters(in: .whitespaces))
    }
}
