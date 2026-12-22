import Foundation

// The workspace's wire types, as the fleetd phone app reads them (fleetd's app/desktop/src/shared/contracts). Only
// the fields this app uses are decoded; the rest is ignored, and every enum-like string keeps values a newer
// workspace may send.

/// One bot: a project on a machine. Its chat and its lead are keyed by this pair.
public struct ProjectRef: Codable, Hashable, Sendable {
    public let machineId: String
    public let projectId: String

    public init(machineId: String, projectId: String) {
        self.machineId = machineId
        self.projectId = projectId
    }
}

/// A project as the snapshot lists it (`ProjectSummary`).
public struct ProjectSummary: Decodable, Sendable, Equatable {
    public let machineId: String
    public let projectId: String
    public let title: String
    public let lastActivityAt: String
    public let archivedAt: String?
    public let avatarColor: String?

    public var ref: ProjectRef { ProjectRef(machineId: machineId, projectId: projectId) }
}

/// A one-line status the lead keeps under the bot's name.
public struct ChatStatusLine: Codable, Sendable, Equatable {
    public let at: String
    public let line: String
}

/// An inline item still open in a chat (an approval, a secret request), however far back.
public struct ChatOpenItem: Codable, Sendable, Equatable {
    public let kind: String
    public let messageId: String

    /// A sign-in, a code or another secret. The hub lists it so, an approval, or a memory line held for an admin; a
    /// kind newer than this app counts as one, as a needless yes is the smaller mistake.
    var isRequest: Bool { !["command_approval", "memory_hold"].contains(kind) }
}

/// A bot's chat at a glance (`ProjectChatState`, also the `chat.waiting` event's data).
public struct ProjectChatState: Codable, Sendable, Equatable {
    public let projectRef: ProjectRef
    public let lastSeq: Int
    public let lastMessageAt: String?
    public let leadWorking: Bool
    public let needsYou: Bool
    public let leadAsleep: Bool?
    public let status: ChatStatusLine?
    public let openItems: [ChatOpenItem]?
    /// Who what waits is for, when `needsYou`: absent, it waits on everyone.
    public let needsYouFor: [String]?

    public init(projectRef: ProjectRef, lastSeq: Int, lastMessageAt: String? = nil, leadWorking: Bool = false, needsYou: Bool = false, leadAsleep: Bool? = nil, status: ChatStatusLine? = nil, openItems: [ChatOpenItem]? = nil, needsYouFor: [String]? = nil) {
        self.projectRef = projectRef
        self.lastSeq = lastSeq
        self.lastMessageAt = lastMessageAt
        self.leadWorking = leadWorking
        self.needsYou = needsYou
        self.leadAsleep = leadAsleep
        self.status = status
        self.openItems = openItems
        self.needsYouFor = needsYouFor
    }

    /// Whether the lead waits on this person (`me`, hub_info's): it needs someone, and them among those it is for, or
    /// no one in particular, or who they are isn't known yet (the phone app's waitsOnMe).
    public func waitsOn(_ me: String?) -> Bool {
        guard needsYou else { return false }
        guard let needsYouFor, let me else { return true }
        return needsYouFor.contains(me)
    }
}

/// What the hub sends right after `ready` and on `snapshot`: everything up to `cursor` (`FleetStatus`).
public struct FleetSnapshot: Decodable, Sendable {
    public let cursor: Int
    public let projects: [ProjectSummary]
    public let chats: [ProjectChatState]?
}

/// One event of the hub's stream. `data` stays raw: each type reads its own.
public struct HubEvent: Decodable, Sendable {
    public let seq: Int
    public let type: String
    public let at: String
    public let machineId: String?
    public let projectId: String?
    public let summary: String?
    public let data: JSONValue?
}

/// Streamed words of the open chat's lead message. `offset` is in UTF-16 units, as the hub counts.
public struct ChatDelta: Decodable, Sendable, Equatable {
    public let projectRef: ProjectRef
    public let messageId: String
    public let offset: Int
    public let append: String
    public let seq: Int
}

public struct PersonRef: Codable, Sendable, Equatable {
    public let personId: String
    public let name: String
}

/// A file on a message: its bytes come from `attachment_get`.
public struct AttachmentRef: Codable, Sendable, Equatable {
    public let attachmentId: String
    public let name: String
    public let mime: String
    public let bytes: Int
    public let width: Int?
    public let height: Int?

    public init(attachmentId: String, name: String, mime: String, bytes: Int, width: Int? = nil, height: Int? = nil) {
        self.attachmentId = attachmentId
        self.name = name
        self.mime = mime
        self.bytes = bytes
        self.width = width
        self.height = height
    }

