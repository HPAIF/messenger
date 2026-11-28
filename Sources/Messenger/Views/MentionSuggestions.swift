import AppKit
import SwiftUI

/// @mention suggestions for the composer.
/// - Typing `@` (at the start or after a space) lists the chat's members; letters typed after it
///   narrow the list (by name, plugin or title, e.g. `@law`, `@ai-l`, `@acc`).
/// - ↑/↓ choose, Enter or Tab inserts, Esc closes, a click inserts.
/// - Space completes a partly typed name to the highlighted member (`@law␣` → `@lawyer␣`).
@MainActor @Observable
final class MentionController {
    /// Members that can be mentioned (group chats only).
    var candidates: [Agent] = [] { didSet { update() } }
    private(set) var matches: [Agent] = []
    var selected = 0

    @ObservationIgnored weak var textView: NSTextView?
    /// Range of the `@query` being typed.
    @ObservationIgnored private var tokenRange: NSRange?
    @ObservationIgnored private var query = ""
    /// Esc closes the list for this `@` until the cursor leaves it.
    @ObservationIgnored private var dismissedAt: Int?

    var isActive: Bool { !matches.isEmpty }
    /// Space completes only when something was typed after `@`.
    var canCompleteOnSpace: Bool { isActive && !query.isEmpty }

    /// Re-reads the text around the cursor. Call after every text or selection change.
    func update() {
        guard let textView, !candidates.isEmpty, !textView.hasMarkedText() else { return close() }
        let selection = textView.selectedRange()
        guard selection.length == 0,
              let token = Self.activeToken(in: textView.string, cursor: selection.location) else {
            dismissedAt = nil
            return close()
        }
        guard token.at != dismissedAt else { return close() }
        var found = Self.match(token.query, in: candidates)
        // The full name is already typed and nothing else fits: no list, so Enter sends.
        if found.count == 1, found[0].name.lowercased() == token.query.lowercased() { found = [] }
        if found.map(\.id) != matches.map(\.id) { selected = 0 }
        matches = found
        query = token.query
        tokenRange = NSRange(location: token.at, length: selection.location - token.at)
    }

    func move(_ step: Int) {
        guard !matches.isEmpty else { return }
        selected = (selected + step + matches.count) % matches.count
    }

    /// Replaces the typed `@query` with `@name ` and closes the list.
    func pick(_ index: Int? = nil) {
        let i = index ?? selected
        guard let textView, let tokenRange, matches.indices.contains(i) else { return }
        let insert = "@\(matches[i].name) "
        close()
        textView.insertText(insert, replacementRange: tokenRange)
        textView.window?.makeFirstResponder(textView)
    }

    func dismiss() {
        dismissedAt = tokenRange?.location
        close()
    }

    private func close() {
        if !matches.isEmpty { matches = [] }
        tokenRange = nil
        query = ""
    }

    // MARK: Pure helpers (tested in SelfTest)

    /// The `@query` that ends at `cursor`, if the cursor is inside one. `at` is the UTF-16
    /// offset of the `@`. An `@` right after a letter or digit (an e-mail address) doesn't count.
    nonisolated static func activeToken(in text: String, cursor: Int) -> (at: Int, query: String)? {
        let ns = text as NSString
        guard cursor <= ns.length else { return nil }
        var start = cursor
        while start > 0, isHandleChar(ns.character(at: start - 1)) { start -= 1 }
        guard start > 0, ns.character(at: start - 1) == 0x40 else { return nil }   // "@"
        let at = start - 1
        if at > 0 {
            let previous = ns.character(at: at - 1)
            if isHandleChar(previous) || previous == 0x40 { return nil }
        }
        return (at, ns.substring(with: NSRange(location: start, length: cursor - start)))
    }

    /// Members fitting `query`: names that start with it first, then any word of the plugin or
    /// title, then names that contain it.
    nonisolated static func match(_ query: String, in agents: [Agent]) -> [Agent] {
        let q = query.lowercased()
        guard !q.isEmpty else { return agents }
        func words(_ agent: Agent) -> [String] {
            (agent.plugin + " " + agent.title).lowercased()
                .split(whereSeparator: { $0 == "-" || $0 == " " || $0 == "_" }).map(String.init)
        }
        let byName = agents.filter { $0.name.lowercased().hasPrefix(q) }
        let byWord = agents.filter { a in
            !byName.contains(a) && (a.plugin.lowercased().hasPrefix(q) || words(a).contains { $0.hasPrefix(q) })
        }
        let rest = agents.filter { a in
            !byName.contains(a) && !byWord.contains(a) && a.name.lowercased().contains(q)
        }
        return byName + byWord + rest
    }

    nonisolated private static func isHandleChar(_ c: unichar) -> Bool {
        (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x2D || c == 0x5F
    }
}

/// The suggestion list shown above the composer.
struct MentionSuggestionList: View {
    @Bindable var controller: MentionController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(controller.matches.prefix(8).enumerated()), id: \.element.id) { index, agent in
                Button {
                    controller.pick(index)
                } label: {
                    HStack(spacing: 8) {
                        AgentAvatar(agent: agent)
                        Text(agent.title)
                        Text("@\(agent.name)").foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                    .background(index == controller.selected ? Color.accentColor.opacity(0.18) : .clear,
                                in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .onHover { if $0 { controller.selected = index } }
            }
            Text("↑↓ choose · Enter, Tab or Space to insert · Esc to close")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 10)
                .padding(.top, 4)
        }
        .padding(6)
        .frame(width: 320, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator))
        .shadow(radius: 6, y: 2)
    }
}
