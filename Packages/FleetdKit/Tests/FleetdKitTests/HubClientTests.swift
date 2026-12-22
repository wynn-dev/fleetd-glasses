import Foundation
import Testing
@testable import FleetdKit

/// A link the test drives: what the client sends comes out of `sent`, and `frame`/`close` are what the hub says.
final class FakeLink: HubLink, @unchecked Sendable {
    let url: URL
    let headers: [String: String]
    let events: AsyncStream<LinkEvent>
    private let hub: AsyncStream<LinkEvent>.Continuation
    private let sentStream: AsyncStream<String>
    private let sentContinuation: AsyncStream<String>.Continuation
    private var sentIterator: AsyncStream<String>.Iterator

    init(url: URL, headers: [String: String]) {
        self.url = url
        self.headers = headers
        (events, hub) = AsyncStream.makeStream(of: LinkEvent.self)
        (sentStream, sentContinuation) = AsyncStream.makeStream(of: String.self)
        sentIterator = sentStream.makeAsyncIterator()
    }

    func send(_ text: String) { sentContinuation.yield(text) }
    func ping(timeout: Duration) async -> Bool { true }
    func close() { hub.finish() }

    /// The next frame the client sent, as JSON.
    func nextSent() async -> JSONValue? {
        guard let text = await sentIterator.next() else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    func frame(_ json: String) { hub.yield(.text(json)) }
    func closeFromHub(_ code: Int, _ reason: String = "") {
        hub.yield(.closed(code: code, reason: reason))
        hub.finish()
    }
}

final class FakeTransport: HubTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var opened: [FakeLink] = []

    func open(_ url: URL, headers: [String: String]) -> HubLink {
        let link = FakeLink(url: url, headers: headers)
        lock.withLock { opened.append(link) }
        return link
    }

    var links: [FakeLink] { lock.withLock { opened } }
}

/// Reads the client's frames in order.
struct Frames {
    var iterator: AsyncStream<HubFrame>.Iterator
    init(_ client: HubClient) { iterator = client.frames.makeAsyncIterator() }

    mutating func next() async -> HubFrame? { await iterator.next() }

    mutating func nextPhase() async -> ConnectionPhase? {
        while let frame = await iterator.next() { if case .phase(let phase) = frame { return phase } }
        return nil
    }
}

@Suite struct HubClientTests {
    let transport = FakeTransport()
    let client: HubClient

    init() {
        client = HubClient(hub: "http://devbox:4790", key: "fld_example_key", transport: transport, random: { 0.5 })
    }

