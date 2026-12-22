import FleetdKit
import Foundation
import GlassesKit
import Testing
import VoiceKit
@testable import FleetdGlasses

private final class Marker {}

/// A fixture with some of its messages left out.
func fixture(_ name: String, without ids: Set<String>) throws -> Data {
    var json = try #require(try JSONSerialization.jsonObject(with: fixture(name)) as? [String: Any])
    let messages = try #require(json["messages"] as? [[String: Any]])
    json["messages"] = messages.filter { !ids.contains($0["messageId"] as? String ?? "") }
    return try JSONSerialization.data(withJSONObject: json)
}

func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle(for: Marker.self).url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

/// The hub's calls, answered by the test in order, each recorded with its input.
final class FakeHub: HubCalling, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [(tool: String, input: JSONValue)] = []
    private var answers: [String: [JSONValue]] = [:]
    private var failures: [String: HubError] = [:]
    /// Answers what no answer was queued for.
    private let otherwise: (@Sendable (String, JSONValue) -> Any?)?

    init(otherwise: (@Sendable (String, JSONValue) -> Any?)? = nil) { self.otherwise = otherwise }

    func answer(_ tool: String, _ data: Data) {
        let value = try! JSONDecoder().decode(JSONValue.self, from: data)
        lock.withLock { answers[tool, default: []].append(value) }
    }

    /// From now on the hub refuses this call, saying why; `nil` and it answers again.
    func fail(_ tool: String, _ why: String?, code: String = "failed") {
        lock.withLock { failures[tool] = why.map { HubError(code: code, message: $0) } }
    }

    func calls(_ tool: String) -> [JSONValue] {
        lock.withLock { recorded.filter { $0.tool == tool }.map(\.input) }
    }

    func call(_ tool: String, _ input: JSONValue, timeout: Duration) async -> Result<JSONValue, HubError> {
        lock.withLock {
            recorded.append((tool, input))
            if let why = failures[tool] { return .failure(why) }
            guard var queue = answers[tool], !queue.isEmpty else {
                if let answer = otherwise?(tool, input), let data = try? JSONSerialization.data(withJSONObject: answer), let value = try? JSONDecoder().decode(JSONValue.self, from: data) {
                    return .success(value)
                }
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

/// Connected glasses: what their display was sent is kept.
@MainActor final class FakeGlasses: GlassesLink {
    private let photo: Data?
    let hasDisplay: Bool
    init(hasDisplay: Bool = true, photo: Data? = nil) {
        self.hasDisplay = hasDisplay
        self.photo = photo
    }
    var status: GlassesStatus { .connected(name: "Test glasses", battery: nil) }
    var shown: GlassesScreen? { sent.last }
    private(set) var sent: [GlassesScreen] = []
    var isSimulated: Bool { true }
    var onInput: ((GlassesInput) -> Void)?
    func connect() async {}
    func show(_ screen: GlassesScreen) { sent.append(screen) }
    func reopen() {}
    func capturePhoto() async throws -> Data? { photo }
    func handle(_ url: URL) async -> Bool { false }
}

extension GlassesScreen {
    /// A conversation as it reads on the display: "You: ship it", "Working".
    var said: [String] {
        (thread?.bubbles ?? []).flatMap { bubble in
            bubble.paragraphs.map { (bubble.from == .you ? "You: " : "") + ([$0.mark].compactMap { $0 } + $0.lines).joined(separator: " ") }
        }
    }
}

/// Hears `said`, once: at once, or word by word until the person is done.
@MainActor final class FakeVoice: VoiceLink {
    var said: String
    let waits: Bool
    private(set) var spoken: [String] = []
    private var done: CheckedContinuation<Void, Never>?
    init(said: String = "", waits: Bool = false) {
        self.said = said
        self.waits = waits
    }
    var isAvailable: Bool { true }
    var isListening: Bool { done != nil }
    /// Why it can't hear, once.
    var breaks: VoiceError?
    func listen(hints: [String], heard: @escaping @MainActor (String) -> Void) async throws -> String? {
        if waits {
            for end in said.indices where said[end] == " " { heard(String(said[..<end])) }
        }
        heard(said)
        if waits { await withCheckedContinuation { done = $0 } }
        if let error = breaks {
            breaks = nil
            throw error
        }
        return said.isEmpty ? nil : said
    }
    func stopListening() {
        done?.resume()
        done = nil
    }
    /// Each reply as it was last given to say, and whether it was whole.
    private(set) var replies: [String: (text: String, finished: Bool)] = [:]
    private(set) var hushes = 0
    /// Set by a test that speaks for it, with `onSpeech`.
    var isSpeaking = false
    var onSpeech: ((_ sentence: String?, _ reply: String?) -> Void)?
    func speak(_ text: String, id: String, finished: Bool, onDisplay: Bool) {
        if replies[id] == nil { spoken.append(text) }
        replies[id] = (text, finished)
    }
    func say(_ line: String) { spoken.append(line) }
    func repeatLast() -> Bool { false }
    func hush() {
        hushes += 1
        isSpeaking = false
    }
    /// Says this sentence of a reply now; `nil` once it has said everything.
    func says(_ sentence: String?, of reply: String) {
        isSpeaking = sentence != nil
        onSpeech?(sentence, sentence == nil ? nil : reply)
    }
    func forget() {}
}
