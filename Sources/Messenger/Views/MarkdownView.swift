import AppKit
import SwiftUI

/// Block-level Markdown for agent messages: tables (GitHub style), fenced code blocks and
/// headings; everything else is inline Markdown (bold, italics, links, code) with line breaks kept.
enum MarkdownBlock: Equatable, Sendable {
    enum Alignment: Equatable, Sendable { case leading, center, trailing }
    case text(String)
    case heading(String)
    case code(String)
    case table(header: [String], alignments: [Alignment], rows: [[String]])
}

enum MarkdownParser {
    nonisolated static func parse(_ text: String) -> [MarkdownBlock] {
        let lines = text.components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        func flush() {
            let joined = paragraph.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !joined.trimmingCharacters(in: .whitespaces).isEmpty { blocks.append(.text(joined)) }
            paragraph = []
        }
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // ``` fenced code ```
            if trimmed.hasPrefix("```") {
                flush()
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(lines[i]); i += 1
                }
                blocks.append(.code(code.joined(separator: "\n")))
                i += 1
                continue
            }

            // | table | with a | --- | separator row
            if trimmed.contains("|"), i + 1 < lines.count, isSeparator(lines[i + 1]) {
                let header = cells(trimmed)
                let alignments = cells(lines[i + 1]).map(alignment)
                if header.count >= 2 {
                    flush()
                    var rows: [[String]] = []
                    i += 2
                    while i < lines.count {
                        let row = lines[i].trimmingCharacters(in: .whitespaces)
                        guard row.contains("|"), !row.isEmpty else { break }
                        var r = cells(row)
                        if r.count < header.count { r += Array(repeating: "", count: header.count - r.count) }
                        rows.append(Array(r.prefix(header.count)))
                        i += 1
                    }
                    var a = alignments
                    if a.count < header.count { a += Array(repeating: .leading, count: header.count - a.count) }
                    blocks.append(.table(header: header, alignments: Array(a.prefix(header.count)), rows: rows))
                    continue
                }
            }

            // # Heading
            if let hashes = trimmed.firstIndex(where: { $0 != "#" }), hashes != trimmed.startIndex,
               trimmed.distance(from: trimmed.startIndex, to: hashes) <= 6, trimmed[hashes] == " " {
                flush()
                blocks.append(.heading(String(trimmed[hashes...]).trimmingCharacters(in: .whitespaces)))
                i += 1
                continue
            }

            paragraph.append(line)
            i += 1
        }
        flush()
        return blocks
    }

    /// `|---|:--:|---:|`
    nonisolated static func isSeparator(_ line: String) -> Bool {
        let parts = cells(line.trimmingCharacters(in: .whitespaces))
        guard !parts.isEmpty, line.contains("-") else { return false }
        return parts.allSatisfy { cell in
            let c = cell.trimmingCharacters(in: .whitespaces)
            return !c.isEmpty && c.allSatisfy { $0 == "-" || $0 == ":" } && c.contains("-")
        }
    }

    /// Cells of a table row; `\|` stays a literal bar.
    nonisolated static func cells(_ row: String) -> [String] {
        var s = row.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") && !s.hasSuffix("\\|") { s.removeLast() }
        var result: [String] = []
        var current = ""
        var escaped = false
        for ch in s {
            if escaped { current.append(ch); escaped = false; continue }
            if ch == "\\" { escaped = true; continue }
            if ch == "|" { result.append(current.trimmingCharacters(in: .whitespaces)); current = ""; continue }
            current.append(ch)
        }
        result.append(current.trimmingCharacters(in: .whitespaces))
        return result
    }

    nonisolated private static func alignment(_ cell: String) -> MarkdownBlock.Alignment {
        let c = cell.trimmingCharacters(in: .whitespaces)
        switch (c.hasPrefix(":"), c.hasSuffix(":")) {
        case (true, true): return .center
        case (false, true): return .trailing
        default: return .leading
        }
    }
}

/// Inline Markdown (bold, italics, links, `code`) with whitespace kept.
func inlineMarkdown(_ text: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
}

struct MarkdownView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(MarkdownParser.parse(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let t):
                    Text(inlineMarkdown(t)).textSelection(.enabled)
                case .heading(let t):
                    Text(inlineMarkdown(t)).font(.headline).textSelection(.enabled)
                case .code(let code):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(code)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                            .padding(8)
                    }
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                case .table(let header, let alignments, let rows):
                    MarkdownTable(header: header, alignments: alignments, rows: rows)
                }
            }
        }
    }
}

/// A Markdown table drawn as a grid; long cells wrap. Right-click copies it.
struct MarkdownTable: View {
    let header: [String]
    let alignments: [MarkdownBlock.Alignment]
    let rows: [[String]]

