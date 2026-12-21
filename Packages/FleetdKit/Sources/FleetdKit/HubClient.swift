import Foundation

// One connection to the workspace, as the fleetd phone app's (app/mobile/src/hub/client.ts): a WebSocket to the hub's
// `/app`, the key on the upgrade and again as the first frame (`auth`), with the snapshot asked for in the same breath;
// then the event stream from the snapshot's cursor (`events`). Calls are `{t: "call", id, tool, input}`, answered by a
// `result` or an `error` with the same id. The open chat's streamed words come as `chat_delta`s once asked for
// (`chat`). The link reconnects with backoff until the key is refused (close 4401, or an error before `ready`) or the
// client is stopped; a quiet link is pinged and dropped when the ping goes unanswered.

/// Where the link stands.
public enum ConnectionPhase: Sendable, Equatable {
    case connecting
    case live
    /// Down; dialling again soon.
    case retrying(reason: String)
    /// The hub refused this device's key: only pairing again helps.
    case refused(message: String)
    case stopped
}

/// What the client hands the app, in order. After `.phase(.live)`, a `.snapshot` always comes before events.
public enum HubFrame: Sendable {
    case phase(ConnectionPhase)
    case snapshot(FleetSnapshot)
    case event(HubEvent)
    case chatDelta(ChatDelta)
}

/// The calls the app makes, so its state can be tested without a socket.
public protocol HubCalling: Sendable {
    func call(_ tool: String, _ input: JSONValue, timeout: Duration) async -> Result<JSONValue, HubError>
    /// Streams one chat's words (`chat_delta`) while it is open; nil stops.
    func watchChat(_ project: ProjectRef?) async
    /// A fresh snapshot, from which the events restart.
    func resync() async
}

extension HubCalling {
    /// `tool` with `input` encoded and its output read as `Output`.
    public func call<Input: Encodable, Output: Decodable>(_ tool: String, _ input: Input, as: Output.Type = Output.self, timeout: Duration = .seconds(30)) async throws(HubError) -> Output {
        let value: JSONValue
        do {
            value = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(input))
        } catch {
            throw HubError(code: "invalid", message: "Couldn't write the \(tool) call.")
        }
        switch await call(tool, value, timeout: timeout) {
        case .failure(let error): throw error
        case .success(let output):
            do { return try output.decode(Output.self) } catch {
                throw HubError(code: "invalid", message: "The workspace's answer to \(tool) didn't read.", fix: "Update the app, or the workspace.")
            }
        }
    }
}

