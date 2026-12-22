import FleetdKit
import Foundation
import Testing
@testable import FleetdGlasses

/// The hands-free loop against a workspace answered by the test (FleetdKit's fixtures: inventory waits on the person
/// with "How big should the dev block be?", Lean or Full), with glasses and a voice that hear what the row says.
@MainActor @Suite struct HandsFreeTests {
    struct Row {
        let name: String
        /// A lead's reply on the glasses as the person talks: it holds the display a few seconds.
        let replyShown: Bool
        let said: String
        /// The answer waiting for the person's yes, if any.
        let confirming: String?
        /// The words sent to the lead at once, if any.
        let sent: String?
        /// The words sent to the lead once the person says yes, if any.
        var afterYes: String? = nil
        /// What inventory has waiting as the person talks.
        var waits: Waits = .question
        /// The lead asks something new between the prompt and the yes: the yes then asks again, once.
        var askedAgain: String? = nil
    }

    enum Waits {
        /// The dev block's question, and the deploy's approval.
        case question
        /// Only the deploy's approval: a message doesn't decide that.
        case approvalOnly
        /// Unknown: the read of what waits behind the chat failed.
        case unread
    }

    @Test(arguments: [
        Row(name: "an option of the ask on the display waits for a yes", replyShown: false, said: "Option two", confirming: "Full", sent: nil),
        Row(name: "an option of the ask waiting while a reply holds the display still answers it", replyShown: true, said: "Option two", confirming: "Full", sent: nil),
        Row(name: "anything else would close the ask, so it waits for a yes", replyShown: true, said: "How's the build going", confirming: "“How's the build going”\nThis answers its question.", sent: nil, afterYes: "How's the build going"),
        Row(name: "words that match no option clearly wait for a yes too", replyShown: false, said: "Run one", confirming: "“Run one”\nThis answers its question.", sent: nil, afterYes: "Run one"),
        Row(name: "with only an approval waiting a message goes at once", replyShown: false, said: "Deny the deploy", confirming: nil, sent: "Deny the deploy", waits: .approvalOnly),
        Row(name: "while what waits is unknown a message waits for a yes", replyShown: false, said: "Run one", confirming: "“Run one”\nIt may have a question waiting: this would answer it.", sent: nil, afterYes: "Run one", waits: .unread),
        Row(name: "a message come since the prompt while what waits is unknown asks again too", replyShown: false, said: "Run one", confirming: "“Run one”\nIt may have a question waiting: this would answer it.", sent: nil, afterYes: "Run one", waits: .unread, askedAgain: "“Run one”\nIt may have a question waiting: this would answer it."),
        Row(name: "a question come since the prompt is asked about before anything goes", replyShown: false, said: "Run one", confirming: "“Run one”\nThis answers its question.", sent: nil, afterYes: "Run one", askedAgain: "“Run one”\nThis answers its 2 questions."),
    ])
    func aSpokenAnswerIsForTheAskWaitingNow(row: Row) async throws {
        let hub = FakeHub()
        let workspace = Workspace(paired: PairedWorkspace(hub: "http://devbox:4790", key: "fld_example_key", hubName: "Acme"), hub: hub)
        workspace.apply(.snapshot(try JSONDecoder().decode(FleetSnapshot.self, from: fixture("snapshot"))))
        // The page, then what waits behind it.
        let history = try row.waits == .approvalOnly ? fixture("chat_history", without: ["m2", "m5"]) : fixture("chat_history")
        hub.answer("chat_history", history)
        if row.waits != .unread { hub.answer("chat_history", history) }
        await workspace.open(inventory)

        let glasses = FakeGlasses()
        let voice = FakeVoice(said: row.said)
        let model = AppModel(store: NoStore(), glasses: glasses, voice: voice)
        model.path = [inventory]
        let handsFree = HandsFree(model: model, workspace: workspace)
        // As the app does when it lets a loop go: its delayed work stops before the model it points at is gone.
        defer { handsFree.close() }
        let bot = try #require(workspace.bot(inventory))
        if row.replyShown {
            let reply = try #require(workspace.chats[inventory]?.messages.first { $0.messageId == "m3" })
            handsFree.announce(reply, from: bot)
        }
        handsFree.entered(inventory)
        if row.waits == .question {
            #expect(glasses.shown?.body == (row.replyShown ? "Here is the chart." : "How big should the dev block be?"), "\(row.name)")
        }

        handsFree.talk()
        for _ in 0..<200 where handsFree.pending == nil && hub.calls("chat_send").isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(handsFree.pending?.detail == row.confirming, "\(row.name)")
        func sent() -> [String?] {
            hub.calls("chat_send").map { call -> String? in
                guard case .object(let input) = call, case .string(let text) = input["text"] else { return nil }
                return text
            }
        }
        #expect(sent() == (row.sent.map { [$0] } ?? []), "\(row.name)")

        if let askedAgain = row.askedAgain {
            workspace.apply(.event(try JSONDecoder().decode(HubEvent.self, from: Data(newQuestion.utf8))))
            await handsFree.confirm()
            #expect(sent().isEmpty, "\(row.name)")
            #expect(handsFree.pending?.detail == askedAgain, "\(row.name)")
        }
        if let afterYes = row.afterYes {
            await handsFree.confirm()
            #expect(sent() == [afterYes], "\(row.name)")
        }
    }
}

