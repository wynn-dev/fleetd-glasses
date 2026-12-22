import Foundation
import Observation

/// A bot of the workspace: one lead, one chat.
public struct Bot: Identifiable, Codable, Equatable, Sendable {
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

    /// As the phone keeps it: nothing works until the workspace says so again.
    var asleep: Bot {
        guard let chat, chat.leadWorking else { return self }
        var bot = self
        bot.chat = ProjectChatState(projectRef: chat.projectRef, lastSeq: chat.lastSeq, lastMessageAt: chat.lastMessageAt, leadWorking: false, needsYou: chat.needsYou, leadAsleep: chat.leadAsleep, status: chat.status, openItems: chat.openItems, needsYouFor: chat.needsYouFor)
        return bot
    }
}

/// One bot's chat as loaded.
public struct ChatLog: Equatable, Sendable {
    public var messages: [ChatMessage] = []
    public var outgoing: [OutgoingMessage] = []
    /// Until the workspace's own newest page is read: what is shown before is what this phone kept.
    public var loading = true
    /// Whether the workspace has older messages than these, whether they are being read, and why the last try failed.
    public var moreBefore = false
    public var loadingOlder = false
    public var olderError: String?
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

    /// The sign-ins, codes and imports in it that still wait for the fleetd app, oldest first, however far back.
    public var handoffs: [ChatMessage] { OpenAsks.requests(known) }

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

