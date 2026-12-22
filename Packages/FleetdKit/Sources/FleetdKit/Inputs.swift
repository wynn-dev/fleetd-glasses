import Foundation

// The calls' inputs and outputs this app uses, as the workspace's contracts name them.

struct ChatHistoryInput: Encodable {
    let projectRef: ProjectRef
    var before: Int?
    var after: Int?
    /// A page around this message, wherever it is.
    var around: String?
    var limit: Int?
    /// Only what waits on a person: open cards and unanswered questions, however far back.
    var waiting: Bool?
}

/// A message, and all the workspace said of it: kept on the phone as it came, for a newer app to read whole.
struct HubMessage: Decodable, Sendable {
    let message: ChatMessage
    let raw: JSONValue

    init(from decoder: Decoder) throws {
        message = try ChatMessage(from: decoder)
        raw = try JSONValue(from: decoder)
    }

    /// When it last changed.
    static func changed(_ raw: JSONValue) -> Date? {
        (raw["updatedAt"] ?? raw["createdAt"])?.string.flatMap(Timestamp.date)
    }
}

struct ChatHistoryOutput: Decodable {
    let page: [HubMessage]
    let moreBefore: Bool
    let state: ProjectChatState
    var messages: [ChatMessage] { page.map(\.message) }

    private enum CodingKeys: String, CodingKey { case page = "messages", moreBefore, state }

    init(page: [HubMessage], moreBefore: Bool, state: ProjectChatState) {
        (self.page, self.moreBefore, self.state) = (page, moreBefore, state)
    }
}

struct ChatSendInput: Encodable {
    let projectRef: ProjectRef
    let text: String
    let clientRequestId: String
    var attachments: [String]?
    var replyTo: ChatReplyTo?
    /// The phone's time zone: the lead reads each message with the time there.
    var tz: String?
}

struct ChatSendOutput: Decodable {
    let message: HubMessage
    /// Why the lead doesn't have it yet, with the fix.
    let leadWaiting: String?
}

struct ApprovalAnswerInput: Encodable {
    let requestId: String
    let decision: String
    var confirmationId: String?
}

struct ChatAskDismissInput: Encodable {
    let projectRef: ProjectRef
    let messageId: String
    let part: Int
}

struct AttachmentPartInput: Encodable {
    let dataB64: String
    var uploadId: String?
    var offset: Int?
}

struct AttachmentPartOutput: Decodable {
    let uploadId: String
}

struct AttachmentPutInput: Encodable {
    let name: String
    let mime: String
    let dataB64: String
    var uploadId: String?
}

struct AttachmentPutOutput: Decodable {
    let attachmentId: String
    let bytes: Int
}

struct AttachmentGetInput: Encodable {
    let projectRef: ProjectRef
    let attachmentId: String
    var maxSide: Int?
}

struct AttachmentGetOutput: Decodable {
    let dataB64: String
}

struct Ignored: Decodable {}

struct NoInput: Encodable {}

/// `hub_info`'s answer, as far as this app reads it: who this device's person is.
struct HubInfoOutput: Decodable {
    let me: PersonRef?
}

/// The most messages one `chat_history` page holds.
let chatHistoryMost = 100

/// The largest piece `attachment_part` and `attachment_put` take in one call (`ATTACHMENT_PART_BYTES`).
public let attachmentPartBytes = 524_288
/// The largest file `attachment_put` takes (`ATTACHMENT_MAX_BYTES`).
public let attachmentMaxBytes = 26_214_400