private let inventory = ProjectRef(machineId: "devbox", projectId: "inventory")

private final class Marker {}

/// Inventory's lead asks a second question, live.
private let newQuestion = #"""
{"seq":70,"type":"chat.message","at":"2026-10-28T12:05:00Z","data":{"projectRef":{"machineId":"devbox","projectId":"inventory"},"messageId":"m9","seq":8,"author":"lead","state":"final","message":{"messageId":"m9","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":8,"author":"lead","state":"final","text":"Which shelf first?","createdAt":"2026-10-28T12:05:00Z","parts":[{"start":0,"end":18,"block":{"v":1,"kind":"ask","question":"Which shelf first?","options":["Top","Bottom"]}}]}}}
"""#

/// A fixture with some of its messages left out.
private func fixture(_ name: String, without ids: Set<String>) throws -> Data {
    var json = try #require(try JSONSerialization.jsonObject(with: fixture(name)) as? [String: Any])
    let messages = try #require(json["messages"] as? [[String: Any]])
    json["messages"] = messages.filter { !ids.contains($0["messageId"] as? String ?? "") }
    return try JSONSerialization.data(withJSONObject: json)
}

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle(for: Marker.self).url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

/// The hub's calls, answered by the test in order, each recorded with its input.
private final class FakeHub: HubCalling, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [(tool: String, input: JSONValue)] = []
    private var answers: [String: [JSONValue]] = [:]

    func answer(_ tool: String, _ data: Data) {
        let value = try! JSONDecoder().decode(JSONValue.self, from: data)
        lock.withLock { answers[tool, default: []].append(value) }
    }

    func calls(_ tool: String) -> [JSONValue] {
        lock.withLock { recorded.filter { $0.tool == tool }.map(\.input) }
    }

    func call(_ tool: String, _ input: JSONValue, timeout: Duration) async -> Result<JSONValue, HubError> {
        lock.withLock {
            recorded.append((tool, input))
            guard var queue = answers[tool], !queue.isEmpty else {
                return .failure(HubError(code: "unexpected", message: "The test didn't expect \(tool)."))
            }
            let next = queue.removeFirst()
            answers[tool] = queue
            return .success(next)
        }
    }

    func watchChat(_ project: ProjectRef?) async {}
    func resync() async {}
}

private struct NoStore: CredentialStore {
    func load() -> PairedWorkspace? { nil }
    func save(_ paired: PairedWorkspace) throws {}
    func clear() {}
}

/// Connected glasses with a display: what they show is kept.
@MainActor private final class FakeGlasses: GlassesLink {
    var status: GlassesStatus { .connected(name: "Test glasses", battery: nil) }
    private(set) var shown: GlassesCard?
    var isSimulated: Bool { true }
    var hasDisplay: Bool { true }
    var onInput: ((GlassesInput) -> Void)?
    func connect() async {}
    func show(_ card: GlassesCard) { shown = card }
    func capturePhoto() async throws -> Data? { nil }
    func handle(_ url: URL) async -> Bool { false }
}

/// Hears `said`, once.
@MainActor private final class FakeVoice: VoiceLink {
    private let said: String
    init(said: String) { self.said = said }
    var isAvailable: Bool { true }
    var isListening: Bool { false }
    func listen(hints: [String], heard: @escaping @MainActor (String) -> Void) async throws -> String? {
        heard(said)
        return said
    }
    func stopListening() {}
    func speak(_ text: String) {}
    func say(_ line: String) {}
    func repeatLast() -> Bool { false }
    func hush() {}
    func forget() {}
}
