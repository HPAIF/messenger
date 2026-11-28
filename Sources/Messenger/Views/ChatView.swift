import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ChatView: View {
    @Environment(AppModel.self) private var model
    let conversationID: UUID
    @State private var draft = ""
    @State private var composerHeight: CGFloat = 20
    @State private var pendingFiles: [URL] = []
    @State private var dropTargeted = false
    /// Follow new text only while the founder is at the bottom (like a messenger).
    @State private var pinnedToBottom = true
    @State private var visibleIDs: Set<UUID> = []
    /// Index of the first message on screen. Only the recent ones are shown; older ones load
    /// when the founder scrolls to the top. nil until the chat has opened.
    @State private var windowStart: Int?
    /// The "New messages" line sits above this message (set when the chat opens).
    @State private var unreadMarkerID: UUID?
    @State private var markerHideTask: Task<Void, Never>?
    /// The opening scroll has landed; before that nothing is marked read or paged in.
    @State private var opened = false
    @State private var loadingEarlier = false
    @State private var mentions = MentionController()

    nonisolated private static let pageSize = 30
    private static let markerAnchor = "unread-marker"

    var body: some View {
        if let conversation = model.store.conversation(conversationID) {
            VStack(spacing: 0) {
                header(conversation)
                Divider()
                messages(conversation)
                if let phase = model.phase[conversationID] {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(phase).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                }
                Divider()
                composer(isGroup: conversation.isGroup)
                    .overlay(alignment: .topLeading) {
                        if mentions.isActive {
                            MentionSuggestionList(controller: mentions)
                                .alignmentGuide(.top) { $0[.bottom] + 4 }
                                .padding(.leading, 40)
                        }
                    }
            }
            .onAppear { updateMentionCandidates(conversation) }
            .onChange(of: conversation.participants) { updateMentionCandidates(conversation) }
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted, perform: handleDrop)
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                        .overlay(Text("Drop files to attach").font(.headline).foregroundStyle(Color.accentColor))
                        .padding(8)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func header(_ conversation: Conversation) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(conversation.title).font(.headline)
                HStack(spacing: 6) {
                    ForEach(conversation.participants, id: \.self) { id in
                        let agent = model.agent(id)
                        Label(agent.title, systemImage: "circle.fill")
                            .font(.caption)
                            .labelStyle(AgentChipStyle(color: agent.color))
                            .help(agent.description)
                    }
                }
            }
            Spacer()
            if let path = conversation.workspacePath {
                Label(URL(fileURLWithPath: path).lastPathComponent, systemImage: "folder")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help(path)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func messages(_ conversation: Conversation) -> some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if conversation.messages.isEmpty {
                            Text(conversation.isGroup
                                 ? "Members answer only when your message concerns them. Write @name to ask one member directly; they can @mention each other too."
                                 : "Say hello to \(model.agent(conversation.participants.first ?? "").title).")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.top, 40)
                        }
                        let start = min(windowStart ?? Self.initialStart(conversation), conversation.messages.count)
                        if start > 0 {
                            Button("Show earlier messages") { loadEarlier(conversation, proxy) }
                                .buttonStyle(.link)
                                .font(.caption)
                                .frame(maxWidth: .infinity)
                                .modifier(VisibilityTracker { visible in
                                    if visible && opened { loadEarlier(conversation, proxy) }
                                })
                        }
                        ForEach(conversation.messages[start...]) { message in
                            if message.id == unreadMarkerID {
                                UnreadDivider()
                                    .id(Self.markerAnchor)
                                    .transition(.opacity)
                            }
                            MessageBubble(message: message, conversationID: conversationID)
                                .id(message.id)
                                .modifier(VisibilityTracker { visible in
                                    if visible { visibleIDs.insert(message.id) } else { visibleIDs.remove(message.id) }
                                    if visible { markVisibleRead() }
                                })
                        }
                        Color.clear.frame(height: 1).id("bottom")
                            .modifier(VisibilityTracker { visible in
                                if #unavailable(macOS 15.0) { pinnedToBottom = visible }
                            })
                    }
                    .padding(16)
                }
                .modifier(BottomPinTracker(pinned: $pinnedToBottom))
                .modifier(StartAtBottom())
                .onAppear { initialScroll(conversation, proxy) }
                .onChange(of: conversation.messages.count) {
                    if conversation.messages.last?.kind == .user {
                        pinnedToBottom = true   // the founder just sent: follow the conversation
                        scrollToBottom(proxy)
                    } else if pinnedToBottom {
                        scrollToBottom(proxy)
                    }
                }
                .onChange(of: conversation.unreadCount) { _, count in
                    if count == 0 {
                        hideMarkerSoon()
                    } else if unreadMarkerID == nil, opened, !pinnedToBottom || !NSApp.isActive {
                        // New messages arrived while the founder was away or reading above.
                        unreadMarkerID = conversation.firstUnreadID
                    }
                }
                .onChange(of: conversation.messages.last?.text) { if pinnedToBottom { scrollToBottom(proxy) } }
                .onChange(of: conversation.messages.last?.status) { if pinnedToBottom { scrollToBottom(proxy) } }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    markVisibleRead()
                }

                if !pinnedToBottom {
                    jumpButton(conversation, proxy)
                        .padding(16)
                }
            }
        }
    }

    /// "↓" (with the unread count when there is one) — jumps to the first unread, else the bottom.
    private func jumpButton(_ conversation: Conversation, _ proxy: ScrollViewProxy) -> some View {
        let unread = conversation.unreadCount
        return Button {
            if let first = conversation.firstUnreadID, !visibleIDs.contains(first) {
                withAnimation { proxy.scrollTo(first, anchor: .top) }
            } else {
                pinnedToBottom = true
                withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.down")
                if unread > 0 { Text("\(unread)").font(.caption.bold()) }
            }
            .foregroundStyle(unread > 0 ? Color.white : Color.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(unread > 0 ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.regularMaterial), in: Capsule())
            .shadow(radius: 2, y: 1)
        }
        .buttonStyle(.plain)
        .help(unread > 0 ? "\(unread) unread" : "Jump to the latest message")
    }

    /// Opens at the last message read: the recent page of messages, extended back so the first
    /// unread one and a few before it are included.
    nonisolated static func initialStart(_ conversation: Conversation) -> Int {
        let messages = conversation.messages
        var start = max(0, messages.count - pageSize)
        if let id = conversation.firstUnreadID, let index = messages.firstIndex(where: { $0.id == id }) {
            start = min(start, max(0, index - 5))
        }
        return start
    }

    /// Opens with the last read message on screen and the "New messages" line below it, or at
    /// the bottom when everything was read.
    private func initialScroll(_ conversation: Conversation, _ proxy: ScrollViewProxy) {
        windowStart = Self.initialStart(conversation)
        unreadMarkerID = conversation.firstUnreadID
        let hasUnread = unreadMarkerID != nil
        pinnedToBottom = !hasUnread
        let land = {
            if hasUnread {
                proxy.scrollTo(Self.markerAnchor, anchor: UnitPoint(x: 0.5, y: 0.3))
            } else {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        }
        Task { @MainActor in
            land()
            // Second pass once bubble heights are known.
            try? await Task.sleep(for: .milliseconds(150))
            land()
            opened = true
            markVisibleRead()
        }
    }

    /// Adds the previous page above and keeps the founder's place.
    private func loadEarlier(_ conversation: Conversation, _ proxy: ScrollViewProxy) {
        guard !loadingEarlier else { return }
        let start = min(windowStart ?? Self.initialStart(conversation), conversation.messages.count)
        guard start > 0 else { return }
        loadingEarlier = true
        let keep = conversation.messages[start].id
        windowStart = max(0, start - Self.pageSize)
        DispatchQueue.main.async {
            proxy.scrollTo(keep, anchor: .top)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { loadingEarlier = false }
        }
    }

    /// Once every new message has been seen, the "New messages" line fades after a few seconds.
    private func hideMarkerSoon() {
        guard unreadMarkerID != nil else { return }
        markerHideTask?.cancel()
        markerHideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled,
                  model.store.conversation(conversationID)?.unreadCount == 0 else { return }
            withAnimation(.easeOut(duration: 0.6)) { unreadMarkerID = nil }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        proxy.scrollTo("bottom", anchor: .bottom)
    }

    /// Messages count as read once they are on screen while the app is active.
    private func markVisibleRead() {
        guard opened, NSApp.isActive, !visibleIDs.isEmpty else { return }
        model.markRead(visibleIDs, in: conversationID)
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingFiles.isEmpty
    }

    private func composer(isGroup: Bool) -> some View {
        let running = model.isRunning(conversationID)
        return VStack(alignment: .leading, spacing: 8) {
            if !pendingFiles.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(pendingFiles, id: \.self) { url in
                            HStack(spacing: 4) {
                                Image(systemName: "doc")
                                Text(url.lastPathComponent).lineLimit(1)
                                Button {
                                    pendingFiles.removeAll { $0 == url }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                }
                                .buttonStyle(.plain)
                                .help("Remove")
                            }
                            .font(.caption)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.quaternary, in: Capsule())
                        }
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                Button(action: chooseFiles) {
                    Image(systemName: "paperclip")
                }
                .buttonStyle(.borderless)
                .help("Attach files (or drop them on the chat)")
                .padding(.bottom, 8)

                ComposerTextView(text: $draft, height: $composerHeight, mentions: mentions, onSubmit: send)
                    .frame(height: composerHeight)
                    .overlay(alignment: .topLeading) {
                        if draft.isEmpty {
                            Text(isGroup ? "Message  ·  @name to ask one member  ·  Shift+Enter for a new line"
                                         : "Message  ·  Enter to send, Shift+Enter for a new line")
                                .foregroundStyle(.tertiary)
                                .padding(.top, 2)
                                .allowsHitTesting(false)
                        }
                    }
                    .padding(8)
                    .background(.background, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))
                if running {
                    Button(role: .cancel) { model.stop(conversationID) } label: {
                        Label("Stop", systemImage: "stop.circle.fill")
                    }
                    .keyboardShortcut(".", modifiers: .command)
                    .help("Stop the running reply (⌘.)")
                } else {
                    Button(action: send) {
                        Label("Send", systemImage: "paperplane.fill")
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSend)
                }
            }
        }
        .padding(12)
    }

    /// Group chats suggest their members after `@`.
    private func updateMentionCandidates(_ conversation: Conversation) {
        mentions.candidates = conversation.isGroup ? conversation.participants.map { model.agent($0) } : []
    }

    private func send() {
        guard !model.isRunning(conversationID), canSend else { return }
        let text = draft
        let files = pendingFiles
        draft = ""
        pendingFiles = []
        model.send(text, files: files, in: conversationID)
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Attach"
        panel.message = "Choose files to attach. They are copied into the messenger; the originals stay where they are."
        if panel.runModal() == .OK {
            addFiles(panel.urls)
        }
    }

    private func addFiles(_ urls: [URL]) {
        for url in urls where !pendingFiles.contains(url) {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue {
                pendingFiles.append(url)
            }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            accepted = true
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, url.isFileURL else { return }
                Task { @MainActor in addFiles([url]) }
            }
        }
        return accepted
    }
}

