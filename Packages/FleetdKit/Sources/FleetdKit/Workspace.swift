import Foundation
import Observation

/// A bot of the workspace: one lead, one chat.
public struct Bot: Identifiable, Equatable, Sendable {
    public let ref: ProjectRef
    public var title: String
    /// The bot's colour name (`blue`, `teal`…), when it has one.
    public var color: String?
    public var lastActivityAt: String
    public var chat: ProjectChatState?
    /// This device's person (hub_info's `me`): a teammate's ask doesn't wait on them.
    public var me: String?

    public var id: ProjectRef { ref }

    public enum Activity: Equatable, Sendable {
        /// The lead waits on the person: a question, an approval.
        case needsYou
        /// The lead is mid-turn.
        case working
        /// The lead's computer sleeps; the next message wakes it.
        case asleep
        case idle
    }

    public var activity: Activity {
        guard let chat else { return .idle }
        if chat.waitsOn(me) { return .needsYou }
        if chat.leadWorking { return .working }
        if chat.leadAsleep == true { return .asleep }
        return .idle
    }

    /// When anything last happened: its chat's newest message, or the project's own activity.
    public var lastActive: Date? {
        [chat?.lastMessageAt, lastActivityAt].compactMap { $0.flatMap(Timestamp.date) }.max()
    }

    /// The lead's own short line about where things stand.
    public var statusLine: String? { chat?.status?.line }
}

/// A photo to send with a message.
public struct Photo: Equatable, Sendable {
    public let data: Data
    public let name: String
    /// `image/jpeg`, `image/png` or `image/webp`.
    public let mime: String

    public init(jpeg data: Data, name: String = "Photo.jpg") {
        self.data = data
        self.name = name
        mime = "image/jpeg"
    }
}

/// A message on its way: shown at once, gone when the hub's copy arrives.
public struct OutgoingMessage: Identifiable, Equatable, Sendable {
    public let id: String
    public let text: String
    public let photo: Photo?
    public var failure: String?
}

/// One bot's chat as loaded.
public struct ChatLog: Equatable, Sendable {
    public var messages: [ChatMessage] = []
    public var outgoing: [OutgoingMessage] = []
    public var loading = true
    public var moreBefore = false
    public var error: String?
    /// What waits on a person however far back (`chat_history` with `waiting`): open cards and unanswered questions,
    /// though their page isn't loaded.
    public var waiting: [ChatMessage] = []
    /// Whether `waiting` was read: until then, the asks behind the loaded page aren't known.
    public var waitingRead = false
    /// Why the lead didn't have a sent message yet, by its id (`chat_send`'s `leadWaiting`).
    var said: [String: String] = [:]

    public init() {}

    /// The asks open in it, oldest first, however far back: some may be a teammate's (`OpenAsk.isFor`).
    public var openAsks: [OpenAsk] {
        OpenAsks.find(in: known)
    }

    /// The questions in it still to answer in words, oldest first.
    public var questionsInWords: [ChatMessage] { OpenAsks.inWords(known) }

    /// The loaded messages, and what waits behind them.
    public var known: [ChatMessage] {
        let loaded = Set(messages.map(\.messageId))
        return waiting.filter { !loaded.contains($0.messageId) } + messages
    }

    /// Why the lead doesn't have the newest message yet, with the fix: only while that newest message is the person's
    /// (the phone app's leadWaitingFor). The lead's reply ends it.
    public var leadWaiting: String? {
        guard let newest = messages.last, newest.author == "human" else { return nil }
        if let machine = newest.waitingOn { return "Waiting for \(machine) to come back online." }
        return said[newest.messageId]
    }

    /// The messages the hub has settle the rows sent with their ids, failed ones too: the hub has them.
    mutating func settle(_ arrived: [ChatMessage]) {
        let sent = Set(arrived.compactMap(\.sentAs))
        if !sent.isEmpty { outgoing.removeAll { sent.contains($0.id) } }
    }