    /// Puts a message in its place, unless the copy held is newer: a page read while it changed arrives late. Whether
    /// it went in. One told of `live` from before the loaded pages doesn't: what lies between is still to be read.
    @discardableResult
    mutating func upsert(_ message: ChatMessage, live: Bool = false, isNewer: (ChatMessage) -> Bool = { _ in true }) -> Bool {
        settle([message])
        if let at = waiting.firstIndex(where: { $0.messageId == message.messageId }) { waiting[at] = message }
        if live, moreBefore, let first = messages.first, message.seq < first.seq { return false }
        // Almost always the newest, or right after it.
        if let at = messages.lastIndex(where: { $0.messageId == message.messageId }) {
            guard isNewer(messages[at]) else { return false }
            messages[at] = message
        } else {
            let after = messages.lastIndex { $0.seq < message.seq }
            messages.insert(message, at: after.map { $0 + 1 } ?? 0)
        }
        return true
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
    /// What the person was writing to each bot.
    public private(set) var drafts: [ProjectRef: Draft] = [:]

    /// A lead's final message arrived live (not one read from history): where voice speaks it and the glasses show it.
    @ObservationIgnored public var onLeadMessage: (@MainActor (Bot, ChatMessage) -> Void)?

    @ObservationIgnored let hub: HubCalling
    @ObservationIgnored private var store: ChatStore?
    /// The chat open now, whose words stream.
    @ObservationIgnored public private(set) var watched: ProjectRef?
    @ObservationIgnored private var announced: Set<String> = []
    @ObservationIgnored private var images = NSCache<NSString, NSData>()
    /// The messages held as the workspace sent them, by id: what is kept on the phone.
    @ObservationIgnored private var raw: [ProjectRef: [String: JSONValue]] = [:]
    /// The chats read from the phone already.
    @ObservationIgnored private var restored: Set<ProjectRef> = []
    /// Messages being read whole after a gap in their stream.
    @ObservationIgnored private var rereading: Set<String> = []
    /// Each chat's sends, one after another: what was written first arrives first.
    @ObservationIgnored private var sending: [ProjectRef: Task<Void, Never>] = [:]
    /// How many times the link came up.
    @ObservationIgnored private var connections = 0
    @ObservationIgnored private let files: URL
    @ObservationIgnored private var newId: () -> String
    @ObservationIgnored private var client: HubClient?
    @ObservationIgnored private var reader: Task<Void, Never>?

    /// `store`: what the phone kept of it, there at once; without one nothing is kept. `files`: where opened files are.
    public init(paired: PairedWorkspace, hub: HubCalling, store: ChatStore? = nil, files: URL = CardReads.home, newId: @escaping () -> String = { UUID().uuidString }) {
        self.paired = paired
        self.hub = hub
        self.store = store
        self.files = files
        self.newId = newId
        images.totalCostLimit = 48 << 20
        guard let store else { return }
        if let kept = store.bots(), !kept.bots.isEmpty {
            bots = kept.bots
            me = kept.me
            loaded = true
        }
        for (ref, written) in store.written() {
            drafts[ref] = written.draft.isEmpty ? nil : written.draft
            guard !written.outgoing.isEmpty else { continue }
            restore(ref)
            chats[ref, default: ChatLog()].outgoing = written.outgoing
            // Kept by a version that didn't note its place: it stands after what this phone has by now.
            let unplaced = written.outgoing.indices.filter { written.outgoing[$0].failure != nil && written.outgoing[$0].failedAfter == nil }
            guard !unplaced.isEmpty else { continue }
            for at in unplaced { chats[ref]!.outgoing[at].failedAfter = newest(ref) }
            keepWritten(ref)
        }
    }

    /// The workspace over a live link: connects now and applies what the hub sends until `disconnect`.
    public static func connect(_ paired: PairedWorkspace, transport: HubTransport = WebSocketTransport(), store: ChatStore? = nil) -> Workspace {
        let client = HubClient(hub: paired.hub, key: paired.key, transport: transport)
        let workspace = Workspace(paired: paired, hub: client, store: store)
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

    /// The app is leaving the screen: what was written is on disk before it may be ended.
    public func settle() { store?.flush() }

    /// Drops the link for good (unpairing), and all this phone kept of the workspace.
    public func disconnect() {
        reader?.cancel()
        store?.erase()
        store = nil
        cards.erase()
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
        keepBots()
    }

    private func apply(_ snapshot: FleetSnapshot) {
        let states = Dictionary((snapshot.chats ?? []).map { ($0.projectRef, $0) }, uniquingKeysWith: { _, new in new })
        bots = snapshot.projects.filter { $0.archivedAt == nil }.map {
            Bot(ref: $0.ref, title: $0.title, color: $0.avatarColor, lastActivityAt: $0.lastActivityAt, chat: states[$0.ref], me: me)
        }
        sortBots()
        loaded = true
        connections += 1
        keepBots()
        // What changed while the link was down: the open chat reads again, what was written meanwhile goes, and the
        // chats most likely to be opened next catch up, so they open as they are.
        let seen = Dictionary(uniqueKeysWithValues: bots.map { ($0.ref, $0.chat?.lastSeq ?? 0) })
        let open = watched
        Task {
            if let open { await load(open) }
            for ref in chats.keys { resend(ref) }
            guard store != nil else { return }
            for ref in bots.prefix(Self.keptFresh).map(\.ref) where ref != open {
                restore(ref)
                if (chats[ref]?.messages.last?.seq ?? 0) < seen[ref] ?? 0 { await catchUp(ref, seen: seen[ref] ?? 0) }
                // What it waits on the person for is there when its chat opens, however far back it was asked, and a
                // sign-in or code finished meanwhile is gone.
                if (bot(ref)?.chat?.needsYou == true && chats[ref]?.waitingRead != true) || chats[ref]?.handoffs.isEmpty == false { await readAsks(ref) }
            }
        }
    }

    /// How many bots' chats are read again on each connection, the most recent first.
    static let keptFresh = 8

    private func keepBots() {
        // Nothing works or streams until the workspace says so again.
        store?.keep(ChatStore.Bots(bots: bots.map(\.asleep), me: me))
    }

    private func apply(_ event: HubEvent) {
        switch event.type {
        case "chat.message":
            guard let data = try? event.data?.decode(ChatMessageEventData.self) else { return }
            revisions[data.projectRef, default: 0] += 1
            if let message = data.whole {
                take(message)
            } else if chats[data.projectRef] != nil || (data.author == "lead" && data.state == "final") {
                // Over the event's 2 KB: read it.
                Task { await fetch(data.projectRef, seq: data.seq) }
            }
        case "chat.waiting":
            guard let state = try? event.data?.decode(ProjectChatState.self) else { return }
            setChatState(state)
            keepBots()
        case let type where type.hasPrefix("project."):
            // A bot added, renamed, archived or removed: the snapshot has the list as it is now.
            Task { await hub.resync() }
        default:
            break
        }
    }

    private func apply(_ delta: ChatDelta) {
        let ref = delta.projectRef
        guard let at = chats[ref]?.messages.lastIndex(where: { $0.messageId == delta.messageId }), let message = chats[ref]?.messages[at], !message.isFinal else { return }
        let held = message.text.utf16.count
        let end = delta.offset + delta.append.utf16.count
        if delta.offset > held {
            // A gap: read the message whole, once however many more words come before the answer.
            guard rereading.insert(delta.messageId).inserted else { return }
            Task {
                await fetch(ref, seq: delta.seq)
                rereading.remove(delta.messageId)
            }
        } else if end > held {
            // What of it is new: a read may have brought its first words already.
            chats[ref]?.messages[at].text += String(decoding: Array(delta.append.utf16)[(held - delta.offset)...], as: UTF16.self)
        }
    }

    private func take(_ arrived: HubMessage) {
        let message = arrived.message, ref = message.projectRef
        if chats[ref] != nil, put(arrived, live: true), message.isFinal { keepPage(ref) }
        if message.author == "lead", message.isFinal, message.history == nil, !announced.contains(message.messageId) {
            announced.insert(message.messageId)
            if let bot = bot(ref) { onLeadMessage?(bot, message) }
        }
    }

    /// Puts a message in its chat, unless the copy there is newer. Whether it went in.
    @discardableResult
    private func put(_ arrived: HubMessage, live: Bool = false) -> Bool {
        let message = arrived.message, ref = message.projectRef
        let held = raw[ref]?[message.messageId]
        let unsent = chats[ref]?.outgoing.count ?? 0
        let went = chats[ref, default: ChatLog()].upsert(message, live: live) { old in
            if old.isFinal != message.isFinal { return message.isFinal }
            if !message.isFinal { return message.text.utf16.count >= old.text.utf16.count }
            guard let held, let before = HubMessage.changed(held), let now = HubMessage.changed(arrived.raw) else { return true }
            return now >= before
        }
        if unsent != chats[ref]?.outgoing.count { keepWritten(ref) }
        if went { raw[ref, default: [:]][message.messageId] = arrived.raw }
        return went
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
        page.page.forEach(take)
    }

    // MARK: - Kept on the phone

    /// Puts a chat's last known messages in place, from the phone: at once, so the first frame of its chat has them.
    public func restore(_ ref: ProjectRef) {
        guard let store, restored.insert(ref).inserted, chats[ref]?.messages.isEmpty ?? true, let page = store.page(ref), !page.messages.isEmpty else { return }
        var log = chats[ref] ?? ChatLog()
        log.messages = page.messages.map(\.message)
        log.moreBefore = page.moreBefore
        chats[ref] = log
        raw[ref] = Dictionary(page.messages.map { ($0.message.messageId, $0.raw) }, uniquingKeysWith: { _, new in new })
        announced.formUnion(log.messages.map(\.messageId))
    }

    /// Keeps a chat's newest messages, those finished.
    private func keepPage(_ ref: ProjectRef) {
        guard let store, let log = chats[ref] else { return }
        let newest = log.messages.suffix(ChatStore.keptMessages)
        let held = raw[ref] ?? [:]
        let kept = newest.filter(\.isFinal).compactMap { held[$0.messageId] }
        store.keep(ChatStore.Page(messages: kept, moreBefore: log.moreBefore || newest.count < log.messages.count), of: ref)
        restored.insert(ref)
    }

    private func keepWritten(_ ref: ProjectRef) {
        store?.keep(ChatStore.Written(draft: drafts[ref] ?? Draft(), outgoing: chats[ref]?.outgoing ?? []), of: ref)
    }

    /// Keeps what the person is writing to a bot.
    public func write(_ draft: Draft, to ref: ProjectRef) {
        guard drafts[ref] ?? Draft() != draft else { return }
        drafts[ref] = draft.isEmpty ? nil : draft
        keepWritten(ref)
    }

    // MARK: - Chats

    /// Opens a bot's chat: its newest page, and its streamed words while it stays open.
    public func open(_ ref: ProjectRef) async {
        watched = ref
        restore(ref)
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
            let page = try await newestPage(ref)
            install(page, in: ref, seen: .max)
            setChatState(page.state)
            // Then what waits on a person further back than the page. Installed after the page, so what arrives live
            // meanwhile lands on the page and wins over these older copies (openAsks prefers the loaded messages).
            await readAsks(ref)
        } catch {
            // Not connected: it reads by itself once the workspace is back.
            if error.isLinkDown { return }
            chats[ref, default: ChatLog()].loading = false
            chats[ref, default: ChatLog()].error = error.message
        }
    }

    /// Reads what waits on a person, and again the asks, sign-ins, codes and imports held that don't any more: settled
    /// while the link was down.
    /// Whether it could.
    @discardableResult
    private func readAsks(_ ref: ProjectRef) async -> Bool {
        func open() -> Set<String> { Set(openAsks(ref).map(\.messageId) + (chats[ref]?.handoffs ?? []).map(\.messageId)) }
        let held = open()
        guard let waiting = await readWaiting(ref) else { return false }
        chats[ref]?.waiting = waiting
        chats[ref]?.waitingRead = true
        let settled = held.subtracting(waiting.map(\.messageId)).intersection(open())
        for message in chats[ref]?.messages ?? [] where settled.contains(message.messageId) {
            // A sign-in, code or import that is over is never shown again: there is nothing to read.
            if message.handoff == nil {
                guard let now = try? await hub.call("chat_history", ChatHistoryInput(projectRef: ref, after: message.seq - 1, limit: 1), as: ChatHistoryOutput.self) else { continue }
                now.page.forEach(take)
                // The workspace doesn't show a settled approval any more.
                guard !now.messages.contains(where: { $0.messageId == message.messageId }) else { continue }
            }
            chats[ref]?.messages.removeAll { $0.messageId == message.messageId }
            raw[ref]?[message.messageId] = nil
            keepPage(ref)
        }
        return true
    }

    /// The newest page; further back too, when more was missed than a page holds.
    private func newestPage(_ ref: ProjectRef) async throws(HubError) -> ChatHistoryOutput {
        var page = try await hub.call("chat_history", ChatHistoryInput(projectRef: ref, limit: 60), as: ChatHistoryOutput.self)
        guard let newest = chats[ref]?.messages.last?.seq else { return page }
        for _ in 0..<4 {
            guard page.moreBefore, let first = page.page.first?.message.seq, first > newest + 1 else { break }
            let before = try await hub.call("chat_history", ChatHistoryInput(projectRef: ref, before: first, limit: chatHistoryMost), as: ChatHistoryOutput.self)
            page = ChatHistoryOutput(page: before.page + page.page, moreBefore: before.moreBefore, state: page.state)
        }
        return page
    }

    /// Brings a chat up to its newest page. Older messages held stay while the page reaches them; with a gap between
    /// they go, and are read again as the reader scrolls back. `seen`: lead messages up to it were there before the
    /// link came up; one after it is news, told by its event.
    private func install(_ page: ChatHistoryOutput, in ref: ProjectRef, seen: Int) {
        var log = chats[ref] ?? ChatLog()
        let first = page.page.first?.message.seq ?? 0
        let reached = !page.moreBefore || log.messages.contains { $0.seq >= first - 1 && $0.seq <= page.page.last?.message.seq ?? 0 }
        if !reached { log.messages.removeAll { $0.seq < first } }
        // The page reaches the oldest one held, or further.
        if first <= log.messages.first?.seq ?? .max { log.moreBefore = page.moreBefore }
        log.loading = false
        log.error = nil
        let streamed = Set(log.messages.filter { !$0.isFinal }.map(\.messageId))
        chats[ref] = log
        for arrived in page.page {
            let message = arrived.message
            if message.author == "lead", message.isFinal, message.seq <= seen, !streamed.contains(message.messageId) { announced.insert(message.messageId) }
            // One that was being written when the link dropped finished meanwhile: that is news.
            if streamed.contains(message.messageId) { take(arrived) } else { put(arrived) }
        }
        keepPage(ref)
    }

    private func catchUp(_ ref: ProjectRef, seen: Int) async {
        guard let page = try? await newestPage(ref) else { return }
        install(page, in: ref, seen: seen)
    }

    /// Reads the page before the oldest message held, and puts it in front.
    public func loadOlder(_ ref: ProjectRef) async {
        _ = await older(ref, limit: 50)
    }

    private func older(_ ref: ProjectRef, limit: Int) async -> Bool {
        guard let log = chats[ref], log.moreBefore, !log.loadingOlder, let first = log.messages.first else { return false }
        chats[ref]?.loadingOlder = true
        defer { chats[ref]?.loadingOlder = false }
        do {
            let page = try await hub.call("chat_history", ChatHistoryInput(projectRef: ref, before: first.seq, limit: limit), as: ChatHistoryOutput.self)
            // The chat jumped ahead meanwhile: these no longer join it.
            guard chats[ref]?.messages.first?.messageId == first.messageId else { return false }
            let older = page.page.filter { $0.message.seq < first.seq }
            chats[ref]?.messages.insert(contentsOf: older.map(\.message), at: 0)
            for message in older {
                raw[ref, default: [:]][message.message.messageId] = message.raw
                if message.message.author == "lead" { announced.insert(message.message.messageId) }
            }
            chats[ref]?.moreBefore = page.moreBefore
            chats[ref]?.olderError = nil
            return true
        } catch {
            // Not connected: the thread's title says so, and reading goes on once the workspace is back.
            chats[ref]?.olderError = error.isLinkDown ? nil : error.message
            return false
        }
    }

    /// Reads back until a message is held, however far it is. Whether it is.
    public func loadBack(to messageId: String, in ref: ProjectRef) async -> Bool {
        func held() -> Bool { chats[ref]?.messages.contains { $0.messageId == messageId } ?? false }
        if held() { return true }
        // Where it is, first: a message that is gone isn't looked for through months.
        guard let page = try? await hub.call("chat_history", ChatHistoryInput(projectRef: ref, around: messageId, limit: 1), as: ChatHistoryOutput.self),
              page.messages.contains(where: { $0.messageId == messageId }) else { return false }
        while !held() {
            guard await older(ref, limit: chatHistoryMost) else { return held() }
        }
        return true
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
            guard page.moreBefore, let first = page.page.first?.message.seq else { break }
            before = first
        }
        return all
    }