struct MessageBubble: View {
    @Environment(AppModel.self) private var model
    let message: Message
    var conversationID: UUID? = nil

    var body: some View {
        switch message.kind {
        case .user:
            HStack {
                Spacer(minLength: 80)
                VStack(alignment: .trailing, spacing: 6) {
                    if !message.text.isEmpty {
                        Text(message.text)
                            .textSelection(.enabled)
                            .padding(10)
                            .foregroundStyle(.white)
                            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 12))
                    }
                    ForEach(message.attachments ?? []) { file in
                        Button {
                            NSWorkspace.shared.open(URL(fileURLWithPath: file.path))
                        } label: {
                            Label(file.name, systemImage: "doc.fill")
                                .font(.callout)
                                .lineLimit(1)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                        .help("Open \(file.name)")
                    }
                    MessageTime(date: message.date)
                }
            }
        case .notice:
            VStack(spacing: 6) {
                Text(message.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let invites = message.inviteAgentIDs, !invites.isEmpty, let conversationID {
                    HStack(spacing: 8) {
                        ForEach(invites, id: \.self) { id in
                            Button("Add \(model.agent(id).title) to this chat") {
                                model.invite([id], fromNotice: message.id, in: conversationID)
                            }
                            .controlSize(.small)
                            .disabled(model.isRunning(conversationID))
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
        case .agent:
            agentBubble
        }
    }

    /// Live status while a reply streams: the real step ("Reading notes.md"), or typing.
    private var statusLine: String {
        if let status = message.status { return status }
        return message.text.isEmpty ? "Thinking…" : "typing"
    }

    /// While an agent may be about to say PASS, don't flash the word.
    private var visibleText: String {
        guard message.isStreaming else { return message.text }
        let t = message.text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return (!t.isEmpty && t.count <= 4 && "PASS".hasPrefix(t)) ? "" : message.text
    }

    private var agentBubble: some View {
        let agent = model.agent(message.agentID ?? "")
        return HStack(alignment: .top, spacing: 8) {
            AgentAvatar(agent: agent)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(agent.title).font(.caption.bold()).foregroundStyle(agent.color)
                    if !message.isStreaming { MessageTime(date: message.date) }
                }

                if model.settings.showToolSteps && !message.activity.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(message.activity.enumerated()), id: \.offset) { _, line in
                            Text(line).lineLimit(1)
                        }
                    }
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                }

                if !visibleText.isEmpty {
                    Text(markdown(visibleText))
                        .textSelection(.enabled)
                }

                if message.isStreaming {
                    if statusLine == "typing" {
                        TypingIndicator()
                    } else {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(statusLine)
                                .font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                if message.wasStopped {
                    Text("Stopped").font(.caption).foregroundStyle(.secondary)
                }
                if let error = message.error, !error.isEmpty {
                    Text(error)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                        .foregroundStyle(.red)
                }
            }
            .padding(10)
            .background(agent.color.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            Spacer(minLength: 40)
        }
    }

    private func markdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

private struct AgentChipStyle: LabelStyle {
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.foregroundStyle(color).imageScale(.small)
            configuration.title
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(color.opacity(0.12), in: Capsule())
    }
}

/// "typing" with three pulsing dots.
struct TypingIndicator: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.35)) { context in
            let step = Int(context.date.timeIntervalSinceReferenceDate / 0.35) % 3
            HStack(spacing: 3) {
                Text("typing").font(.caption).foregroundStyle(.secondary)
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .frame(width: 4, height: 4)
                        .foregroundStyle(.secondary)
                        .opacity(i == step ? 1 : 0.3)
                }
            }
        }
    }
}

