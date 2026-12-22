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
    }

    @Test(arguments: [
        Row(name: "an option of the ask on the display waits for a yes", replyShown: false, said: "Option two", confirming: "Full", sent: nil),
        Row(name: "an option of the ask waiting while a reply holds the display still answers it", replyShown: true, said: "Option two", confirming: "Full", sent: nil),
        Row(name: "anything else would close the ask, so it waits for a yes", replyShown: true, said: "How's the build going", confirming: "“How's the build going”\nThis answers its question.", sent: nil, afterYes: "How's the build going"),
        Row(name: "words that match no option clearly wait for a yes too", replyShown: false, said: "Run one", confirming: "“Run one”\nThis answers its question.", sent: nil, afterYes: "Run one"),
    ])
    func aSpokenAnswerIsForTheAskWaitingNow(row: Row) async throws {
        let hub = FakeHub()
        let workspace = Workspace(paired: PairedWorkspace(hub: "http://devbox:4790", key: "fld_example_key", hubName: "Acme"), hub: hub)
        workspace.apply(.snapshot(try JSONDecoder().decode(FleetSnapshot.self, from: fixture("snapshot"))))
        // The page, then what waits behind it.
        hub.answer("chat_history", try fixture("chat_history"))
        hub.answer("chat_history", try fixture("chat_history"))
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
        #expect(glasses.shown?.body == (row.replyShown ? "Here is the chart." : "How big should the dev block be?"), "\(row.name)")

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

        if let afterYes = row.afterYes {
            await handsFree.confirm()
            #expect(sent() == [afterYes], "\(row.name)")
        }
    }
}

private let inventory = ProjectRef(machineId: "devbox", projectId: "inventory")

private final class Marker {}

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