    // MARK: - Acting

    /// Sends `text` (and a photo, first uploaded) to the bot's lead. It shows at once; a failure stays on it, to retry.
    /// Returns why this message didn't go, `nil` once it went: other messages failing meanwhile aren't its outcome.
    /// For what is said to the glasses: it goes past no question or request that comes before it goes, as no one said yes
    /// to that. `agreed`: the messages with those they did say yes to, known here or not.
    @discardableResult
    public func send(_ text: String, photo: Photo? = nil, to ref: ProjectRef, agreed: Set<String> = []) async -> String? {
        await deliver(add(Draft(text: text, photos: photo.map { [$0] } ?? []), answering: waiting(ref).union(agreed), to: ref), to: ref)
    }

    /// Sends what was written, and clears it. Its row is there when this returns; the rest follows by itself.
    public func send(_ draft: Draft, to ref: ProjectRef) {
        guard draft.isSendable else { return }
        drafts[ref] = nil
        let id = add(Draft(text: draft.text.trimmingCharacters(in: .whitespacesAndNewlines), photos: draft.photos, reply: draft.reply), to: ref)
        Task { await deliver(id, to: ref) }
    }

    /// Sends a failed message again: the person's own tap, so it may answer whatever is asked by now. From the glasses
    /// it comes with what they `agreed` to, as `send` does.
    public func retry(_ id: String, to ref: ProjectRef, agreed: Set<String>? = nil) async {
        let answering = agreed.map { waiting(ref).union($0) }
        change(id, in: ref) {
            $0.failure = nil
            $0.answering = answering
            // The workspace may have let go of a photo no message used.
            $0.uploaded = [:]
        }
        keepWritten(ref)
        await deliver(id, to: ref)
    }

