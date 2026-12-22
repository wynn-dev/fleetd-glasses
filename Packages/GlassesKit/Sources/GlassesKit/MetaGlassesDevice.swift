import Foundation
import MWDATCore
import MWDATDisplay
import MWDATInputs
import UIKit

@MainActor
public class MetaGlassesDevice: GlassesDevice {
    public nonisolated let state: AsyncStream<GlassesState>
    public nonisolated let gestures: AsyncStream<GlassesGesture>
    private let states: AsyncStream<GlassesState>.Continuation
    let events: AsyncStream<GlassesGesture>.Continuation
    private var lastState = GlassesState.disconnected
    private var connecting = false
    private var registration: Registration?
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
        let pending = registration
        let handled: Bool
        do {
            try Self.configuration.get()
            handled = try await Wearables.shared.handleUrl(url)
        } catch {
            if let pending { pending.fail(error) }
            else if !connecting, session == nil { update(.needsSetup(reason: setupReason(error))) }
            throw error
        }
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
        do {
            if let session, session.state == .paused {
                try await start(session, resuming: true)
                return
            }
            reset()
            try Self.configuration.get()
            try prepareDevice()
            let wearables = Wearables.shared
            if wearables.registrationState != .registered {
                update(.registering)
                let attempt = Registration()
                registration = attempt
                defer { registration = nil }
                try await attempt.wait(changes: wearables.registrationStateStream(), current: { wearables.registrationState }) {
                    try await wearables.startRegistration()
                }
            }
            let selector = AutoDeviceSelector(wearables: wearables)
            let devices = selector.activeDeviceStream()
            if selector.activeDevice == nil {
                update(.searching)
                let (available, device) = AsyncThrowingStream<Void, Error>.makeStream()
                let discovery = Task {
                    for await identifier in devices where identifier != nil {
                        device.yield(())
                        break
                    }
                }
                defer { discovery.cancel() }
                try await first(available, device)
            }
            try await start(wearables.createSession(deviceSelector: selector))
        } catch {
            reset(to: error is CancellationError ? .disconnected : .needsSetup(reason: setupReason(error)))
            throw error
        }
    }

    private func setupReason(_ error: Error) -> String {
        if error as? GlassesError == .timedOut {
            switch lastState {
            case .registering:
                // DAT opens this scheme itself. Only use canOpenURL to diagnose a failed
                // handoff, never to prevent the SDK from trying.
                if !UIApplication.shared.canOpenURL(URL(string: "fb-viewapp://")!) {
                    return "This iPhone can’t open Meta AI. Install or update Meta AI, open it once, then try again."
                }
                switch Wearables.shared.registrationState {
                case .registering: return "Meta AI hasn’t confirmed registration. Open Meta AI and approve Glasses. If there’s no prompt, tap Try Again to send a new request."
                case .unavailable: return "Registration is unavailable. Install or update Meta AI and turn on Developer Mode."
                default: return "Meta AI didn’t finish registration. Turn on Developer Mode in Meta AI, then try again."
                }
            case .searching:
                return "Registered with Meta AI, but no glasses connected. Allow Bluetooth for Glasses in iPhone Settings and check your glasses in Meta AI."
            default: return "The glasses didn’t start the session. Put them on and check Device Access Toolkit in Meta AI."
            }
        }
        let reason = error.localizedDescription
        if error as? RegistrationError == .metaAINotInstalled {
            return "\(reason) Install or update Meta AI on this iPhone, then try again."
        }
        if error is RegistrationError || error is WearablesHandleURLError {
            return "\(reason) Check Developer Mode in Meta AI, then try again."
        }
        if error as? DeviceSessionError == .datAppOnTheGlassesUpdateRequired {
            return "\(reason) Update Device Access Toolkit on your glasses in Meta AI."
        }
        return reason
    }

    private func start(_ current: DeviceSession, resuming: Bool = false) async throws {
        update(.connecting)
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
        if resuming { current.resume() }
        else { try current.start() }
        if current.state != .started { try await first(result, ready) }
        guard current.state == .started, let device = current.device else { throw GlassesError.disconnected }
        listeners.append(device.addDeviceStateListener { _ in refresh() })
        // A display moves its own highlight and presses its own buttons with the band and the touchpad: asked for here,
        // those would come to the app instead. Without a display they are all there is.
        let display = device.supportsDisplay()
        let sources: Set<InputSource> = display ? [.actionButton] : [.captouch, .neuralBand, .captureButton, .actionButton, .neuralBandDrag]
        if !resuming, let inputs = try? current.addInputs(configuration: .init(sources: sources, consumeBack: false)) {
            inputTask = Task { [events] in
                for await event in inputs.events {
                    if let gesture = GlassesGesture(event) { events.yield(gesture) }
                }
            }
        }
        refreshState(current)
    }

    /// Whether the connected glasses have a display.
    public var hasDisplay: Bool { session?.device?.supportsDisplay() ?? false }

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
        case .paused:
            if !connecting { update(.paused) }
        case .idle, .starting, .stopping: break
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