    mutating func upsert(_ message: ChatMessage) {
        settle([message])
        if let at = waiting.firstIndex(where: { $0.messageId == message.messageId }) { waiting[at] = message }
        if let at = messages.firstIndex(where: { $0.messageId == message.messageId }) {
            messages[at] = message
        } else if let after = messages.lastIndex(where: { $0.seq < message.seq }) {
            messages.insert(message, at: after + 1)
        } else {
            messages.insert(message, at: 0)
        }
    }
}

/// The paired workspace, live: its bots, the chats opened, and the calls that act on them. Driven by the hub's frames.
@MainActor @Observable
public final class Workspace {
    public let paired: PairedWorkspace
    public private(set) var phase: ConnectionPhase = .connecting
    /// Newest activity first; archived bots are left out.
    public private(set) var bots: [Bot] = []
    /// Whether a snapshot has come since pairing: until then the bots list is still loading.
    public private(set) var loaded = false
    /// This device's person (hub_info's `me`), once read: who the asks addressed to someone are for.
    public private(set) var me: String?
    public private(set) var chats: [ProjectRef: ChatLog] = [:]
    /// How many times each bot's messages changed since pairing (a message, an edit, an answer, a dismissal), whether
    /// its chat is open or not: an ask read at an older count may be out of date even if its chat state isn't.
    public private(set) var revisions: [ProjectRef: Int] = [:]

    /// A lead's final message arrived live (not one read from history): where voice speaks it and the glasses show it.
    @ObservationIgnored public var onLeadMessage: (@MainActor (Bot, ChatMessage) -> Void)?

    @ObservationIgnored private let hub: HubCalling
    @ObservationIgnored private var watched: ProjectRef?
    @ObservationIgnored private var announced: Set<String> = []
    @ObservationIgnored private var images: [String: Data] = [:]
    @ObservationIgnored private var newId: () -> String
    @ObservationIgnored private var client: HubClient?
    @ObservationIgnored private var reader: Task<Void, Never>?

    public init(paired: PairedWorkspace, hub: HubCalling, newId: @escaping () -> String = { UUID().uuidString }) {
        self.paired = paired
        self.hub = hub
        self.newId = newId
    }

    /// The workspace over a live link: connects now and applies what the hub sends until `disconnect`.
    public static func connect(_ paired: PairedWorkspace, transport: HubTransport = WebSocketTransport()) -> Workspace {
        let client = HubClient(hub: paired.hub, key: paired.key, transport: transport)
        let workspace = Workspace(paired: paired, hub: client)
        workspace.client = client
        workspace.reader = Task { [weak workspace] in
            for await frame in client.frames {
                guard let workspace else { return }
                workspace.apply(frame)
            }
        }
        Task { await client.start() }
        return workspace
    }

    /// Back in front: a link that died while the app slept is dialled again at once.
    public func wake() {
        guard let client else { return }
        Task { await client.wake() }
    }

    /// Drops the link for good (unpairing).
    public func disconnect() {
        reader?.cancel()
        guard let client else { return }
        Task { await client.stop() }
    }

    public func bot(_ ref: ProjectRef) -> Bot? { bots.first { $0.ref == ref } }

    /// The asks open in a loaded chat, oldest first, however far back: some may be a teammate's (`OpenAsk.isFor`).
    public func openAsks(_ ref: ProjectRef) -> [OpenAsk] {
        chats[ref]?.openAsks ?? []
    }

    // MARK: - Frames

    /// Applies one of the hub's frames.
    public func apply(_ frame: HubFrame) {
        switch frame {
        case .phase(let phase):
            self.phase = phase
            if phase == .live, me == nil { Task { await readMe() } }
        case .snapshot(let snapshot):
            apply(snapshot)
        case .event(let event):
            apply(event)
        case .chatDelta(let delta):
            apply(delta)
        }
    }

