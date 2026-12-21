/// What the parser may match a transcript against: the bots the person can address, and the ask that waits for
/// them, if any.
public struct VoiceContext: Sendable, Equatable {
    /// The names of the bots the person can talk to, as the app shows them.
    public var bots: [String]
    /// The ask the current lead waits on, if any. Answers ("option two", "approve") are only heard while one waits.
    public var pendingAsk: PendingAsk?

    public init(bots: [String] = [], pendingAsk: PendingAsk? = nil) {
        self.bots = bots
        self.pendingAsk = pendingAsk
    }
}

/// An ask a lead waits on.
public enum PendingAsk: Sendable, Equatable {
    /// A question with its options, in the order shown.
    case choice([String])
    /// An approve or deny card.
    case approval
}

/// The person's answer to a pending ask.
public enum AskAnswer: Sendable, Equatable {
    /// The option at this index of the ask's options, from zero.
    case option(Int)
    case approve
    case deny
}

/// What the person meant by one utterance.
public enum VoiceIntent: Sendable, Equatable {
    /// Send these words to a bot's lead: the named bot (as written in ``VoiceContext/bots``), or the current one.
    case send(String, to: String?)
    /// Make this bot the current one ("switch to Atlas", or "tell Atlas" with nothing after).
    case switchBot(String)
    /// Answer the pending ask.
    case answer(AskAnswer)
    /// The person picked an option number the pending ask doesn't have ("option seven" of three), counted from one.
    case noSuchOption(Int)
    /// Send what the glasses see to a lead, with the person's words about it if they said any.
    case snapshot(caption: String?, to: String?)
    /// Say the last reply again.
    case repeatLast
    /// Say what is running.
    case status
    /// Stop: drop what was being said or heard.
    case cancel
}
