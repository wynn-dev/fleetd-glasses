import Foundation

/// Something a lead waits on the person for: a question with buttons, or an approval.
public struct OpenAsk: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Answered by a chat reply to its bubble whose text is one of `options`.
        case question(options: [String])
        /// Answered with Approve or Deny (`approval_answer`).
        case approval(CommandApproval)
    }

    public let project: ProjectRef
    public let messageId: String
    /// The bubble's index in the message's `parts` (0 for an approval).
    public let part: Int
    public let question: String
    public let kind: Kind
    /// The person it is for, when the lead named one: only they answer it.
    public let `for`: PersonRef?
    /// When the lead asked: the oldest is answered first.
    public var createdAt: String = ""

    public var id: String { "\(messageId)#\(part)" }

    /// Whether this person (`me`, hub_info's) answers it: it names no one, or them. One that names someone is no
    /// one's here until who this person is is known.
    public func isFor(_ me: String?) -> Bool {
        guard let person = self.for else { return true }
        return person.personId == me
    }

    public var options: [String] {
        switch kind {
        case .question(let options): options
        case .approval: ["Approve", "Deny"]
        }
    }
}

public enum OpenAsks {
    /// The asks still waiting in a chat's messages (oldest first), as the phone app reads them (chatView.ts
    /// openAskParts): a question card stays open until the person replies to its bubble, or writes anything not
    /// replying to a bubble (only the person it is for, when it names one); a dismissed card is closed. An approval
    /// stays open while its item's state is `open`.
    public static func find(in messages: [ChatMessage]) -> [OpenAsk] {
        var open: [String: (ask: [Int: OpenAsk], owner: String?, seq: Int)] = [:]
        var approvals: [(seq: Int, ask: OpenAsk)] = []
        for message in messages.sorted(by: { $0.seq < $1.seq }) where message.history == nil {
            if case .approval(let approval)? = message.item, approval.isOpen {
                approvals.append((message.seq, OpenAsk(project: message.projectRef, messageId: message.messageId, part: 0, question: approval.title, kind: .approval(approval), for: message.for, createdAt: message.createdAt)))
            }
            if message.author == "human" {
                if let target = message.replyTo {
                    open[target.messageId]?.ask.removeValue(forKey: target.part)
                } else {
                    for (id, entry) in open where entry.owner == nil || entry.owner == message.person?.personId {
                        open.removeValue(forKey: id)
                    }
                }
            } else if message.author == "lead", message.isFinal {
                for (index, part) in (message.parts ?? []).enumerated() {
                    guard case .ask(let question, let options)? = part.block, part.dismissed != true else { continue }
                    var entry = open[message.messageId] ?? ([:], message.for?.personId, message.seq)
                    entry.ask[index] = OpenAsk(project: message.projectRef, messageId: message.messageId, part: index, question: question, kind: .question(options: options), for: message.for, createdAt: message.createdAt)
                    open[message.messageId] = entry
                }
            }
        }
        let questions = open.values.flatMap { entry in entry.ask.values.map { (entry.seq, $0) } }
        return (questions + approvals.map { ($0.seq, $0.ask) })
            .sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1.part < $1.1.part }
            .map(\.1)
    }

    /// The sign-ins, codes and imports still open: only the fleetd app takes them.
    public static func requests(_ messages: [ChatMessage]) -> [ChatMessage] {
        messages.filter { $0.handoff?.isOpen == true }
    }

    /// The lead's messages asking for an answer in the person's own words, still unanswered, oldest first: a reply to
    /// the bubble answers it, and so does anything written after it that replies to no bubble (by the person it is
    /// for, when it names one). As the hub counts them, a plain question is one too, without the lead's mark.
    public static func inWords(_ messages: [ChatMessage]) -> [ChatMessage] {
        let messages = messages.sorted { $0.seq < $1.seq }
        return messages.enumerated().filter { at, message in
            var open = message.questionsInWords
            for reply in messages[at...] where !open.isEmpty && reply.author == "human" && reply.history == nil {
                if let target = reply.replyTo {
                    if target.messageId == message.messageId { open.remove(target.part) }
                } else if message.for == nil || message.for?.personId == reply.person?.personId {
                    open = []
                }
            }
            return !open.isEmpty
        }.map(\.element)
    }
}