/// Reports when a view scrolls into or out of view (macOS 15+: only when really on screen).
struct VisibilityTracker: ViewModifier {
    let onChange: (Bool) -> Void
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.onScrollVisibilityChange(threshold: 0.15) { onChange($0) }
        } else {
            content.onAppear { onChange(true) }.onDisappear { onChange(false) }
        }
    }
}

/// Keeps `pinned` true while the founder is at the bottom. Only the founder's own scrolling can
/// unpin; new content growing below never does (macOS 15+).
struct BottomPinTracker: ViewModifier {
    @Binding var pinned: Bool
    @State private var userScrolling = false

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content
                .onScrollPhaseChange { _, phase in userScrolling = phase != .idle }
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 40
                } action: { _, nearBottom in
                    if userScrolling || nearBottom { pinned = nearBottom }
                }
        } else {
            content
        }
    }
}


/// "New messages" line above the first unread message.
struct UnreadDivider: View {
    var body: some View {
        HStack(spacing: 8) {
            Rectangle().fill(Color.accentColor.opacity(0.5)).frame(height: 1)
            Text("New messages")
                .font(.caption.bold())
                .foregroundStyle(Color.accentColor)
                .fixedSize()
            Rectangle().fill(Color.accentColor.opacity(0.5)).frame(height: 1)
        }
        .padding(.vertical, 2)
    }
}

/// When a message was sent: "14:32" today, "Yesterday, 14:32", "Monday, 14:32" this week,
/// "23 Nov, 14:32" this year, "23 Nov 2025, 14:32" before. Hover shows the full date.
struct MessageTime: View {
    let date: Date

    var body: some View {
        Text(Self.label(date))
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .help(date.formatted(date: .complete, time: .shortened))
    }

    nonisolated static func label(_ date: Date, now: Date = .now) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return time }
        if calendar.isDateInYesterday(date) { return "Yesterday, \(time)" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                           to: calendar.startOfDay(for: now)).day ?? 0
        if days > 0 && days < 7 { return date.formatted(.dateTime.weekday(.wide)) + ", " + time }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(.dateTime.day().month(.abbreviated)) + ", " + time
        }
        return date.formatted(.dateTime.day().month(.abbreviated).year()) + ", " + time
    }
}

/// Starts a chat scrolled to the bottom without moving later (macOS 15+; older systems rely on
/// the opening scroll).
struct StartAtBottom: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.defaultScrollAnchor(.bottom, for: .initialOffset)
        } else {
            content
        }
    }
}