    public func discard(_ id: String, from ref: ProjectRef) {
        chats[ref]?.outgoing.removeAll { $0.id == id }
        keepWritten(ref)
    }

    private func add(_ draft: Draft, answering: Set<String>? = nil, to ref: ProjectRef) -> String {
        restore(ref)
        let id = newId()
        var row = OutgoingMessage(id: id, text: draft.text, photos: draft.photos, reply: draft.reply)
        row.answering = answering
        chats[ref, default: ChatLog()].outgoing.append(row)
        keepWritten(ref)
        return id
    }

    private func change(_ id: String, in ref: ProjectRef, _ body: (inout OutgoingMessage) -> Void) {
        guard let at = chats[ref]?.outgoing.firstIndex(where: { $0.id == id }) else { return }
        body(&chats[ref]!.outgoing[at])
        let row = chats[ref]!.outgoing[at]
        chats[ref]!.outgoing[at].failedAfter = row.failure == nil ? nil : row.failedAfter ?? newest(ref)
    }

    /// The newest message known of a chat: 0 while it has none.
    private func newest(_ ref: ProjectRef) -> Int { max(chats[ref]?.messages.last?.seq ?? 0, bot(ref)?.chat?.lastSeq ?? 0) }

    /// Sends one message once those before it went. Why it didn't go, if so.
    @discardableResult
    private func deliver(_ id: String, to ref: ProjectRef) async -> String? {
        let before = sending[ref], written = connections
        let this = Task {
            await before?.value
            await post(id, to: ref, since: written)
        }
        sending[ref] = this
        await this.value
        guard let row = chats[ref]?.outgoing.first(where: { $0.id == id }) else { return nil }
        return row.failure ?? (row.waiting ? "Not connected. It sends when the workspace is back." : nil)
    }

