import Foundation
import MWDATCore

/// One deadline covers opening Meta AI, approval there and its callback. A failed callback
/// must wake the same waiter even if the SDK never changes its registration state.
@MainActor
final class Registration {
    private let result = AsyncThrowingStream<Void, Error>.makeStream()

    func fail(_ error: Error) {
        result.continuation.finish(throwing: error)
    }

    func wait(
        changes: AsyncStream<RegistrationState>,
        current: @escaping @MainActor () -> RegistrationState,
        timeout: Duration = .seconds(15),
        start: @escaping @MainActor () async throws -> Void
    ) async throws {
        let signal = result.continuation
        let initial = current()
        let observer = Task {
            var registering = initial == .registering
            for await state in changes {
                switch state {
                case .registered:
                    signal.yield(())
                    return
                case .registering:
                    registering = true
                case .available, .unavailable:
                    // The stream also sends its initial state, before Meta AI opens.
                    if registering {
                        signal.finish(throwing: GlassesError.registrationEnded)
                        return
                    }
                }
            }
        }
        let launch = Task {
            guard !Task.isCancelled else { return }
            do {
                // DAT can stay .registering after iOS fails to open Meta AI. An explicit
                // retry must launch it again. The device serializes concurrent connects.
                if current() != .registered { try await start() }
                if current() == .registered { signal.yield(()) }
            } catch {
                signal.finish(throwing: error)
            }
        }
        defer {
            observer.cancel()
            launch.cancel()
        }
        try await first(result.stream, signal, timeout: timeout)
    }
}
