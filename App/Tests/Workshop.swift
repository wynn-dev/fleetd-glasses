import FleetdKit
import Foundation
import GlassesKit
import Testing
@testable import FleetdGlasses

/// A made-up workspace with something for every screen: two bots that need the person, two working, two at rest, and
/// words long enough to break a layout.
@MainActor final class Workshop {
    let hub: FakeHub
    let workspace: Workspace
    let model: AppModel
    let handsFree: HandsFree
    /// Numbers what is said as it is said, so the chat keeps its order.
    private let counter = Counter()
    private let snapshot: [String: Any]
    /// The streamed text so far, by message.
    private var written: [String: String] = [:]

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var last = 50
        private var arrived: [String: [JSONValue]] = [:]
        func next() -> Int { lock.withLock { last += 1; return last } }
        /// What arrived live is in the workspace's history from then on.
        func keep(_ message: JSONValue, in bot: String) { lock.withLock { arrived[bot, default: []].append(message) } }
        func kept(in bot: String) -> [Any] {
            lock.withLock { arrived[bot] ?? [] }.compactMap { try? JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }
        }
    }

    static let inventory = ProjectRef(machineId: "workshop", projectId: "inventory")
    static let support = ProjectRef(machineId: "workshop", projectId: "support")
    static let storefront = ProjectRef(machineId: "workshop", projectId: "storefront")
    static let warehouse = ProjectRef(machineId: "workshop", projectId: "warehouse")
    static let docs = ProjectRef(machineId: "workshop", projectId: "docs")

    nonisolated static let reply = """
    I finished the **checkout work**. The page now loads in 1.2 seconds, down from 4.8.

    - Moved the product images to the edge cache
    - Split `payment_form.tsx` out of the first load
    - Dropped two scripts nobody used

    ```sh
    npm run build
    ```

    Tests pass on both browsers. The only thing left is the old coupon box: it still loads the whole promotions table \
    before it draws, so a shopper with a code waits about a second. I can page it, or read the one code they typed. \
    The second is less work and faster, so I'd do that next unless you see a reason to keep the list on screen.
    """
    static let command = ["rsync", "--archive", "--delete", "--exclude", "tmp files", "/srv/warehouse/exports/2026/december/regional-stock-levels-final.csv", "backup-europe:/srv/archive/warehouse/exports/2026/december/", "--log-file", "/var/log/warehouse/rsync-december.log"]

    /// A script handed to a program: its line breaks, indentation and blank line are part of the command.
    static let script = ["python3", "-c", "for shelf in shelves:\n    if shelf.stock  < 4:\n\tshelf.order(quantity=12, supplier=\"north\", note=\"rush\")\n\nprint(done)"]
    static let failure = (1...12).map { "Part \($0) of the message could not be stored on the workshop's disk." }.joined(separator: " ") + " Free some space there, then send it again."

    /// The display redrawn as often as something changes, for a test to follow.
    static let atOnce = HandsFree.Pace(heard: .seconds(1), written: .zero, rest: .zero, stale: .zero)

    /// `older` are docs' messages from before its last, oldest first, read a page of eight at a time. With `asking`, docs' lead waits for an answer in the person's own words, or in those of the one it is `askedOf`.
    init(glasses: GlassesLink, voice: VoiceLink, quiet: Bool = false, asking: String? = nil, askedOf: String? = nil, command: [String] = Workshop.command, current: ProjectRef? = nil, older: [(mine: Bool, text: String)] = [], pace: HandsFree.Pace = Workshop.atOnce, options: [String] = ["Only the two warehouses in the north", "All five regions, three at a time", "All five regions at once", "Skip tonight and run it tomorrow"]) throws {
        let question = "Which regions should the restock job cover tonight?"
        let chats: [String: [[String: Any]]] = [
            "inventory": quiet ? [] : [Self.message("i1", in: "inventory", at: 1, question, parts: [["start": 0, "end": question.utf16.count, "block": ["v": 1, "kind": "ask", "question": question, "options": options]]])],
            "support": quiet ? [] : [Self.message("s1", in: "support", at: 2, "", item: [
                "kind": "command_approval", "requestId": "R1", "machineId": "workshop", "state": "open",
                "gated": ["argv": command, "class": "prod_write", "reason": "Copy December's stock levels to the backup", "cwd": "/srv/warehouse", "timeoutSec": 600],
            ])],
            "storefront": [Self.message("f1", in: "storefront", at: 1, Self.reply)],
            "warehouse": [Self.message("w1", in: "warehouse", at: 1, "Counting shelf 40 of 120.")],
            "docs": [asking.map { Self.message("d1", in: "docs", at: 1, $0, parts: [["start": 0, "end": $0.utf16.count, "reply": "ask"]], for: askedOf) }
                ?? Self.message("d1", in: "docs", at: 1, "The setup guide is up to date.")],
        ]
        let needing = (quiet ? [] : ["inventory", "support"]) + (asking == nil ? [] : ["docs"])
        let back = older.enumerated().map { at, said in
            var message = Self.message("o\(at)", in: "docs", at: at - older.count, said.text)
            if said.mine { message["author"] = "human" }
            return message
        }
        let history = try JSONSerialization.data(withJSONObject: chats)
        let before = try JSONSerialization.data(withJSONObject: back)
        let counter = counter
        hub = FakeHub { tool, input in
            guard case .object(let fields) = input else { return nil }
            switch tool {
            case "chat_history":
                guard case .object(let ref)? = fields["projectRef"], case .string(let id)? = ref["projectId"],
                      let chats = try? JSONSerialization.jsonObject(with: history) as? [String: Any],
                      let older = try? JSONSerialization.jsonObject(with: before) as? [[String: Any]] else { return nil }
                if case .number(let seq)? = fields["before"], fields["waiting"] == nil {
                    let page = older.filter { ($0["seq"] as? Int ?? 0) < Int(seq) }.suffix(8)
                    return ["messages": Array(page), "moreBefore": page.first?["messageId"] as? String != older.first?["messageId"] as? String, "moreAfter": true, "state": Self.state(id, quiet: quiet, needing: needing)]
                }
                var held = (chats[id] as? [Any] ?? []) + counter.kept(in: id)
                // What waits on the person: a question or an open request, never a plain reply.
                if fields["waiting"] != nil {
                    held = held.filter { ($0 as? [String: Any]).map { $0["parts"] != nil || ($0["item"] as? [String: Any])?["state"] as? String == "open" } == true }
                }
                return ["messages": held, "moreBefore": id == "docs" && !older.isEmpty && fields["waiting"] == nil, "moreAfter": false, "state": Self.state(id, quiet: quiet, needing: needing)]
            case "approval_answer": return [String: Any]()
            case "chat_send":
                guard case .object(let ref)? = fields["projectRef"], case .string(let id)? = ref["projectId"], case .string(let text)? = fields["text"] else { return nil }
                let seq = counter.next()
                var sent = Self.message("sent-\(seq)", in: id, at: seq, text)
                sent["author"] = "human"
                if case .string(let request)? = fields["clientRequestId"] { sent["clientRequestId"] = "key_1:\(request)" }
                return ["message": sent]
            default: return nil
            }
        }
        workspace = Workspace(paired: PairedWorkspace(hub: "http://workshop:4790", key: "fld_example_key", hubName: "Workshop"), hub: hub)
        let titles = ["inventory": "inventory", "support": "customer-support-automation-europe", "storefront": "storefront", "warehouse": "data-warehouse", "docs": "docs"]
        snapshot = [
            "t": "snapshot", "cursor": 1,
            "projects": titles.map { ["machineId": "workshop", "projectId": $0, "title": $1, "lastActivityAt": "2026-10-28T09:00:00Z", "workspaceRoot": "/srv/\($0)"] },
            "chats": titles.keys.map { Self.state($0, quiet: quiet, needing: needing) },
        ]
        workspace.apply(.snapshot(try JSONDecoder().decode(FleetSnapshot.self, from: JSONSerialization.data(withJSONObject: snapshot))))
        workspace.apply(.phase(.live))
        model = AppModel(store: MemoryCredentialStore(), glasses: glasses, voice: voice)
        if let current { model.path = [current] }
        handsFree = HandsFree(model: model, workspace: workspace, pace: pace)
        workspace.onLeadMessage = { [handsFree] bot, message in handsFree.announce(message, from: bot) }
    }

    /// A lead's message arrives live, whole; one being written is finished by it.
    func arrives(_ id: String, in bot: String, _ text: String, options: [String]? = nil, item: [String: Any]? = nil) throws {
        let parts = options.map { [["start": 0, "end": text.utf16.count, "block": ["v": 1, "kind": "ask", "question": text, "options": $0]] as [String: Any]] }
        let message = Self.message(id, in: bot, at: counter.next(), text, parts: parts, item: item)
        counter.keep(try JSONDecoder().decode(JSONValue.self, from: JSONSerialization.data(withJSONObject: message)), in: bot)
        try take(message, in: bot, state: "final")
        written[id] = nil
    }

    /// A lead asks for a code only the fleetd app takes, or has it.
    func asksForCode(_ id: String, in bot: String, isOpen: Bool = true) throws {
        try arrives(id, in: bot, "", item: ["kind": "secret_request", "requestId": "R2", "name": "beans", "text": "", "state": isOpen ? "open" : "stored",
                                            "secureInput": ["label": "Code", "why": "To order beans.", "site": ["name": "Bean Supply", "domain": "beans.example"], "signIn": ["fields": ["otp"]]] as [String: Any]])
    }

    /// A lead's message grows to `text`, word by word as it is written.
    func writes(_ id: String, in bot: String, _ text: String) throws {
        if written[id] == nil {
            var message = Self.message(id, in: bot, at: counter.next(), "")
            message["state"] = "streaming"
            try take(message, in: bot, state: "streaming")
        }
        let held = written[id] ?? ""
        written[id] = text
        let delta: [String: Any] = ["projectRef": ["machineId": "workshop", "projectId": bot], "messageId": id, "offset": held.utf16.count, "append": String(text.dropFirst(held.count)), "seq": 0]
        workspace.apply(.chatDelta(try JSONDecoder().decode(ChatDelta.self, from: JSONSerialization.data(withJSONObject: delta))))
    }

    /// The link to the workspace is back: the list of bots comes first.
    func reconnects() throws {
        workspace.apply(.snapshot(try JSONDecoder().decode(FleetSnapshot.self, from: JSONSerialization.data(withJSONObject: snapshot))))
    }

    /// A lead starts or stops working.
    func works(_ bot: String, _ working: Bool = true) throws {
        let state: [String: Any] = ["projectRef": ["machineId": "workshop", "projectId": bot], "lastSeq": 2, "leadWorking": working, "needsYou": false]
        try happens("chat.waiting", state)
    }

    private func take(_ message: [String: Any], in bot: String, state: String) throws {
        try happens("chat.message", [
            "projectRef": ["machineId": "workshop", "projectId": bot], "messageId": message["messageId"]!, "seq": message["seq"]!, "author": "lead", "state": state,
            "message": message,
        ])
    }

    private func happens(_ type: String, _ data: [String: Any]) throws {
        let event: [String: Any] = ["seq": 70, "type": type, "at": "2026-10-28T12:05:00Z", "data": data]
        workspace.apply(.event(try JSONDecoder().decode(HubEvent.self, from: JSONSerialization.data(withJSONObject: event))))
    }

    nonisolated private static func message(_ id: String, in bot: String, at seq: Int, _ text: String, parts: [[String: Any]]? = nil, item: [String: Any]? = nil, for person: String? = nil) -> [String: Any] {
        var message: [String: Any] = ["messageId": id, "projectRef": ["machineId": "workshop", "projectId": bot], "seq": seq, "author": "lead", "state": "final", "text": text, "createdAt": "2026-10-28T12:0\(abs(seq) % 10):00Z"]
        message["parts"] = parts
        message["item"] = item
        message["for"] = person.map { ["personId": $0, "name": "Ana"] }
        return message
    }

    nonisolated private static func state(_ id: String, quiet: Bool, needing: [String]) -> [String: Any] {
        ["projectRef": ["machineId": "workshop", "projectId": id], "lastSeq": 2, "leadWorking": !quiet && ["storefront", "warehouse"].contains(id), "needsYou": needing.contains(id)]
    }
}

/// Waits until something is so, 15 seconds at most: a glasses screen that only updates itself waits 8 for its turn.
@MainActor func eventually(_ what: Comment, at place: SourceLocation = #_sourceLocation, _ isSo: () -> Bool) async throws {
    for _ in 0..<1500 where !isSo() { try await Task.sleep(for: .milliseconds(10)) }
    try #require(isSo(), what, sourceLocation: place)
}