    /// The link is back: what waited for it goes, in the order it was written.
    private func resend(_ ref: ProjectRef) {
        for row in chats[ref]?.outgoing ?? [] where row.waiting || row.unanswered {
            change(row.id, in: ref) { $0.failure = nil }
            Task { await deliver(row.id, to: ref) }
        }
    }

    /// The messages with a question a plain message to a bot answers, as far as they are known here: those the workspace
    /// says are waiting too, so none is missed for how it is written.
    func questions(_ ref: ProjectRef) -> Set<String> {
        guard let log = chats[ref] else { return [] }
        func mine(_ person: PersonRef?) -> Bool { person == nil || me == nil || person?.personId == me }
        let cards = log.openAsks.filter { if case .question = $0.kind { mine($0.for) } else { false } }
        let words = log.questionsInWords + log.waiting.filter { $0.author == "lead" && $0.item == nil && $0.vaultImport == nil }
        return Set(cards.map(\.messageId) + words.filter { mine($0.for) }.map(\.messageId))
    }

    /// The sign-ins, codes and imports open in a chat, as far as they are known here: a teammate's too (`WaitingOnMe`).
    private func requests(_ ref: ProjectRef) -> Set<String> {
        Set(WaitingOnMe.requests(at: ref, listed: bot(ref)?.chat, in: chats[ref]).map(\.id))
    }

