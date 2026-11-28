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
        Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(header.indices, id: \.self) { c in
                        cell(header[c], column: c).fontWeight(.semibold)
                    }
                }
                .background(Color.primary.opacity(0.08))
                ForEach(rows.indices, id: \.self) { r in
                    GridRow {
                        ForEach(header.indices, id: \.self) { c in
                            cell(rows[r][c], column: c)
                        }
                    }
                    .background(r.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.03))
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

    private func cell(_ text: String, column: Int) -> some View {
        Text(inlineMarkdown(text))
            .textSelection(.enabled)
            .multilineTextAlignment(textAlignment(column))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: frameAlignment(column))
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
