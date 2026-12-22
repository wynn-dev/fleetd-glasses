import Foundation

/// What waits on this person now, across every bot: the asks they answer, and the bots whose asks can't be told yet.
/// Worked out afresh from the workspace's live state each time it is needed and never kept, so it can't drift from it.
public struct WaitingOnMe: Equatable, Sendable {
    /// A bot's asks read from the hub (`Workspace.readOpenAsks`): good only while the bot's chat state is still the one
    /// it was read at.
    public struct Read: Equatable, Sendable {
        public let state: ProjectChatState?
        /// `nil` when the read failed: nothing is known, which isn't the same as nothing open.
        public let asks: [OpenAsk]?

        public init(state: ProjectChatState?, asks: [OpenAsk]?) {
            self.state = state
            self.asks = asks
        }
    }

    /// The asks this person answers: the chat on screen's first, then oldest first.
    public let asks: [OpenAsk]
    /// Bots waiting on this person whose asks aren't known: a read not made yet, out of date or failed, and the chat on
    /// screen still loading. Unknown, not closed.
    public let checking: [ProjectRef]

    public var top: OpenAsk? { asks.first }
    /// How many more wait after the top one.
    public var more: Int { max(0, asks.count - 1) }

    /// - Parameters:
    ///   - watched: the chat on screen, kept live: once its page and what waits behind it are read, it is the truth for
    ///     its bot. Every other bot is told by its chat state, and a read made at that same state.
    ///   - reads: the asks read for bots, with the chat state each was read at.
    public static func derive(bots: [Bot], chats: [ProjectRef: ChatLog], reads: [ProjectRef: Read], me: String?, watched: ProjectRef?) -> WaitingOnMe {
        var asks: [OpenAsk] = []
        var checking: [ProjectRef] = []
        for bot in bots {
            if bot.ref == watched, let log = chats[bot.ref], !log.loading, log.error == nil, log.waitingRead {
                asks += log.openAsks.filter { $0.isFor(me) }
            } else if bot.activity == .needsYou {
                if let read = reads[bot.ref], read.state == bot.chat, let known = read.asks {
                    asks += known.filter { $0.isFor(me) }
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
        return WaitingOnMe(asks: ordered.map(\.element), checking: checking)
    }
}