    private func waiting(_ ref: ProjectRef) -> Set<String> { questions(ref).union(requests(ref)) }

    /// Why words can't go yet: what a bot asked since, read from the workspace first when the link was down meanwhile.
    private func askedMore(than answering: Set<String>, _ ref: ProjectRef, reading: Bool) async throws(HubError) -> String? {
        if reading {
            let seen = bot(ref)?.chat?.lastSeq ?? .max
            install(try await newestPage(ref), in: ref, seen: seen)
            guard await readAsks(ref) else { throw HubError(code: phase == .live ? "timeout" : "disconnected", message: "The workspace didn't answer in time.") }
        }
        if !questions(ref).isSubset(of: answering) { return "A question came in first. Retry sends this as the answer." }
        return requests(ref).isSubset(of: answering) ? nil : "A request for the fleetd app came in first. Retry sends this as a message."
    }

    /// `written`: the connection it was handed over on.
    private func post(_ id: String, to ref: ProjectRef, since written: Int) async {
        // Settled, deleted, or sent by another try meanwhile.
        guard let row = chats[ref]?.outgoing.first(where: { $0.id == id }), row.failure == nil else { return }
        let connection = connections
        let late = row.waiting || row.unanswered || written != connection
        change(id, in: ref) { $0.waiting = false }
        do {
            var attachments: [String] = []
            for photo in row.photos {
                if let taken = chats[ref]?.outgoing.first(where: { $0.id == id })?.uploaded[photo.id] {
                    attachments.append(taken)
                    continue
                }
                let taken = try await upload(photo)
                attachments.append(taken)
                // The sent message shows the picture this phone has, not one read back.
                keep(photo.data, as: Self.imageKey(taken, Self.imageSide))
                change(id, in: ref) { $0.uploaded[photo.id] = taken }
            }
            if let answering = row.answering, let why = try await askedMore(than: answering, ref, reading: late) {
                change(id, in: ref) {
                    $0.unanswered = false
                    $0.failure = why
                }
                return keepWritten(ref)
            }
            // The workspace had it already.
            guard chats[ref]?.outgoing.contains(where: { $0.id == id }) == true else { return }
            let input = ChatSendInput(projectRef: ref, text: row.wire, clientRequestId: id, attachments: attachments.isEmpty ? nil : attachments, replyTo: row.reply?.to, tz: TimeZone.current.identifier)
            let sent = try await hub.call("chat_send", input, as: ChatSendOutput.self)
            take(sent.message)
            chats[ref]?.said[sent.message.message.messageId] = sent.leadWaiting
            chats[ref]?.outgoing.removeAll { $0.id == id }
        } catch {
            if error.isLinkDown {
                change(id, in: ref) { $0.waiting = true }
                // The workspace came back while this try was failing: go again now.
                if connection != connections { return await post(id, to: ref, since: connection) }
            } else {
                change(id, in: ref) {
                    $0.waiting = false
                    $0.unanswered = error.code == "timeout"
                    $0.failure = error.message
                }
            }
        }
        keepWritten(ref)
    }