    /// Who this device's person is (`hub_info`), so a teammate's asks don't read as waiting on them.
    public func readMe() async {
        guard let info = try? await hub.call("hub_info", NoInput(), as: HubInfoOutput.self), let me = info.me?.personId else { return }
        self.me = me
        for at in bots.indices { bots[at].me = me }
    }

    private func apply(_ snapshot: FleetSnapshot) {
        let states = Dictionary((snapshot.chats ?? []).map { ($0.projectRef, $0) }, uniquingKeysWith: { _, new in new })
        bots = snapshot.projects.filter { $0.archivedAt == nil }.map {
            Bot(ref: $0.ref, title: $0.title, color: $0.avatarColor, lastActivityAt: $0.lastActivityAt, chat: states[$0.ref], me: me)
        }
        sortBots()
        loaded = true
        // What changed while the link was down: the open chat reads again.
        if let watched { Task { await load(watched) } }
    }

    private func apply(_ event: HubEvent) {
        switch event.type {
        case "chat.message":
            guard let data = try? event.data?.decode(ChatMessageEventData.self) else { return }
            revisions[data.projectRef, default: 0] += 1
            if let message = data.message {
                take(message)
            } else if chats[data.projectRef] != nil || (data.author == "lead" && data.state == "final") {
                // Over the event's 2 KB: read it.
                Task { await fetch(data.projectRef, seq: data.seq) }
            }
        case "chat.waiting":
            guard let state = try? event.data?.decode(ProjectChatState.self) else { return }
            setChatState(state)
        case let type where type.hasPrefix("project."):
            // A bot added, renamed, archived or removed: the snapshot has the list as it is now.
            Task { await hub.resync() }
        default:
            break
        }
    }

    private func apply(_ delta: ChatDelta) {
        guard var log = chats[delta.projectRef], let at = log.messages.firstIndex(where: { $0.messageId == delta.messageId }) else { return }
        let held = log.messages[at].text.utf16.count
        if delta.offset == held {
            log.messages[at].text += delta.append
            chats[delta.projectRef] = log
        } else if delta.offset + delta.append.utf16.count > held {
            // A gap: read the message whole.
            Task { await fetch(delta.projectRef, seq: delta.seq) }
        }
    }

    private func take(_ message: ChatMessage) {
        if chats[message.projectRef] != nil { chats[message.projectRef]?.upsert(message) }
        if message.author == "lead", message.isFinal, message.history == nil, !announced.contains(message.messageId) {
            announced.insert(message.messageId)
            if let bot = bot(message.projectRef) { onLeadMessage?(bot, message) }
        }
    }

    private func setChatState(_ state: ProjectChatState) {
        guard let at = bots.firstIndex(where: { $0.ref == state.projectRef }) else { return }
        bots[at].chat = state
        sortBots()
    }

    private func sortBots() {
        bots.sort { ($0.lastActive ?? .distantPast, $1.title) > ($1.lastActive ?? .distantPast, $0.title) }
    }

    private func fetch(_ ref: ProjectRef, seq: Int) async {
        guard let page = try? await hub.call("chat_history", ChatHistoryInput(projectRef: ref, after: seq - 1, limit: 1), as: ChatHistoryOutput.self) else { return }
        page.messages.forEach(take)
    }

    // MARK: - Chats

    /// Opens a bot's chat: its newest page, and its streamed words while it stays open.
    public func open(_ ref: ProjectRef) async {
        watched = ref
        if chats[ref] == nil { chats[ref] = ChatLog() }
        await hub.watchChat(ref)
        await load(ref)
    }

    public func close(_ ref: ProjectRef) async {
        guard watched == ref else { return }
        watched = nil
        await hub.watchChat(nil)
    }

