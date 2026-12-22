import Foundation

/// What waits on this person now, across every bot: the asks they answer, and the bots whose asks can't be told yet.
/// Worked out afresh from the workspace's live state each time it is needed and never kept, so it can't drift from it.
public struct WaitingOnMe: Equatable, Sendable {
    /// A bot's asks read from the hub (`Workspace.readWaiting`): good only while the bot's chat state and its messages
    /// (`Workspace.revisions`) are still the ones it was read at, both taken as the read started.
    public struct Read: Equatable, Sendable {
        public let state: ProjectChatState?
        public let revision: Int
        /// `nil` when the read failed: nothing is known, which isn't the same as nothing open.
        public let asks: [OpenAsk]?
        /// The questions to answer in words.
        public let inWords: [ChatMessage]
        /// The sign-ins, codes and imports only the fleetd app takes.
        public let requests: [ChatMessage]

        public init(state: ProjectChatState?, revision: Int = 0, asks: [OpenAsk]?, inWords: [ChatMessage] = [], requests: [ChatMessage] = []) {
            self.state = state
            self.revision = revision
            self.asks = asks
            self.inWords = inWords
            self.requests = requests
        }

        /// From the messages that wait on a person, `nil` when they couldn't be read.
        public init(state: ProjectChatState?, revision: Int, messages: [ChatMessage]?) {
            self.init(state: state, revision: revision, asks: messages.map(OpenAsks.find), inWords: messages.map(OpenAsks.inWords) ?? [], requests: messages.map(OpenAsks.requests) ?? [])
        }
    }

    /// A sign-in, a code or an import that is open.
    public struct Request: Identifiable, Equatable, Sendable {
        /// Its message's.
        public let id: String
        public let project: ProjectRef
        /// `nil` while only the bot's chat state lists it, its message not read.
        public let title: String?
    }

    /// The asks this person answers: the chat on screen's first, then oldest first.
    public let asks: [OpenAsk]
    /// The questions this person answers in their own words: a message to the bot answers them.
    public let inWords: [ChatMessage]
    /// The sign-ins, codes and imports open in any chat, as far as they are known: from its messages, from a read of what
    /// waits there, or from its chat state's list. A message answers none, but what is said may be meant for one: a
    /// teammate's too, as everyone in its chat sees and hears it.
    public let requests: [Request]
    /// Bots waiting on this person whose asks aren't known: a read not made yet, out of date or failed, the chat on
    /// screen still loading, and something addressed to someone while who this person is isn't known. Unknown, not closed.
    public let checking: [ProjectRef]

    public var top: OpenAsk? { asks.first }
    /// How many more wait after the top one.
    public var more: Int { max(0, asks.count - 1) }

    /// The requests open in one chat: from its messages, `read` where what waits there was, and its chat state's list.
    static func requests(at ref: ProjectRef, listed state: ProjectChatState?, in log: ChatLog?, read: [ChatMessage] = []) -> [Request] {
        // The chat's own copy is the newer one.
        let loaded = log?.known ?? []
        let held = Set(loaded.map(\.messageId))
        let known = read.filter { !held.contains($0.messageId) } + (log?.handoffs ?? [])
        // Those only its chat state lists, less any the chat has as closed since.
        let settled = Set(known.map(\.messageId) + loaded.filter { $0.handoff != nil }.map(\.messageId))
        let listed = (state?.openItems ?? []).filter { $0.isRequest && !settled.contains($0.messageId) }
        return known.map { Request(id: $0.messageId, project: ref, title: $0.handoff?.title) } + listed.map { Request(id: $0.messageId, project: ref, title: nil) }
    }

    /// - Parameters:
    ///   - watched: the chat on screen, kept live: once its page and what waits behind it are read, it is the truth for
    ///     its bot. Every other bot is told by its chat state, and a read made at that same state.
    ///   - reads: the asks read for bots, with the chat state and revision each was read at.
    ///   - revisions: each bot's message revision now (`Workspace.revisions`).
    public static func derive(bots: [Bot], chats: [ProjectRef: ChatLog], reads: [ProjectRef: Read], revisions: [ProjectRef: Int] = [:], me: String?, watched: ProjectRef?) -> WaitingOnMe {
        var asks: [OpenAsk] = []
        var inWords: [ChatMessage] = []
        var requests: [Request] = []
        var checking: [ProjectRef] = []
        func take(_ open: [OpenAsk], _ questions: [ChatMessage], from bot: Bot) {
            asks += open.filter { $0.isFor(me) }
            inWords += questions.filter { $0.for == nil || $0.for?.personId == me }
            // It may be this person's.
            if me == nil, open.contains(where: { $0.for != nil }) || questions.contains(where: { $0.for != nil }) { checking.append(bot.ref) }
        }
        for bot in bots {
            let last = reads[bot.ref]
            let read = last.flatMap { $0.state == bot.chat && $0.revision == revisions[bot.ref, default: 0] ? $0 : nil }
            let log = chats[bot.ref]
            // Those last read count until they are read again, unless the chat has them.
            requests += Self.requests(at: bot.ref, listed: bot.chat, in: log, read: (log?.waitingRead == true ? read : last)?.requests ?? [])
            let onScreen = bot.ref == watched && log?.loading == false && log?.error == nil && log?.waitingRead == true
            if onScreen, let log {
                // Questions in words only while the hub says something waits: it knows best what still needs an answer.
                take(log.openAsks, bot.activity == .needsYou ? log.questionsInWords : [], from: bot)
            } else if bot.activity == .needsYou {
                if let read, let known = read.asks {
                    take(known, read.inWords, from: bot)
                } else {
                    checking.append(bot.ref)
                }
            }
        }
        let ordered = asks.enumerated().sorted { a, b in
            let (x, y) = (a.element, b.element)
            if (x.project == watched) != (y.project == watched) { return x.project == watched }
            let (when, other) = (Timestamp.date(x.createdAt) ?? .distantPast, Timestamp.date(y.createdAt) ?? .distantPast)
            if when != other { return when < other }
            return a.offset < b.offset
        }
        return WaitingOnMe(asks: ordered.map(\.element), inWords: inWords, requests: requests, checking: checking)
    }
}
