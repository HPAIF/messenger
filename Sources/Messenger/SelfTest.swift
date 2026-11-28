import Foundation

/// `swift run Messenger --selftest`: checks agent discovery, the stream-json parser on canned
/// output, and makes one tiny real `claude -p` call in a temporary folder.
enum SelfTest {
    static func runBlocking() -> Int32 {
        let semaphore = DispatchSemaphore(value: 0)
        let box = ResultBox()
        Task.detached {
            box.value = await run()
            semaphore.signal()
        }
        semaphore.wait()
        return box.value
    }

    private final class ResultBox: @unchecked Sendable { var value: Int32 = 1 }

    static func run() async -> Int32 {
        var failures = 0
        func check(_ ok: Bool, _ label: String) {
            print(ok ? "  PASS  \(label)" : "  FAIL  \(label)")
            if !ok { failures += 1 }
        }

        print("HPAIF Messenger self-test")

        // 1. Agent discovery
        print("\n[1] Agent discovery")
        let agents = AgentCatalog.discover()
        for agent in agents {
            print("  - \(agent.id)  \"\(agent.title)\"  [\(agent.marketplace)]  \(agent.description.prefix(60))…")
        }
        check(!agents.isEmpty, "found \(agents.count) agent(s) in installed plugins")

        // 2. Parser on canned stream-json (partial deltas + full message + tool + result)
        print("\n[2] Stream-json parser (canned events)")
        let canned = [
            #"{"type":"system","subtype":"init","session_id":"11111111-2222-3333-4444-555555555555"}"#,
            #"{"type":"stream_event","event":{"type":"message_start","message":{"id":"msg_1"}},"session_id":"11111111-2222-3333-4444-555555555555"}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"po"}}}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"ng"}}}"#,
            #"{"type":"assistant","message":{"id":"msg_1","content":[{"type":"text","text":"pong"}]}}"#,
            #"{"type":"assistant","message":{"id":"msg_2","content":[{"type":"tool_use","name":"Read","input":{"file_path":"ai-team/team.md"}}]}}"#,
            #"{"type":"assistant","message":{"id":"msg_3","content":[{"type":"text","text":"done"}]}}"#,
            #"{"type":"result","subtype":"success","is_error":false,"result":"done","session_id":"11111111-2222-3333-4444-555555555555"}"#,
        ]
        var parser = StreamParser()
        let events = canned.flatMap { parser.parse(line: $0) }
        let text = events.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined()
        let tools = events.compactMap { if case .tool(let t) = $0 { t } else { nil } }
        check(text == "pong\n\ndone", "text streamed once, separated per message (got \(text.debugDescription))")
        check(tools == ["🔧 Read ai-team/team.md"], "tool summary (got \(tools))")
        check(parser.sessionID == "11111111-2222-3333-4444-555555555555", "session id captured")
        check(events.contains(.result(text: "done", isError: false)), "result event")
        let statuses = events.compactMap { if case .status(let s) = $0 { s } else { nil } }
        check(statuses == ["Reading team.md"], "live status for a tool step (got \(statuses))")
        check(AppModel.isPass("PASS") && AppModel.isPass(" **pass.** ") && !AppModel.isPass("Passport needed"),
              "PASS detection")

        // Saved conversations still load with the current model (read-only check)
        print("\n[2b] Saved conversations")
        let dir = ConversationStore.defaultDirectory
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let loaded = files.filter { (try? decoder.decode(Conversation.self, from: Data(contentsOf: $0))) != nil }
        check(loaded.count == files.count, "all \(files.count) saved conversation(s) load (\(loaded.count) loaded)")

        // Chat opening: recent page only, extended back to the first unread message
        print("\n[2c] Opening a chat")
        var long = Conversation(title: "t", participants: ["a:a"])
        for i in 0..<100 {
            var m = Message(kind: .agent, agentID: "a:a", text: "m\(i)")
            m.isRead = i < 60
            long.messages.append(m)
        }
        check(ChatView.initialStart(long) == 55, "opens 5 messages above the first unread (start \(ChatView.initialStart(long)))")
        for i in long.messages.indices { long.messages[i].isRead = true }
        check(ChatView.initialStart(long) == 70, "all read: only the last 30 messages are loaded")
        let now = Date()
        check(MessageTime.label(now) == now.formatted(date: .omitted, time: .shortened), "today shows only the time")
        check(MessageTime.label(now.addingTimeInterval(-86_400)).hasPrefix("Yesterday"), "yesterday is labelled")
        check(MessageTime.label(now.addingTimeInterval(-400 * 86_400)).contains(String(Calendar.current.component(.year, from: now.addingTimeInterval(-400 * 86_400)))), "older messages show the year")

        // @mention suggestions
        print("\n[2d] @mention suggestions")
        let lawyer = Agent(id: "ai-lawyer:lawyer", plugin: "ai-lawyer", marketplace: "", name: "lawyer", title: "Lawyer", description: "")
        let lead = Agent(id: "ai-lead:lead", plugin: "ai-lead", marketplace: "", name: "lead", title: "Lead", description: "")
        let accountant = Agent(id: "ai-accountant:accountant", plugin: "ai-accountant", marketplace: "", name: "accountant", title: "Accountant", description: "")
        let team = [lawyer, lead, accountant]
        check(MentionController.activeToken(in: "hi @la", cursor: 6).map { $0.at == 3 && $0.query == "la" } == true, "\"hi @la\" is a mention being typed")
        check(MentionController.activeToken(in: "@", cursor: 1)?.query == "", "a lone @ opens the list")
        check(MentionController.activeToken(in: "me@acc", cursor: 6) == nil, "e-mail addresses are ignored")
        check(MentionController.activeToken(in: "@lawyer hi", cursor: 10) == nil, "no list after the mention is finished")
        check(MentionController.match("la", in: team).map(\.name) == ["lawyer"], "@la → lawyer")
        check(MentionController.match("l", in: team).map(\.name) == ["lawyer", "lead"], "@l → lawyer, lead")
        check(MentionController.match("ai-a", in: team).map(\.name) == ["accountant"], "@ai-a → accountant (by plugin)")
        check(MentionController.match("", in: team).count == 3, "@ alone lists everyone")
        check(AppModel.mentions(in: "@aiaccountant hi", of: team, excluding: nil) == [accountant.id], "@aiaccountant is understood")
        check(AppModel.mentions(in: "@AI_Lawyer and @acc", of: team, excluding: nil) == [lawyer.id, accountant.id], "@AI_Lawyer and @acc are understood")
        check(AppModel.mentions(in: "@le", of: team, excluding: nil).isEmpty, "two letters don't guess")
        check(AppModel.mentions(in: "@la", of: team, excluding: nil).isEmpty, "ambiguous starts don't guess")

        // Tables and other blocks in agent messages
        print("\n[2e] Tables in messages")
        let sample = """
        **Year-1 tax, by yearly revenue:**

        | Revenue (AMD) | Turnover tax at 1% | General regime |
        |---|---:|---|
        | 3M | 30,000 | 600,000 VAT + 18% of profit |
        | 12M | 120,000 |
        After the table.
        ```
        let x = 1
        ```
        """
        let blocks = MarkdownParser.parse(sample)
        check(blocks.count == 4, "text, table, text, code (got \(blocks.count) blocks)")
        if blocks.count > 1, case .table(let header, let alignments, let rows) = blocks[1] {
            check(header == ["Revenue (AMD)", "Turnover tax at 1%", "General regime"], "table header")
            check(alignments == [.leading, .trailing, .leading], "column alignment from ---:")
            check(rows.count == 2 && rows[1] == ["12M", "120,000", ""], "rows, short rows padded")
        } else {
            check(false, "table recognised")
        }
        check(MarkdownParser.parse("a | b is not a table").count == 1, "a stray | is plain text")

        // 3. One tiny real call, no agent, in a temporary folder
        print("\n[3] Real call: claude -p \"Reply with exactly: pong\" (no agent, temp folder)")
        guard let claude = ClaudeLocator.detect() else {
            check(false, "claude CLI found")
            return finish(failures)
        }
        print("  claude: \(claude)")
        let temp = FileManager.default.temporaryDirectory
            .appending(path: "hpaif-messenger-selftest-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }

        let request = RunRequest(claudePath: claude, prompt: "Reply with exactly: pong", workingDirectory: temp)
        var reply = ""
        var sessionID: String?
        var resultError: String?
        var exitCode: Int32 = -1
        var stderr = ""
        do {
            for try await event in ClaudeRunner.run(request) {
                switch event {
                case .session(let id): sessionID = id
                case .text(let t): reply += t
                case .tool, .status: break
                case let .result(text, isError): if isError { resultError = text }
                case let .exited(code, err): exitCode = code; stderr = err
                }
            }
        } catch {
            resultError = error.localizedDescription
        }
        print("  reply: \(reply.debugDescription)")
        print("  session id: \(sessionID ?? "nil"), exit code: \(exitCode)")
        if let resultError { print("  result error: \(resultError)") }
        if !stderr.isEmpty { print("  stderr: \(stderr.trimmingCharacters(in: .whitespacesAndNewlines))") }
        check(sessionID != nil, "session id extracted")
        check(reply.lowercased().contains("pong") && resultError == nil, "reply contains \"pong\"")
        if resultError?.localizedCaseInsensitiveContains("not logged in") == true {
            print("  hint: the claude CLI is not logged in. Run `claude` in Terminal and use /login, then retry.")
        }
        return finish(failures)
    }

    private static func finish(_ failures: Int) -> Int32 {
        print(failures == 0 ? "\nAll checks passed." : "\n\(failures) check(s) failed.")
        return failures == 0 ? 0 : 1
    }
}