    /// Answers an ask: a question with one of its options (a reply to its bubble), an approval with Approve or Deny.
    public func answer(_ ask: OpenAsk, with option: String) async throws(HubError) {
        try own(ask)
        switch ask.kind {
        case .question:
            let id = newId()
            let input = ChatSendInput(projectRef: ask.project, text: option, clientRequestId: id, replyTo: ChatReplyTo(messageId: ask.messageId, part: ask.part), tz: TimeZone.current.identifier)
            let sent = try await hub.call("chat_send", input, as: ChatSendOutput.self)
            take(sent.message)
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
        guard let seq = chats[ref]?.known.first(where: { $0.messageId == id })?.seq else { return }
        await fetch(ref, seq: seq)
    }

    /// The largest side of the pictures a chat shows.
    public static let imageSide = 1200

    private static func imageKey(_ attachmentId: String, _ maxSide: Int) -> String { "\(attachmentId)@\(maxSide)" }

    private func keep(_ picture: Data, as key: String) {
        images.setObject(picture as NSData, forKey: key as NSString, cost: picture.count)
        store?.keep(picture: picture, as: key)
    }

    /// A picture this phone has already: there in the first frame.
    public func heldImage(_ attachmentId: String, maxSide: Int = imageSide) -> Data? {
        if let photo = unsentPhoto(attachmentId) { return photo.data }
        let key = Self.imageKey(attachmentId, maxSide)
        if let data = images.object(forKey: key as NSString) { return data as Data }
        guard let data = store?.picture(key) else { return nil }
        images.setObject(data as NSData, forKey: key as NSString, cost: data.count)
        return data
    }

    /// A photo of a message still on its way, by its own id.
    private func unsentPhoto(_ id: String) -> Photo? {
        for log in chats.values where !log.outgoing.isEmpty {
            for row in log.outgoing { if let photo = row.photos.first(where: { $0.id == id }) { return photo } }
        }
        return nil
    }

    /// What cards read when they are drawn or opened: pull requests, agents' work, files, reports, previews.
    @ObservationIgnored public private(set) lazy var cards = CardReads(hub: hub, root: files, folder: paired.mark)

    /// A picture of the chat, shrunk to `maxSide` pixels a side.
    public func image(_ attachmentId: String, in ref: ProjectRef, maxSide: Int = imageSide) async -> Data? {
        if let data = heldImage(attachmentId, maxSide: maxSide) { return data }
        guard let out = try? await hub.call("attachment_get", AttachmentGetInput(projectRef: ref, attachmentId: attachmentId, maxSide: maxSide), as: AttachmentGetOutput.self),
              let data = Data(base64Encoded: out.dataB64) else { return nil }
        keep(data, as: Self.imageKey(attachmentId, maxSide))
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

extension HubError {
    /// The call never went, or was cut off with the link: nothing is wrong with what it asked.
    var isLinkDown: Bool { code == "offline" || code == "disconnected" }
}

extension Error {
    /// What went wrong, in words to show.
    var message: String { (self as? LocalizedError)?.errorDescription ?? localizedDescription }
}