    var body: some View {
        TableLayout(columns: header.count) {
            ForEach(header.indices, id: \.self) { c in
                cell(header[c], column: c, fill: Color.primary.opacity(0.08)).fontWeight(.semibold)
            }
            ForEach(rows.indices, id: \.self) { r in
                ForEach(header.indices, id: \.self) { c in
                    cell(rows[r][c], column: c,
                         fill: r.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.03))
                }
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contextMenu {
            Button("Copy table (for Numbers, Excel, Sheets)") { copy(tabSeparated) }
            Button("Copy as Markdown") { copy(markdown) }
        }
        .help("Right-click to copy the table")
    }

    private func cell(_ text: String, column: Int, fill: Color) -> some View {
        Text(inlineMarkdown(text))
            .textSelection(.enabled)
            .multilineTextAlignment(textAlignment(column))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: frameAlignment(column))
            .background(fill)
            .overlay(alignment: .trailing) {
                if column < header.count - 1 { Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1) }
            }
            .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1) }
    }

    private func frameAlignment(_ column: Int) -> Alignment {
        switch alignments[column] {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private func textAlignment(_ column: Int) -> TextAlignment {
        switch alignments[column] {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private var tabSeparated: String {
        ([header] + rows).map { $0.map(plain).joined(separator: "\t") }.joined(separator: "\n")
    }

    private var markdown: String {
        let line = { (cells: [String]) in "| " + cells.joined(separator: " | ") + " |" }
        let sep = "|" + alignments.map { a -> String in
            switch a { case .leading: return "---|"; case .center: return ":---:|"; case .trailing: return "---:|" }
        }.joined()
        return ([line(header), sep] + rows.map(line)).joined(separator: "\n")
    }

    private func plain(_ text: String) -> String {
        String(inlineMarkdown(text).characters)
    }

    private func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}

/// Lays out table cells (row by row) with column widths worked out from the available width,
/// and measures each row at exactly those widths, so the reported height always matches what
/// is drawn (SwiftUI's Grid can measure wrapped text at one width and draw it at another).
struct TableLayout: Layout {
    let columns: Int
    static let minColumn: CGFloat = 40
    static let maxIdealColumn: CGFloat = 360

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let widths = columnWidths(for: proposal.width, subviews: subviews)
        let height = rowHeights(widths: widths, subviews: subviews).reduce(0, +)
        return CGSize(width: widths.reduce(0, +), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = columnWidths(for: bounds.width, subviews: subviews)
        let heights = rowHeights(widths: widths, subviews: subviews)
        var y = bounds.minY
        for (r, height) in heights.enumerated() {
            var x = bounds.minX
            for c in 0..<columns {
                let index = r * columns + c
                guard index < subviews.count else { break }
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                      proposal: ProposedViewSize(width: widths[c], height: height))
                x += widths[c]
            }
            y += height
        }
    }

    /// Ideal width per column; if they don't fit, narrow columns keep their width and the wide
    /// ones share the rest in proportion. If there is room to spare, it is shared out too.
    private func columnWidths(for available: CGFloat?, subviews: Subviews) -> [CGFloat] {
        guard columns > 0 else { return [] }
        var ideal = Array(repeating: CGFloat(0), count: columns)
        for (i, view) in subviews.enumerated() {
            ideal[i % columns] = max(ideal[i % columns], ceil(view.sizeThatFits(.unspecified).width))
        }
        // Asked for the ideal size (nil or infinite width): long cells are capped so the table
        // never asks for more than a readable width. Asked for the minimum (0) or anything
        // smaller than the ideal: shrink below, never report more than was offered.
        guard let available, available.isFinite else { return ideal.map { min($0, Self.maxIdealColumn) } }
        let total = ideal.reduce(0, +)
        if total <= available {
            let extra = available - total
            return ideal.map { $0 + (total > 0 ? extra * $0 / total : extra / CGFloat(columns)) }
        }
        var widths = ideal
        var fixed = Set<Int>()
        while true {
            let flexible = (0..<columns).filter { !fixed.contains($0) }
            let remaining = available - fixed.reduce(0) { $0 + widths[$1] }
            let share = remaining / CGFloat(max(flexible.count, 1))
            let narrow = flexible.filter { ideal[$0] <= share }
            if narrow.isEmpty {
                let flexIdeal = flexible.reduce(0) { $0 + ideal[$1] }
                for c in flexible { widths[c] = max(Self.minColumn, floor(remaining * ideal[c] / max(flexIdeal, 1))) }
                return widths
            }
            narrow.forEach { fixed.insert($0); widths[$0] = ideal[$0] }
        }
    }

    private func rowHeights(widths: [CGFloat], subviews: Subviews) -> [CGFloat] {
        let rowCount = (subviews.count + columns - 1) / max(columns, 1)
        return (0..<rowCount).map { r in
            (0..<columns).reduce(CGFloat(0)) { height, c in
                let index = r * columns + c
                guard index < subviews.count else { return height }
                let size = subviews[index].sizeThatFits(ProposedViewSize(width: widths[c], height: nil))
                return max(height, ceil(size.height))
            }
        }
    }
}
