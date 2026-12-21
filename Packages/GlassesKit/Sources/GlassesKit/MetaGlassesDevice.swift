import Foundation
import MWDATCore
import MWDATDisplay
import MWDATInputs

@MainActor
public class MetaGlassesDevice: GlassesDevice {
    public nonisolated let state: AsyncStream<GlassesState>
    public nonisolated let gestures: AsyncStream<GlassesGesture>
    private let states: AsyncStream<GlassesState>.Continuation
    let events: AsyncStream<GlassesGesture>.Continuation
    private var lastState = GlassesState.disconnected
    private var connecting = false
    private var listeners: [any AnyListenerToken] = []
    private var inputTask: Task<Void, Never>?
    private var session: DeviceSession?
    var display: Display?
    var capturing = false
    var presenting = false

    private static let configuration = Result { try Wearables.configure() }

    public init() {
        (state, states) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(16))
        (gestures, events) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(64))
        states.yield(.disconnected)
        _ = Self.configuration
    }

    deinit {
        inputTask?.cancel()
        session?.stop()
        states.finish()
        events.finish()
    }

    @discardableResult
    public func handleURL(_ url: URL) async throws -> Bool {
        guard URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: {
            $0.name == "metaWearablesAction"
        }) == true else { return false }
        try Self.configuration.get()
        let handled = try await Wearables.shared.handleUrl(url)
        if handled, !connecting, session == nil, Wearables.shared.registrationState == .registered {
            try await connect()
        }
        return handled
    }

    public func connect() async throws {
        guard !connecting else { throw GlassesError.busy }
        if session?.state == .started { return }
        connecting = true
        defer { connecting = false }
        reset()
        update(.connecting)
        do {
            try Self.configuration.get()
            try prepareDevice()
            let wearables = Wearables.shared
            try await register(with: wearables)
            let selector = AutoDeviceSelector(wearables: wearables)
            if selector.activeDevice == nil {
                let (available, device) = AsyncThrowingStream<Void, Error>.makeStream()
                let discovery = Task {
                    for await identifier in selector.activeDeviceStream() where identifier != nil {
                        device.yield(())
                        break
                    }
                }
                defer { discovery.cancel() }
                try await first(available, device)
            }
            try await start(wearables.createSession(deviceSelector: selector))
        } catch {
            reset(to: error is CancellationError ? .disconnected : .needsSetup(reason: error.localizedDescription))
            throw error
        }
    }

    private func register(with wearables: any WearablesInterface) async throws {
        guard wearables.registrationState != .registered else { return }
        if wearables.registrationState != .registering {
            try await wearables.startRegistration()
        }
        let (result, registration) = AsyncThrowingStream<Void, Error>.makeStream()
        let token = wearables.addRegistrationStateListener { state in
            if state == .registered { registration.yield(()) }
            if state == .available || state == .unavailable {
                registration.finish(throwing: RegistrationError.unauthorized)
            }
        }
        defer { Task { await token.cancel() } }
        if wearables.registrationState != .registered {
            try await first(result, registration, timeout: .seconds(120))
        }
    }

    private func start(_ current: DeviceSession) async throws {
        session = current
        let (result, ready) = AsyncThrowingStream<Void, Error>.makeStream()
        let refresh: @Sendable () -> Void = { [weak self, weak current] in
            Task { @MainActor in
                guard let self, let current, self.session === current else { return }
                self.refreshState(current)
            }
        }
        listeners = [
            current.statePublisher.listen { state in
                if state == .started { ready.yield(()) }
                if state == .stopped { ready.finish(throwing: GlassesError.disconnected) }
                refresh()
            },
            current.errorPublisher.listen { error in
                if error != .dwaOutOfStuRange { ready.finish(throwing: error) }
            }
        ]
        try current.start()
        try await first(result, ready)
        guard current.state == .started, let device = current.device else { throw GlassesError.disconnected }
        listeners.append(device.addDeviceStateListener { _ in refresh() })
        if let inputs = try? current.addInputs(configuration: .init(consumeBack: false)) {
            inputTask = Task { [events] in
                for await event in inputs.events {
                    if let gesture = GlassesGesture(event) { events.yield(gesture) }
                }
            }
        }
        refreshState(current)
    }

    func prepareDevice() throws {}

    func activeSession() throws -> DeviceSession {
        guard let session, session.state == .started else { throw GlassesError.disconnected }
        return session
    }

    private func refreshState(_ current: DeviceSession) {
        switch current.state {
        case .started:
            if let device = current.device {
                update(.connected(name: device.nameOrId(), battery: device.batteryLevel))
            }
        case .stopped: reset()
        case .paused, .starting: update(.connecting)
        case .idle, .stopping: break
        }
    }

    private func update(_ value: GlassesState) {
        guard value != lastState else { return }
        lastState = value
        states.yield(value)
    }

    func reset(to state: GlassesState = .disconnected) {
        inputTask?.cancel()
        inputTask = nil
        listeners.removeAll()
        display?.stop()
        display = nil
        session?.stop()
        session = nil
        update(state)
    }
}

func first<Value: Sendable>(
    _ stream: AsyncThrowingStream<Value, Error>,
    _ continuation: AsyncThrowingStream<Value, Error>.Continuation,
    timeout: Duration = .seconds(30)
) async throws -> Value {
    let timer = Task {
        try await Task.sleep(for: timeout)
        continuation.finish(throwing: GlassesError.timedOut)
    }
    defer {
        timer.cancel()
        continuation.finish()
    }
    var iterator = stream.makeAsyncIterator()
    guard let value = try await iterator.next() else { throw CancellationError() }
    try Task.checkCancellation()
    return value
}

private extension GlassesGesture {
    init?(_ event: InputEvent) {
        switch event {
        case .nav(let direction, _, _):
            self = switch direction {
            case .up: .up
            case .down: .down
            case .left: .left
            case .right: .right
            }
        case .select: self = .select
        case .back: self = .back
        case .button: self = .action
        case .capture: self = .capture
        case .drag(_, _, _, let dx, let dy, _, _): self = .drag(dx: dx, dy: dy)
        @unknown default: return nil
        }
    }
}
