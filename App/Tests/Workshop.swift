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

    static let inventory = ProjectRef(machineId: "workshop", projectId: "inventory")
    static let support = ProjectRef(machineId: "workshop", projectId: "support")
    static let storefront = ProjectRef(machineId: "workshop", projectId: "storefront")
    static let warehouse = ProjectRef(machineId: "workshop", projectId: "warehouse")
    static let docs = ProjectRef(machineId: "workshop", projectId: "docs")

    static let reply = """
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

    /// With `asking`, docs' lead waits for an answer in the person's own words, or in those of the one it is `askedOf`.
    init(glasses: GlassesLink, voice: VoiceLink, quiet: Bool = false, asking: String? = nil, askedOf: String? = nil, command: [String] = Workshop.command, current: ProjectRef? = nil, options: [String] = ["Only the two warehouses in the north", "All five regions, three at a time", "All five regions at once", "Skip tonight and run it tomorrow"]) throws {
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
        let history = try JSONSerialization.data(withJSONObject: chats)
        hub = FakeHub { tool, input in
            guard case .object(let fields) = input else { return nil }
            switch tool {
            case "chat_history":
                guard case .object(let ref)? = fields["projectRef"], case .string(let id)? = ref["projectId"],
                      let chats = try? JSONSerialization.jsonObject(with: history) as? [String: Any] else { return nil }
                return ["messages": chats[id] ?? [], "moreBefore": false, "moreAfter": false, "state": Self.state(id, quiet: quiet, needing: needing)]
            case "approval_answer": return [String: Any]()
            case "chat_send":
                guard case .object(let ref)? = fields["projectRef"], case .string(let id)? = ref["projectId"], case .string(let text)? = fields["text"] else { return nil }
                var sent = Self.message("sent-\(text.count)", in: id, at: 90, text)
                sent["author"] = "human"
                return ["message": sent]
            default: return nil
            }
        }
        workspace = Workspace(paired: PairedWorkspace(hub: "http://workshop:4790", key: "fld_example_key", hubName: "Workshop"), hub: hub)
        let titles = ["inventory": "inventory", "support": "customer-support-automation-europe", "storefront": "storefront", "warehouse": "data-warehouse", "docs": "docs"]
        let snapshot: [String: Any] = [
            "t": "snapshot", "cursor": 1,
            "projects": titles.map { ["machineId": "workshop", "projectId": $0, "title": $1, "lastActivityAt": "2026-10-28T09:00:00Z", "workspaceRoot": "/srv/\($0)"] },
            "chats": titles.keys.map { Self.state($0, quiet: quiet, needing: needing) },
        ]
        workspace.apply(.snapshot(try JSONDecoder().decode(FleetSnapshot.self, from: JSONSerialization.data(withJSONObject: snapshot))))
        workspace.apply(.phase(.live))
        model = AppModel(store: MemoryCredentialStore(), glasses: glasses, voice: voice)
        if let current { model.path = [current] }
        handsFree = HandsFree(model: model, workspace: workspace)
        workspace.onLeadMessage = { [handsFree] bot, message in handsFree.announce(message, from: bot) }
    }

    /// A lead's message arrives live.
    func arrives(_ id: String, in bot: String, _ text: String, options: [String]? = nil) throws {
        let parts = options.map { [["start": 0, "end": text.utf16.count, "block": ["v": 1, "kind": "ask", "question": text, "options": $0]] as [String: Any]] }
        let event: [String: Any] = ["seq": 70, "type": "chat.message", "at": "2026-10-28T12:05:00Z", "data": [
            "projectRef": ["machineId": "workshop", "projectId": bot], "messageId": id, "seq": 50, "author": "lead", "state": "final",
            "message": Self.message(id, in: bot, at: 50, text, parts: parts),
        ]]
        workspace.apply(.event(try JSONDecoder().decode(HubEvent.self, from: JSONSerialization.data(withJSONObject: event))))
    }

    nonisolated private static func message(_ id: String, in bot: String, at seq: Int, _ text: String, parts: [[String: Any]]? = nil, item: [String: Any]? = nil, for person: String? = nil) -> [String: Any] {
        var message: [String: Any] = ["messageId": id, "projectRef": ["machineId": "workshop", "projectId": bot], "seq": seq, "author": "lead", "state": "final", "text": text, "createdAt": "2026-10-28T12:0\(seq % 10):00Z"]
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
@MainActor func eventually(_ what: Comment, _ isSo: () -> Bool) async throws {
    for _ in 0..<1500 where !isSo() { try await Task.sleep(for: .milliseconds(10)) }
    try #require(isSo(), what)
}