    /// Starts the client and brings its link to `ready`.
    func live(_ frames: inout Frames) async throws -> FakeLink {
        await client.start()
        let link = try #require(transport.links.last)
        #expect(await frames.nextPhase() == .connecting)
        #expect(await link.nextSent() == .object(["t": .string("auth"), "key": .string("fld_example_key")]))
        #expect(await link.nextSent() == .object(["t": .string("snapshot")]))
        link.frame(#"{"t":"ready","protocol":1,"version":"0.1.0","features":["deflate"]}"#)
        #expect(await frames.nextPhase() == .live)
        return link
    }

    @Test func dialsTheHubsAppSocketWithTheKey() async throws {
        #expect(HubClient.socketURL("https://hub.example.com/")?.absoluteString == "wss://hub.example.com/app")
        var frames = Frames(client)
        let link = try await live(&frames)
        #expect(link.url.absoluteString == "ws://devbox:4790/app")
        #expect(link.headers["authorization"] == "Bearer fld_example_key")
    }

    @Test func streamsEventsFromTheSnapshotsCursor() async throws {
        var frames = Frames(client)
        let link = try await live(&frames)
        link.frame(String(decoding: try fixture("snapshot"), as: UTF8.self))
        guard case .snapshot(let snapshot)? = await frames.next() else { Issue.record("no snapshot"); return }
        #expect(snapshot.cursor == 41)
        #expect(await link.nextSent() == .object(["t": .string("events"), "cursor": .number(41)]))
        // Events at or before the cursor were already in the snapshot.
        for seq in [40, 41, 42, 42, 43] {
            link.frame(#"{"t":"event","seq":\#(seq),"type":"chat.waiting","at":"2026-10-28T10:00:00Z"}"#)
        }
        var seqs: [Int] = []
        while seqs.count < 2, case .event(let event)? = await frames.next() { seqs.append(event.seq) }
        #expect(seqs == [42, 43])
    }

    @Test func answersACallWithItsResult() async throws {
        var frames = Frames(client)
        let link = try await live(&frames)
        async let answer = client.call("hub_info", .object([:]), timeout: .seconds(30))
        let call = try #require(await link.nextSent())
        #expect(call == .object(["t": .string("call"), "id": .string("c1"), "tool": .string("hub_info"), "input": .object([:])]))
        link.frame(#"{"t":"result","id":"c1","output":{"protocol":1,"version":"0.1.0","busy":[]}}"#)
        let output = try await answer.get()
        #expect(output["version"] == .string("0.1.0"))
    }

    @Test func answersACallWithTheHubsError() async throws {
        var frames = Frames(client)
        let link = try await live(&frames)
        async let answer = client.call("chat_send", .object([:]), timeout: .seconds(30))
        _ = await link.nextSent()
        link.frame(#"{"t":"error","id":"c1","code":"invalid_input","message":"text is required","fix":"Send some words."}"#)
        #expect(await answer == .failure(HubError(code: "invalid_input", message: "text is required", fix: "Send some words.")))
    }

    @Test func aCallNeverAnsweredSaysSoInPlainWords() async throws {
        var frames = Frames(client)
        _ = try await live(&frames)
        #expect(await client.call("chat_history", .object([:]), timeout: .milliseconds(20)) == .failure(HubError(code: "timeout", message: "The workspace didn't answer in time.")))
    }

    @Test func asksForTheOpenChatsWords() async throws {
        var frames = Frames(client)
        let link = try await live(&frames)
        await client.watchChat(ProjectRef(machineId: "devbox", projectId: "docs"))
        #expect(await link.nextSent() == .object(["t": .string("chat"), "project": .object(["machineId": .string("devbox"), "projectId": .string("docs")])]))
        link.frame(#"{"t":"chat_delta","projectRef":{"machineId":"devbox","projectId":"docs"},"messageId":"m9","offset":0,"append":"Hel","seq":9}"#)
        guard case .chatDelta(let delta)? = await frames.next() else { Issue.record("no delta"); return }
        #expect(delta.append == "Hel")
    }

    @Test func stopsForGoodWhenTheKeyIsRefused() async throws {
        var frames = Frames(client)
        let link = try await live(&frames)
        async let answer = client.call("hub_info", .object([:]), timeout: .seconds(30))
        _ = await link.nextSent()
        link.closeFromHub(4401, "agent key fld_x was revoked")
        guard case .refused(let message)? = await frames.nextPhase() else { Issue.record("not refused"); return }
        #expect(message.contains("Pair it again"))
        guard case .failure(let error) = await answer else { Issue.record("the call didn't fail"); return }
        #expect(["forbidden", "disconnected"].contains(error.code))
        // No dial after a refusal.
        #expect(transport.links.count == 1)
    }

    @Test func refusesOnAnErrorBeforeReady() async throws {
        var frames = Frames(client)
        await client.start()
        let link = try #require(transport.links.last)
        #expect(await frames.nextPhase() == .connecting)
        link.frame(#"{"t":"error","code":"unauthorized","message":"Unknown key."}"#)
        #expect(await frames.nextPhase() == .refused(message: "Unknown key."))
    }

    @Test func retriesAfterADrop() async throws {
        var frames = Frames(client)
        let link = try await live(&frames)
        link.closeFromHub(1006)
        #expect(await frames.nextPhase() == .retrying(reason: "The connection to the workspace dropped"))
        #expect(HubClient.backoff(0) == .milliseconds(500))
        #expect(HubClient.backoff(3) == .milliseconds(4000))
        #expect(HubClient.backoff(20) == .seconds(30))
    }

    @Test func refusesCallsWhileOffline() async {
        #expect(await client.call("hub_info", .object([:]), timeout: .seconds(1)) == .failure(HubError(code: "offline", message: "Not connected to the workspace.", fix: "Wait for the connection to come back.")))
    }
}