    public var isImage: Bool { mime.hasPrefix("image/") }
}

/// The bubble a person's message answers: a lead message and the bubble's index in its `parts`.
public struct ChatReplyTo: Codable, Hashable, Sendable {
    public let messageId: String
    public let part: Int

    public init(messageId: String, part: Int) {
        self.messageId = messageId
        self.part = part
    }
}

/// One bubble of a lead message: `text[start..<end]` in UTF-16 units, or a block.
public struct ChatPart: Decodable, Sendable, Equatable {
    public let start: Int
    public let end: Int
    public let block: ChatBlock?
    public let dismissed: Bool?
    /// `ask` when the lead wants an answer to this bubble in words (a question without buttons), `info` when not.
    public let reply: String?
}

/// A report an agent just published, on the system line that says so. One that can't be read has no `ref`, and never
/// fails its message.
public struct PublishedReport: Decodable, Sendable, Equatable {
    public let ref: ReportRef?

    private struct Wire: Decodable {
        let name: String
        let version: Int?
        let title: String?
    }

    public init(_ ref: ReportRef) { self.ref = ref }

    public init(from decoder: Decoder) throws {
        ref = (try? Wire(from: decoder)).map { ReportRef(name: $0.name, version: $0.version, title: $0.title) }
    }
}

/// A risky step waiting on a person: Approve or Deny with `approval_answer` (`CommandApprovalItem`).
public struct CommandApproval: Decodable, Sendable, Equatable {
    public let requestId: String
    public let state: String
    /// Where it runs, or the machine of the session that asks.
    public let machineId: String?
    public let gated: Gated?
    public let taskGated: TaskGated?
    public let permission: Permission?
    public let purchase: Purchase?
    public let secureInput: SecureInput?
    public let note: String?

    public struct Gated: Decodable, Sendable, Equatable {
        public let argv: [String]
        public let reason: String
        public let cwd: String?
    }

    public struct TaskGated: Decodable, Sendable, Equatable {
        public let argv: [String]
        public let reason: String
        public let confirmationId: String
        public let machineName: String
        public let cwd: String?
    }

    public struct Permission: Decodable, Sendable, Equatable {
        public let toolName: String
        public let summary: String
        public let site: String?
        /// The tool's input exactly as it runs once approved.
        public let input: JSONValue?
        /// An integration's own account of who it reaches and what it says or changes: this app doesn't draw it.
        public let preview: JSONValue?
    }

    public struct Purchase: Decodable, Sendable, Equatable {
        public struct Shop: Decodable, Sendable, Equatable { public let name: String }
        public let shop: Shop
    }

    public struct SecureInput: Decodable, Sendable, Equatable {
        public let label: String
        public let why: String
    }

    public var isOpen: Bool { state == "open" }

    /// What it asks, in one line.
    public var title: String {
        if let gated { return gated.reason }
        if let taskGated { return taskGated.reason }
        if let permission { return permission.site.map { "Open \($0)" } ?? permission.summary }
        if let purchase { return "Buy from \(purchase.shop.name)" }
        if let secureInput { return secureInput.why }
        return "Approve this step"
    }

    /// Exactly what runs, whole: a command, or a tool with its input.
    public var command: String? {
        if let argv = gated?.argv ?? taskGated?.argv { return argv.map(Self.quoted).joined(separator: " ") }
        if let permission, permission.site == nil {
            guard let input = permission.input else { return "\(permission.toolName): \(permission.summary)" }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let json = (try? encoder.encode(input)).map { String(decoding: $0, as: UTF8.self) } ?? permission.summary
            return "\(permission.toolName)\n\(json)"
        }
        return nil
    }

    /// One argument as a shell reads it back: quoted when it holds a space or anything a shell treats specially.
    static func quoted(_ arg: String) -> String {
        if !arg.isEmpty, arg.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_@%+=:,./-".contains($0)) }) { return arg }
        return "'" + arg.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// Where it runs: the linked computer and the folder, when the request names them.
    public var place: String? {
        if let taskGated {
            return taskGated.cwd.map { "On \(taskGated.machineName), in \($0)" } ?? "On \(taskGated.machineName)"
        }
        guard gated != nil, let machineId else { return nil }
        return gated?.cwd.map { "On \(machineId), in \($0)" } ?? "On \(machineId)"
    }

    /// Whether this app shows all an approval rests on (what runs, and where): a command, a site, or a tool's input.
    /// An integration's preview, a purchase, a secure input, or a kind this app doesn't know is approved in the fleetd
    /// app, which shows it whole; here it can only be denied.
    public var approvableHere: Bool {
        if gated != nil { return true }
        if let taskGated { return taskGated.cwd != nil }
        if let permission { return permission.preview == nil }
        return false
    }
}

/// What a chat carries inline instead of words.
public enum ChatInlineItem: Decodable, Sendable, Equatable {
    case approval(CommandApproval)
    /// A sign-in, a code or another secret: only the fleetd app takes it.
    case secret(Handoff)
    case other(kind: String)