public actor HubClient: HubCalling {
    public nonisolated let frames: AsyncStream<HubFrame>
    private let emit: AsyncStream<HubFrame>.Continuation
    private let hub: String
    private let key: String
    private let transport: HubTransport
    private let random: @Sendable () -> Double

    private var link: HubLink?
    /// Which link is the current one: frames and closes from an older one are dropped.
    private var linkNumber = 0
    private var ready = false
    private var stopped = true
    private var attempt = 0
    private var readyAt = ContinuousClock.now
    private var cursor: Int?
    private var nextId = 0
    private var chat: ProjectRef?
    private var pending: [String: CheckedContinuation<Result<JSONValue, HubError>, Never>] = [:]
    private var timers: [Task<Void, Never>] = []

    /// From dialling to `ready`.
    static let readyTimeout = Duration.seconds(15)
    /// How often a live link is pinged, and how long its pong may take.
    static let pingEvery = Duration.seconds(15)
    static let pongWithin = Duration.seconds(5)
    /// The hub's close code for a refused key.
    static let closeUnauthorized = 4401

    /// `hub`: the origin as paired, `http://devbox:4790`. `random`: jitter, 0 ≤ r < 1.
    public init(hub: String, key: String, transport: HubTransport = WebSocketTransport(), random: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) }) {
        self.hub = hub
        self.key = key
        self.transport = transport
        self.random = random
        (frames, emit) = AsyncStream.makeStream(of: HubFrame.self, bufferingPolicy: .unbounded)
    }

    /// `http(s)://host[:port]` → `ws(s)://host[:port]/app`.
    public static func socketURL(_ origin: String) -> URL? {
        var trimmed = origin
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard trimmed.hasPrefix("http") else { return nil }
        return URL(string: "ws" + trimmed.dropFirst(4) + "/app")
    }

    /// Delay before reconnect `attempt` (0-based): 0.5 s doubling to a 30 s cap; in front at most 5 s.
    public static func backoff(_ attempt: Int) -> Duration {
        .milliseconds(min(500 * (1 << min(attempt, 6)), 30_000))
    }

    public func start() {
        guard stopped else { return }
        stopped = false
        attempt = 0
        connect()
    }

    public func stop() {
        stopped = true
        drop(reason: "The app disconnected from the workspace.")
        setPhase(.stopped)
    }

    /// Back in front: a live link is pinged and dialled again if it doesn't answer; one waiting to retry dials now.
    public func wake() async {
        guard !stopped else { return }
        guard ready, let link else {
            if link == nil { attempt = 0; connect() }
            return
        }
        let number = linkNumber
        if await !link.ping(timeout: Self.pongWithin), number == linkNumber, !stopped { reconnectNow() }
    }

    public func reconnectNow() {
        guard !stopped else { return }
        drop(reason: "The connection to the workspace dropped before it answered.")
        attempt = 0
        connect()
    }

    public func watchChat(_ project: ProjectRef?) {
        chat = project
        if ready { sendChat() }
    }

    public func resync() {
        if ready { send(["t": .string("snapshot")]) }
    }

    public func call(_ tool: String, _ input: JSONValue, timeout: Duration = .seconds(30)) async -> Result<JSONValue, HubError> {
        guard ready else {
            return .failure(HubError(code: "offline", message: "Not connected to the workspace.", fix: "Wait for the connection to come back."))
        }
        nextId += 1
        let id = "c\(nextId)"
        let timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            if !Task.isCancelled {
                await self?.settle(id, .failure(HubError(code: "timeout", message: "The workspace didn't answer \(tool) in time.")))
            }
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { continuation in
            pending[id] = continuation
            send(["t": .string("call"), "id": .string(id), "tool": .string(tool), "input": input])
        }
    }

    // MARK: - The link

    private func connect() {
        guard let url = Self.socketURL(hub) else {
            refuse("“\(hub)” isn't a workspace address.")
            return
        }
        setPhase(.connecting)
        linkNumber += 1
        let number = linkNumber
        // The key rides the upgrade too: a hub that reads it sends `ready` and the snapshot a round trip sooner.
        let link = transport.open(url, headers: ["authorization": "Bearer \(key)"])
        self.link = link
        link.send(Self.encode(["t": .string("auth"), "key": .string(key)]))
        link.send(Self.encode(["t": .string("snapshot")]))
        if chat != nil { sendChat() }
        schedule(after: Self.readyTimeout) { client in
            await client.readyDue(number)
        }
        Task { [weak self] in
            for await event in link.events {
                guard let self else { return }
                await self.take(event, on: number)
            }
        }
    }

    private func readyDue(_ number: Int) {
        guard number == linkNumber, !ready, !stopped else { return }
        lost("\(hub) didn't answer within 15 s")
    }

    func take(_ event: LinkEvent, on number: Int) {
        guard number == linkNumber else { return }
        switch event {
        case .text(let text): onFrame(text)
        case .closed(let code, let reason):
            link = nil
            if code == Self.closeUnauthorized { refuse(Self.refusedWords(reason)) }
            else if code == 1012 || code == 1001, ready { lost("\(hub) is restarting", fast: true) }
            else { lost(ready ? "The connection to the workspace dropped" : "Can't reach \(hub)") }
        }
    }

    /// The hub's reason for refusing the key, in the person's words: its own names keys by their ids.
    static func refusedWords(_ reason: String) -> String {
        if reason.lowercased().contains("deleted") { return reason }
        return "The workspace no longer accepts this phone's key. Pair it again with a new code from the workspace."
    }

    private func onFrame(_ text: String) {
        let data = Data(text.utf8)
        guard let head = try? JSONDecoder().decode(FrameHead.self, from: data) else { return }
        switch head.t {
        case "ready":
            ready = true
            readyAt = .now
            cursor = nil
            setPhase(.live)
            startPinging(linkNumber)
        case "snapshot":
            guard let snapshot = try? JSONDecoder().decode(FleetSnapshot.self, from: data) else { return }
            cursor = snapshot.cursor
            send(["t": .string("events"), "cursor": .number(Double(snapshot.cursor))])
            emit.yield(.snapshot(snapshot))
        case "event":
            guard let event = try? JSONDecoder().decode(HubEvent.self, from: data) else { return }
            // A resumed stream can repeat what was already applied.
            if let cursor, event.seq <= cursor { return }
            cursor = event.seq
            emit.yield(.event(event))
        case "chat_delta":
            if let delta = try? JSONDecoder().decode(ChatDelta.self, from: data) { emit.yield(.chatDelta(delta)) }
        case "result":
            guard let id = head.id, let result = try? JSONDecoder().decode(ResultFrame.self, from: data) else { return }
            settle(id, .success(result.output ?? .null))
        case "error":
            let error = HubError(code: head.code ?? "error", message: head.message ?? "The workspace refused.", fix: head.fix)
            if let id = head.id { settle(id, .failure(error)) }
            else if !ready { refuse(error.message) }
            else if let cursor {
                // An error with no id after ready ends the event stream: ask for it again from where it was.
                send(["t": .string("events"), "cursor": .number(Double(cursor))])
            }
        default:
            break
        }
    }

    private func startPinging(_ number: Int) {
        schedule(after: Self.pingEvery) { client in
            await client.pingDue(number)
        }
    }

    private func pingDue(_ number: Int) async {
        guard number == linkNumber, ready, let link else { return }
        let alive = await link.ping(timeout: Self.pongWithin)
        guard number == linkNumber, !stopped else { return }
        if alive { startPinging(number) } else { lost("The workspace stopped answering") }
    }

    private func lost(_ reason: String, fast: Bool = false) {
        let wasStable = ready && ContinuousClock.now - readyAt >= .seconds(30)
        drop(reason: "The connection to the workspace dropped before it answered.")
        guard !stopped else { return }
        if wasStable { attempt = 0 }
        let wait = fast ? Duration.milliseconds(250) : Self.backoff(attempt) * (0.75 + 0.5 * random())
        attempt += 1
        setPhase(.retrying(reason: reason))
        let number = linkNumber
        schedule(after: wait) { client in
            await client.retryDue(number)
        }
    }

    private func retryDue(_ number: Int) {
        guard number == linkNumber, link == nil, !stopped else { return }
        connect()
    }

    private func refuse(_ message: String) {
        stopped = true
        for (id, _) in pending { settle(id, .failure(HubError(code: "forbidden", message: message))) }
        drop(reason: message)
        setPhase(.refused(message: message))
    }

    /// Closes the link, if any, and fails what waited on it.
    private func drop(reason: String) {
        linkNumber += 1
        ready = false
        cursor = nil
        timers.forEach { $0.cancel() }
        timers.removeAll()
        let link = self.link
        self.link = nil
        link?.close()
        for (id, _) in pending { settle(id, .failure(HubError(code: "disconnected", message: reason))) }
    }

    private func settle(_ id: String, _ result: Result<JSONValue, HubError>) {
        pending.removeValue(forKey: id)?.resume(returning: result)
    }

    private func sendChat() {
        if let chat {
            let project: JSONValue = .object(["machineId": .string(chat.machineId), "projectId": .string(chat.projectId)])
            send(["t": .string("chat"), "project": project])
        } else {
            send(["t": .string("chat")])
        }
    }

    private func send(_ frame: [String: JSONValue]) {
        link?.send(Self.encode(frame))
    }

    private func setPhase(_ phase: ConnectionPhase) {
        emit.yield(.phase(phase))
    }

    private func schedule(after delay: Duration, _ body: @escaping @Sendable (HubClient) async -> Void) {
        timers.removeAll { $0.isCancelled }
        timers.append(Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            await body(self)
        })
    }

    static func encode(_ frame: [String: JSONValue]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: (try? encoder.encode(JSONValue.object(frame))) ?? Data("{}".utf8), as: UTF8.self)
    }

    private struct FrameHead: Decodable {
        let t: String
        let id: String?
        let code: String?
        let message: String?
        let fix: String?
    }

    private struct ResultFrame: Decodable {
        let output: JSONValue?
    }
}
