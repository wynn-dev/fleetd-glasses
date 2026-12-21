import Foundation

/// What one link to the hub brings.
public enum LinkEvent: Sendable, Equatable {
    case text(String)
    /// Exactly once, last: also after a connect that failed (1006).
    case closed(code: Int, reason: String)
}

/// One WebSocket link to the hub's `/app`.
public protocol HubLink: Sendable {
    var events: AsyncStream<LinkEvent> { get }
    func send(_ text: String)
    /// Whether the hub answered a ping within `timeout`.
    func ping(timeout: Duration) async -> Bool
    func close()
}

/// Opens links: URLSession's WebSocket in the app, a fake in tests.
public protocol HubTransport: Sendable {
    func open(_ url: URL, headers: [String: String]) -> HubLink
}

public struct WebSocketTransport: HubTransport {
    public init() {}

    public func open(_ url: URL, headers: [String: String]) -> HubLink {
        WebSocketLink(url: url, headers: headers)
    }
}

final class WebSocketLink: HubLink, @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    let events: AsyncStream<LinkEvent>

    init(url: URL, headers: [String: String]) {
        var request = URLRequest(url: url, timeoutInterval: 15)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let task = URLSession.shared.webSocketTask(with: request)
        // A snapshot of a large workspace, or an attachment's piece, is bigger than the 1 MB default.
        task.maximumMessageSize = 64 << 20
        self.task = task
        events = AsyncStream { continuation in
            let reader = Task {
                while true {
                    do {
                        switch try await task.receive() {
                        case .string(let text): continuation.yield(.text(text))
                        case .data(let data): if let text = String(data: data, encoding: .utf8) { continuation.yield(.text(text)) }
                        @unknown default: break
                        }
                    } catch {
                        let code = task.closeCode == .invalid ? 1006 : task.closeCode.rawValue
                        let reason = task.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                        continuation.yield(.closed(code: code, reason: reason))
                        continuation.finish()
                        return
                    }
                }
            }
            continuation.onTermination = { _ in reader.cancel() }
        }
        task.resume()
    }

    func send(_ text: String) {
        task.send(.string(text)) { _ in }
    }

    func ping(timeout: Duration) async -> Bool {
        let answer = ResumeOnce()
        return await withCheckedContinuation { continuation in
            answer.set(continuation)
            task.sendPing { error in answer.resume(error == nil) }
            Task {
                try? await Task.sleep(for: timeout)
                answer.resume(false)
            }
        }
    }

    func close() {
        task.cancel(with: .goingAway, reason: nil)
    }
}

/// A continuation resumed by whichever comes first: the pong or the timeout.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?

    func set(_ continuation: CheckedContinuation<Bool, Never>) {
        lock.withLock { self.continuation = continuation }
    }

    func resume(_ value: Bool) {
        let continuation = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume(returning: value)
    }
}