extension ChatMessage {
    /// A text bubble's words: `text[start..<end]` in UTF-16 units, as the hub counts them.
    public func words(of part: ChatPart) -> String {
        let utf16 = text.utf16
        let start = utf16.index(utf16.startIndex, offsetBy: max(0, min(part.start, utf16.count)))
        let end = utf16.index(utf16.startIndex, offsetBy: max(part.start, min(part.end, utf16.count)))
        return String(text[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A lead message that asks the person something to answer in their own words: a bubble marked `reply: ask`.
    public var asksForReply: Bool {
        author == "lead" && isFinal && handoff == nil && parts?.contains { $0.reply == "ask" && $0.block == nil } == true
    }

    /// The bubbles that ask something to answer in words: those marked so, or else with a question mark after a word.
    /// None beside a card with options, which is what's asked then.
    var questionsInWords: Set<Int> {
        guard author == "lead", isFinal, history == nil, item == nil, vaultImport == nil else { return [] }
        func asks(_ words: String) -> Bool { words.contains(/\?+["'”’)\]*_`]*(\s|$)/) }
        guard let parts, !parts.isEmpty else { return asks(text) ? [0] : [] }
        if parts.contains(where: { if case .ask? = $0.block { true } else { false } }) { return [] }
        return Set(parts.indices.filter { parts[$0].block == nil && parts[$0].reply != "info" && (parts[$0].reply == "ask" || asks(words(of: parts[$0]))) })
    }

    /// What it says, as bubbles: words, cards and pictures, in order. While it streams its text is split as the hub will
    /// (`Streamed`); without parts it is one bubble, a reply's its own words, its quote shown apart (`reply`). Pictures in
    /// a row are one bubble. What only the fleetd app may take is said in one, while it is open.
    public var bubbles: [Bubble] {
        if let handoff { return handoff.isOpen ? [.words(handoff.words, part: 0)] : [] }
        var out: [Bubble] = []
        func add(_ picture: Picture, part: Int?) {
            if case .image(let before, let first)? = out.last { out[out.count - 1] = .image(before + [picture], part: first) } else { out.append(.image([picture], part: part)) }
        }
        var shown: Set<String> = []
        if let parts, !parts.isEmpty, isFinal {
            for (index, part) in parts.enumerated() {
                switch part.block {
                case nil:
                    let words = words(of: part)
                    if !words.isEmpty { out.append(.words(words, part: index)) }
                case .ask(let question, let options)?:
                    out.append(.ask(question: question, options: options, part: index, dismissed: part.dismissed == true))
                case .image(let picture)?:
                    shown.insert(picture.attachmentId)
                    add(picture, part: index)
                case .card(let card)?:
                    if case .file(let file) = card { shown.insert(file.attachmentId) }
                    if case .clip(let clip) = card { shown.insert(clip.attachmentId) }
                    out.append(.card(card, part: index))
                }
            }
        } else if !isFinal {
            for (index, words) in Streamed.bubbles(of: Self.unmarked(text)).enumerated() where !words.isEmpty { out.append(.words(words, part: index)) }
        } else {
            let words = ownWords.trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty { out.append(.words(words, part: 0)) }
        }
        for attachment in attachments ?? [] where !shown.contains(attachment.attachmentId) {
            if attachment.isImage { add(Picture(attachment), part: nil) } else { out.append(.file(attachment)) }
        }
        return out
    }

    /// The words of the bubble still being written, with the space after them that the split takes off, which tells a
    /// line that is whole. `nil` for a bubble that is done: one before it, or any of a finished message.
    public func unfinished(_ words: String) -> String? {
        guard !isFinal else { return nil }
        let end = text.lastIndex { !$0.isWhitespace }.map { text.index(after: $0) } ?? text.startIndex
        return text[..<end].hasSuffix(words) ? words + text[end...] : nil
    }

    /// Streamed words without the `[m12]` marks that open a paragraph, which the final message carries as `answers`.
    public static func unmarked(_ text: String) -> String {
        text.replacing(/(^|\n)([ \t]*)(?:\[m[1-9][0-9]*\][ \t]*,?[ \t]*)+/) { "\($0.output.1)\($0.output.2)" }
    }
}

/// One bubble of a message. `part` is its index in the message's `parts`, which a reply names.
public enum Bubble: Equatable, Sendable {
    case words(String, part: Int)
    case ask(question: String, options: [String], part: Int, dismissed: Bool)
    /// One picture, or several in a row. No part for ones attached after the words.
    case image([Picture], part: Int?)
    /// A file attached after the words.
    case file(AttachmentRef)
    case card(Card, part: Int)

    /// Where it is in its message's `parts`: what a reply names. `nil` for a picture or file sent beside the words.
    public var part: Int? {
        switch self {
        case .words(_, let part), .ask(_, _, let part, _), .card(_, let part): part
        case .image(_, let part): part
        case .file: nil
        }
    }
}