    private func load(_ ref: ProjectRef) async {
        do {
            let page = try await hub.call("chat_history", ChatHistoryInput(projectRef: ref, limit: 60), as: ChatHistoryOutput.self)
            var log = chats[ref] ?? ChatLog()
            // Messages read while the page was on its way are kept: the page may predate them.
            let newer = log.messages.filter { message in !page.messages.contains { $0.messageId == message.messageId } && message.seq > (page.messages.last?.seq ?? 0) }
            log.messages = page.messages + newer
            log.settle(page.messages)
            for message in page.messages where message.author == "lead" { announced.insert(message.messageId) }
            log.moreBefore = page.moreBefore
            log.loading = false
            log.error = nil
            chats[ref] = log
            setChatState(page.state)
            // Then what waits on a person further back than the page. Installed after the page, so what arrives live
            // meanwhile lands on the page and wins over these older copies (openAsks prefers the loaded messages).
            if let waiting = await readWaiting(ref) {
                chats[ref]?.waiting = waiting
                chats[ref]?.waitingRead = true
            }
        } catch {
            chats[ref, default: ChatLog()].loading = false
            chats[ref, default: ChatLog()].error = error.message
        }
    }

    /// Every message that waits on a person now (`chat_history` with `waiting`), oldest first, read from the hub whether
    /// its chat is open or not, and without opening it: page after page back while the hub has more, as a card of this
    /// person's may lie behind a teammate's many. `nil` when a page fails.
    public func readWaiting(_ ref: ProjectRef) async -> [ChatMessage]? {
        var all: [ChatMessage] = []
        var before: Int?
        for _ in 0..<20 {
            guard let page = try? await hub.call("chat_history", ChatHistoryInput(projectRef: ref, before: before, limit: 50, waiting: true), as: ChatHistoryOutput.self) else { return nil }
            all.insert(contentsOf: page.messages, at: 0)
            guard page.moreBefore, let first = page.messages.first?.seq else { break }
            before = first
        }
        return all
    }

    // MARK: - Acting

    /// Sends `text` (and a photo, first uploaded) to the bot's lead. It shows at once; a failure stays on it, to retry.
    /// Returns this message's failure, `nil` once it went: other messages failing meanwhile aren't its outcome.
    @discardableResult
    public func send(_ text: String, photo: Photo? = nil, to ref: ProjectRef) async -> String? {
        let id = newId()
        chats[ref, default: ChatLog()].outgoing.append(OutgoingMessage(id: id, text: text, photo: photo, failure: nil))
        await deliver(id, to: ref)
        return chats[ref]?.outgoing.first { $0.id == id }?.failure
    }

    /// Sends a failed message again.
    public func retry(_ id: String, to ref: ProjectRef) async {
        guard let at = chats[ref]?.outgoing.firstIndex(where: { $0.id == id }) else { return }
        chats[ref]?.outgoing[at].failure = nil
        await deliver(id, to: ref)
    }

    public func discard(_ id: String, from ref: ProjectRef) {
        chats[ref]?.outgoing.removeAll { $0.id == id }
    }

    private func deliver(_ id: String, to ref: ProjectRef, replyTo: ChatReplyTo? = nil) async {
        guard let outgoing = chats[ref]?.outgoing.first(where: { $0.id == id }) else { return }
        do {
            var attachments: [String]?
            if let photo = outgoing.photo { attachments = [try await upload(photo)] }
            let input = ChatSendInput(projectRef: ref, text: outgoing.text, clientRequestId: id, attachments: attachments, replyTo: replyTo, tz: TimeZone.current.identifier)
            let sent = try await hub.call("chat_send", input, as: ChatSendOutput.self)
            chats[ref, default: ChatLog()].upsert(sent.message)
            chats[ref]?.said[sent.message.messageId] = sent.leadWaiting
            chats[ref]?.outgoing.removeAll { $0.id == id }
        } catch {
            if let at = chats[ref]?.outgoing.firstIndex(where: { $0.id == id }) { chats[ref]?.outgoing[at].failure = error.message }
        }
    }

