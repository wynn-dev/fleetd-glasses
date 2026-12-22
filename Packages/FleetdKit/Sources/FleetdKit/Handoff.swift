import CryptoKit
import Foundation

/// Something a lead asks for that only the fleetd app may take: a sign-in, a code, another secret, or an import from
/// 1Password. This app says what is asked and why, and never takes it: nothing written or said here answers it.
public struct Handoff: Equatable, Sendable {
    public struct Thing: Equatable, Sendable {
        public let title: String
        public let detail: String?

        public init(title: String, detail: String? = nil) {
            self.title = title
            self.detail = detail
        }
    }

    /// Where it is finished, said with every one.
    public static let place = "Finish it in the fleetd app."

    public let title: String
    public let why: String?
    /// What an import takes, one each.
    public let things: [Thing]
    /// Whether it still waits: a settled one isn't shown.
    public let isOpen: Bool

    public init(title: String, why: String? = nil, things: [Thing] = [], isOpen: Bool = true) {
        self.title = title
        self.why = why
        self.things = things
        self.isOpen = isOpen
    }

    /// All of it in words, a paragraph each, where it is finished first: a long reason may be cut.
    public var words: String {
        (["\(title). \(Self.place)", why] + things.map { thing in thing.detail.map { "\(thing.title), \($0)" } ?? thing.title })
            .compactMap(\.self).joined(separator: "\n\n")
    }

    /// A sign-in, a code or another secret (`secret_request`). Whatever is missing or new to this app is left out.
    init(secret json: JSONValue) {
        let input = json["secureInput"]
        let site = input?["site"]?["name"]?.line ?? input?["site"]?["domain"]?.line
        let fields: [String]? = input?["signIn"].map { if case .array(let all)? = $0["fields"] { all.compactMap(\.string) } else { [] } }
        let name = json["name"]?.line
        title = if let fields {
            if !fields.isEmpty, fields.allSatisfy({ ["otp", "code"].contains($0) }) {
                site.map { "Code for \($0)" } ?? "Code needed"
            } else {
                site.map { "Sign in to \($0)" } ?? "Sign-in needed"
            }
        } else {
            input?["label"]?.line ?? name.map { "Secret needed: \($0)" } ?? "Secret needed"
        }
        why = input?["why"]?.line ?? json["text"]?.line
        things = []
        isOpen = json["state"]?.string == "open"
    }

    /// An import from 1Password (`vaultImport`).
    init(vaultImport json: JSONValue) {
        title = "Import from 1Password"
        why = json["why"]?.line
        things = if case .array(let items)? = json["items"] {
            items.compactMap { item in
                let kind: String? = switch item["kind"]?.string {
                case "login": "Login"
                case "card": "Card"
                case "address": "Address"
                case "env": "Variable"
                default: nil
                }
                let detail = [kind, item["site"]?.line].compactMap(\.self).joined(separator: " for ")
                return item["title"]?.line.map { Thing(title: $0, detail: detail.isEmpty ? nil : detail) }
            }
        } else { [] }
        isOpen = json["state"]?.string == "open"
    }
}

/// A message's import from 1Password, as the wire has it: it never fails its message.
public struct VaultImport: Decodable, Sendable, Equatable {
    public let handoff: Handoff

    public init(_ handoff: Handoff) { self.handoff = handoff }

    public init(from decoder: Decoder) throws {
        handoff = Handoff(vaultImport: (try? JSONValue(from: decoder)) ?? .null)
    }
}

extension ChatMessage {
    /// What it asks that only the fleetd app may take.
    public var handoff: Handoff? {
        if case .secret(let handoff)? = item { return handoff }
        return vaultImport?.handoff
    }
}

private extension JSONValue {
    /// Its words on one line; nil when there are none.
    var line: String? {
        guard let words = string?.split(whereSeparator: \.isWhitespace).joined(separator: " "), !words.isEmpty else { return nil }
        return words
    }
}

extension PairedWorkspace {
    /// Tells what is kept of this pairing from any other's: two workspaces give the same id to different files.
    public var mark: String {
        SHA256.hash(data: Data("\(hub)\n\(key)".utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}