    private enum Keys: String, CodingKey { case kind }

    public init(from decoder: Decoder) throws {
        let kind = (try? decoder.container(keyedBy: Keys.self).decode(String.self, forKey: .kind)) ?? ""
        self = switch kind {
        case "command_approval": .approval(try CommandApproval(from: decoder))
        case "secret_request": .secret(Handoff(secret: try JSONValue(from: decoder)))
        default: .other(kind: kind)
        }
    }
}

/// One message of a bot's chat.
public struct ChatMessage: Decodable, Sendable, Equatable, Identifiable {
    public let messageId: String
    public let projectRef: ProjectRef
    public let seq: Int
    /// `human`, `lead`, `agent` or `system` (or a newer hub's).
    public let author: String
    public let state: String
    public var text: String
    public let createdAt: String
    public let parts: [ChatPart]?
    public let attachments: [AttachmentRef]?
    public let item: ChatInlineItem?
    /// A system line's report: shown as a card that opens it.
    public let artifact: PublishedReport?
    /// An import from 1Password a lead proposes: no question, whatever its words.
    public let vaultImport: VaultImport?
    public let replyTo: ChatReplyTo?
    public let clientRequestId: String?
    public let person: PersonRef?
    /// A lead message: who it is for (an ask only that person answers).
    public let `for`: PersonRef?
    /// A message from before the chat existed.
    public let history: String?
    /// A person's message not yet delivered: the machine it waits on to come back online.
    public let waitingOn: String?

    public var id: String { messageId }
    public var isFinal: Bool { state != "streaming" }
    public var date: Date? { Timestamp.date(createdAt) }
    /// The `clientRequestId` this device sent it with: the hub gives it back as `<key id>:<id>`.
    public var sentAs: String? { clientRequestId.map { id in id.firstIndex(of: ":").map { String(id[id.index(after: $0)...]) } ?? id } }

    public init(messageId: String, projectRef: ProjectRef, seq: Int, author: String, state: String = "final", text: String, createdAt: String, parts: [ChatPart]? = nil, attachments: [AttachmentRef]? = nil, item: ChatInlineItem? = nil, replyTo: ChatReplyTo? = nil, clientRequestId: String? = nil, person: PersonRef? = nil, for forPerson: PersonRef? = nil, history: String? = nil, waitingOn: String? = nil, artifact: PublishedReport? = nil, vaultImport: VaultImport? = nil) {
        self.messageId = messageId
        self.projectRef = projectRef
        self.seq = seq
        self.author = author
        self.state = state
        self.text = text
        self.createdAt = createdAt
        self.parts = parts
        self.attachments = attachments
        self.item = item
        self.artifact = artifact
        self.vaultImport = vaultImport
        self.replyTo = replyTo
        self.clientRequestId = clientRequestId
        self.person = person
        self.for = forPerson
        self.history = history
        self.waitingOn = waitingOn
    }
}

/// `chat.message`'s data. `message` is absent when the whole message was over the event's 2 KB.
public struct ChatMessageEventData: Decodable, Sendable {
    public let projectRef: ProjectRef
    public let messageId: String
    public let seq: Int
    public let author: String
    public let state: String
    let whole: HubMessage?
    public var message: ChatMessage? { whole?.message }

    private enum CodingKeys: String, CodingKey { case projectRef, messageId, seq, author, state, whole = "message" }
}

/// A refusal or failure from the hub, in its own words.
public struct HubError: Error, Codable, Sendable, Equatable, LocalizedError {
    public let code: String
    public let message: String
    public let fix: String?

    public init(code: String, message: String, fix: String? = nil) {
        self.code = code
        self.message = message
        self.fix = fix
    }

    public var errorDescription: String? { message }
    public var recoverySuggestion: String? { fix }
}

/// The hub's timestamps: RFC 3339, with or without fractions of a second.
public enum Timestamp {
    public static func date(_ text: String) -> Date? {
        if let date = try? Date(text, strategy: .iso8601) { return date }
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)
    }

    static func string(_ date: Date) -> String { Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date) }
}
