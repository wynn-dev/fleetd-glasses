import Foundation
#if canImport(ImageIO)
import ImageIO
#endif

// What the person writes to a lead: a draft, then a message on its way. Replies are written as the phone app and the
// desktop write them (chatView.ts): the quoted bubble's first line as a Markdown quote, a blank line, then the words;
// `replyTo` names the bubble for the lead.

/// A photo to send with a message.
public struct Photo: Identifiable, Sendable {
    public let id: String
    public let data: Data
    public let name: String
    /// `image/jpeg`, `image/png` or `image/webp`.
    public let mime: String
    /// Its size in pixels, so its bubble has its shape before it is drawn.
    let pixels: (width: Int, height: Int)?

    public init(jpeg data: Data, name: String = "Photo.jpg") {
        self.init(id: UUID().uuidString, data: data, name: name, mime: "image/jpeg")
    }

    init(id: String, data: Data, name: String, mime: String) {
        self.id = id
        self.data = data
        self.name = name
        self.mime = mime
        pixels = Self.pixels(data)
    }

    private static func pixels(_ data: Data) -> (width: Int, height: Int)? {
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height)
        #else
        return nil
        #endif
    }
}

extension Photo: Equatable {
    /// Its bytes never change under an id.
    public static func == (a: Photo, b: Photo) -> Bool { a.id == b.id }
}

/// The lead's bubble a message answers, with the line quoted over it.
public struct Reply: Codable, Hashable, Sendable {
    public let to: ChatReplyTo
    public let quote: String

    public init(to: ChatReplyTo, quote: String) {
        self.to = to
        self.quote = quote
    }

    static let longest = 90

    /// A bubble's first line as plain words: Markdown marks and code blocks out, cut to a line.
    public static func quote(of text: String) -> String {
        let plain = text.replacing(/```[\s\S]*?(?:```|$)/, with: " ")
        for line in plain.split(separator: "\n") {
            let words = line
                .replacing(/^\s{0,3}(?:#{1,6}\s+|>\s?|[-*+]\s+|\d{1,2}[.)]\s+)/, with: "")
                .replacing(/\[([^\]]*)\]\([^)]*\)/) { $0.output.1 }
                .replacing(/[*_~`]/, with: "")
                .trimmingCharacters(in: .whitespaces)
            guard !words.isEmpty else { continue }
            guard words.count > longest else { return words }
            return words.prefix(longest - 1).trimmingCharacters(in: .whitespaces) + "…"
        }
        return ""
    }

    /// The message's text as every client shows it: the quote, then the words.
    func text(with words: String) -> String {
        if quote.isEmpty { return words }
        return words.isEmpty ? "> \(quote)" : "> \(quote)\n\n\(words)"
    }

    /// A sent reply's quote and own words, taken apart again; `nil` when its text opens with no quote of ours.
    static func apart(_ text: String) -> (quote: String, words: String)? {
        guard text.hasPrefix("> ") else { return nil }
        guard let end = text.firstIndex(of: "\n") else { return (String(text.dropFirst(2)), "") }
        let rest = text[end...]
        guard rest.hasPrefix("\n\n") else { return nil }
        let words = rest.dropFirst(2)
        guard !words.hasPrefix(">"), words.contains(where: { !$0.isWhitespace }) else { return nil }
        return (String(text[..<end].dropFirst(2)), String(words))
    }
}

extension ChatMessage {
    /// A reply's quote and the bubble it answers, when the person's message is one that shows it.
    public var reply: Reply? {
        guard author == "human", let replyTo, let quote = Reply.apart(text)?.quote else { return nil }
        return Reply(to: replyTo, quote: quote)
    }

    /// The person's own words, without the quote a reply opens with.
    public var ownWords: String {
        guard author == "human", replyTo != nil, let words = Reply.apart(text)?.words else { return text }
        return words
    }

    /// What it is on screen from the moment it is sent: the same before and after the workspace has it.
    public var rowId: String { sentAs ?? messageId }
}

/// What the person was writing to a bot, kept while they are elsewhere and when the app starts again.
public struct Draft: Equatable, Sendable {
    public var text = ""
    public var photos: [Photo] = []
    public var reply: Reply?

    /// The most files one message carries (`ATTACHMENTS_MAX`).
    public static let mostPhotos = 20

    public init(text: String = "", photos: [Photo] = [], reply: Reply? = nil) {
        self.text = text
        self.photos = photos
        self.reply = reply
    }

    public var isEmpty: Bool { text.isEmpty && photos.isEmpty && reply == nil }
    /// Whether there is something to send: a reply needs words or a photo of its own.
    public var isSendable: Bool { !photos.isEmpty || text.contains { !$0.isWhitespace } }
}

/// A message on its way: shown at once, gone when the workspace's copy arrives.
public struct OutgoingMessage: Identifiable, Equatable, Sendable {
    /// The request's id: sent again with the same one, the workspace keeps one copy.
    public let id: String
    /// The person's words, without the quote.
    public let text: String
    public var photos: [Photo] = []
    public var reply: Reply?
    public var sentAt = Date.now
    /// Why it didn't go: it stays until it is sent again or deleted.
    public var failure: String?
    /// The chat's newest message as it failed, set whenever it has: it stands after that one, before what came since.
    public internal(set) var failedAfter: Int?
    /// Written, or cut off, without a connection: it goes by itself when the workspace is back.
    public var waiting = false
    /// The workspace may have it already (it never answered): asked again, under the same id, on the next connection.
    var unanswered = false
    /// For words from the glasses: the questions and requests open when the person said them, or said yes to them. With
    /// one come since they don't go by themselves. `nil` for what was written on the phone.
    var answering: Set<String>?
    /// Photos the workspace already took, by the photo's id.
    var uploaded: [String: String] = [:]

    public init(id: String, text: String, photos: [Photo] = [], reply: Reply? = nil, sentAt: Date = .now) {
        self.id = id
        self.text = text
        self.photos = photos
        self.reply = reply
        self.sentAt = sentAt
    }

    /// As the thread draws it: what the workspace's copy will look like, under the same `rowId`. Its pictures are this
    /// phone's (`Workspace.heldImage`), by the photos' own ids.
    public func message(in ref: ProjectRef) -> ChatMessage {
        let pictures = photos.map { AttachmentRef(attachmentId: $0.id, name: $0.name, mime: $0.mime, bytes: $0.data.count, width: $0.pixels?.width, height: $0.pixels?.height) }
        return ChatMessage(messageId: id, projectRef: ref, seq: .max, author: "human", text: wire, createdAt: Timestamp.string(sentAt), attachments: pictures.isEmpty ? nil : pictures, replyTo: reply?.to, clientRequestId: id)
    }

    /// Its text as sent.
    var wire: String { reply?.text(with: text) ?? text }
}