    /// Answers an ask: a question with one of its options (a reply to its bubble), an approval with Approve or Deny.
    public func answer(_ ask: OpenAsk, with option: String) async throws(HubError) {
        try own(ask)
        switch ask.kind {
        case .question:
            let id = newId()
            let input = ChatSendInput(projectRef: ask.project, text: option, clientRequestId: id, replyTo: ChatReplyTo(messageId: ask.messageId, part: ask.part), tz: TimeZone.current.identifier)
            let sent = try await hub.call("chat_send", input, as: ChatSendOutput.self)
            chats[ask.project, default: ChatLog()].upsert(sent.message)
        case .approval(let approval):
            let approve = option.caseInsensitiveCompare("Deny") != .orderedSame
            let input = ApprovalAnswerInput(requestId: approval.requestId, decision: approve ? "approve" : "deny", confirmationId: approve ? approval.taskGated?.confirmationId : nil)
            _ = try await hub.call("approval_answer", input, as: Ignored.self)
        }
    }

    /// Puts a question card away without answering it.
    public func dismiss(_ ask: OpenAsk) async throws(HubError) {
        guard case .question = ask.kind else { return }
        try own(ask)
        _ = try await hub.call("chat_ask_dismiss", ChatAskDismissInput(projectRef: ask.project, messageId: ask.messageId, part: ask.part), as: Ignored.self)
        await fetchMessage(ask.project, id: ask.messageId)
    }

    /// Refuses an ask addressed to someone this person isn't known to be.
    private func own(_ ask: OpenAsk) throws(HubError) {
        guard !ask.isFor(me) else { return }
        throw HubError(code: "not_yours", message: "This one is for \(ask.for?.name ?? "a teammate") to answer.")
    }

    private func fetchMessage(_ ref: ProjectRef, id: String) async {
        guard let seq = chats[ref]?.messages.first(where: { $0.messageId == id })?.seq else { return }
        await fetch(ref, seq: seq)
    }

    /// What cards read when they are drawn or opened: pull requests, agents' work, files, reports, previews.
    @ObservationIgnored public private(set) lazy var cards = CardReads(hub: hub)

    /// A picture of the chat, shrunk to `maxSide` pixels a side.
    public func image(_ attachmentId: String, in ref: ProjectRef, maxSide: Int = 1200) async -> Data? {
        let key = "\(attachmentId)@\(maxSide)"
        if let data = images[key] { return data }
        guard let out = try? await hub.call("attachment_get", AttachmentGetInput(projectRef: ref, attachmentId: attachmentId, maxSide: maxSide), as: AttachmentGetOutput.self),
              let data = Data(base64Encoded: out.dataB64) else { return nil }
        images[key] = data
        return data
    }

    /// Uploads a photo, as the phone app does (shared/transfer.ts): pieces with `attachment_part` until the rest fits
    /// one call, then `attachment_put` with it. Returns its attachment id.
    func upload(_ photo: Photo) async throws(HubError) -> String {
        let bytes = photo.data
        guard bytes.count <= attachmentMaxBytes else {
            throw HubError(code: "too_large", message: "The photo is over the workspace's 25 MB limit.")
        }
        var uploadId: String?
        var at = 0
        while bytes.count - at > attachmentPartBytes {
            let piece = bytes[at..<(at + attachmentPartBytes)].base64EncodedString()
            let out = try await hub.call("attachment_part", AttachmentPartInput(dataB64: piece, uploadId: uploadId, offset: uploadId == nil ? nil : at), as: AttachmentPartOutput.self, timeout: .seconds(120))
            uploadId = out.uploadId
            at += attachmentPartBytes
        }
        let rest = bytes[at...].base64EncodedString()
        let put = try await hub.call("attachment_put", AttachmentPutInput(name: photo.name, mime: photo.mime, dataB64: rest, uploadId: uploadId), as: AttachmentPutOutput.self, timeout: .seconds(120))
        return put.attachmentId
    }
}

extension Error {
    /// What went wrong, in words to show.
    var message: String { (self as? LocalizedError)?.errorDescription ?? localizedDescription }
}
