import Foundation

// The calls' inputs and outputs this app uses, as the workspace's contracts name them.

struct ChatHistoryInput: Encodable {
    let projectRef: ProjectRef
    var before: Int?
    var after: Int?
    var limit: Int?
    /// Only what waits on a person: open cards and unanswered questions, however far back.
    var waiting: Bool?
}

struct ChatHistoryOutput: Decodable {
    let messages: [ChatMessage]
    let moreBefore: Bool
    let state: ProjectChatState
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
    let message: ChatMessage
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

/// The largest piece `attachment_part` and `attachment_put` take in one call (`ATTACHMENT_PART_BYTES`).
public let attachmentPartBytes = 524_288
/// The largest file `attachment_put` takes (`ATTACHMENT_MAX_BYTES`).
public let attachmentMaxBytes = 26_214_400
