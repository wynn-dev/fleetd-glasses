import Foundation
import GlassesKit
import Observation
import os
import UIKit

/// GlassesKit behind the app's `GlassesLink`: Meta's glasses on an iPhone, Meta's mock glasses on a simulator (and,
/// in a debug build, on an iPhone when the person turns them on). One device at a time, its state and gestures each
/// read once, as GlassesKit asks.
@MainActor @Observable
final class GlassesLayer: GlassesLink {
    /// Whether this build can make up glasses with Meta's mock device kit.
    static var canSimulate: Bool {
        #if DEBUG || targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    /// Whether real glasses can work here at all: a simulator has no Bluetooth.
    static var canUseReal: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        true
        #endif
    }

    private(set) var status: GlassesStatus = .disconnected
    private(set) var shown: GlassesScreen?
    private(set) var isSimulated: Bool
    private(set) var hasDisplay = true
    @ObservationIgnored var onInput: ((GlassesInput) -> Void)?

    @ObservationIgnored private var device: MetaGlassesDevice
    @ObservationIgnored private var readers: [Task<Void, Never>] = []
    /// The screen waiting to go to the display while another is being sent: only the newest matters.
    @ObservationIgnored private var queued: GlassesScreen?
    /// Whether the next one sent may open a display the wearer closed: a new screen does, an update of it doesn't.
    @ObservationIgnored private var opens = false
    @ObservationIgnored private var sending = false
    @ObservationIgnored private var everConnected = false
    @ObservationIgnored private var reconnecting: Task<Void, Never>?

    /// Simulated glasses unless real ones can work here, or the person chose them in a debug build.
    init(simulated: Bool = GlassesLayer.prefersSimulated) {
        let simulated = simulated && Self.canSimulate
        isSimulated = simulated
        device = Self.makeDevice(simulated: simulated)
        read()
    }

    /// Whether real glasses connected here once: the app connects them by itself from then on.
    static var wasSetUp: Bool { UserDefaults.standard.bool(forKey: "glasses.setUp") }

    /// The saved choice (debug builds), else whatever this machine can do.
    static var prefersSimulated: Bool {
        guard canSimulate else { return false }
        guard canUseReal else { return true }
        return UserDefaults.standard.bool(forKey: "glasses.simulated")
    }

    private static func makeDevice(simulated: Bool) -> MetaGlassesDevice {
        #if DEBUG || targetEnvironment(simulator)
        if simulated { return MockGlassesDevice() }
        #endif
        return MetaGlassesDevice()
    }

    /// Swaps real glasses for simulated ones or back (debug builds). The new ones connect at once.
    func useSimulated(_ simulated: Bool) async {
        guard simulated != isSimulated, !simulated || Self.canSimulate, simulated || Self.canUseReal else { return }
        UserDefaults.standard.set(simulated, forKey: "glasses.simulated")
        for reader in readers { reader.cancel() }
        reconnecting?.cancel()
        #if DEBUG || targetEnvironment(simulator)
        if let mock = device as? MockGlassesDevice { await mock.disconnect() }
        #endif
        isSimulated = simulated
        everConnected = false
        shown = nil
        status = .disconnected
        device = Self.makeDevice(simulated: simulated)
        read()
        await connect()
    }

    /// Meta's mock display, drawn by the SDK itself: on simulated glasses only.
    func simulatorDisplay() -> UIView? {
        #if DEBUG || targetEnvironment(simulator)
        (device as? MockGlassesDevice)?.displayPreview()
        #else
        nil
        #endif
    }

    /// What Meta's mock display was last sent, as its own components: on simulated glasses only.
    func simulatorContent() async throws -> Data? {
        #if DEBUG || targetEnvironment(simulator)
        try await (device as? MockGlassesDevice)?.content()
        #else
        nil
        #endif
    }

    /// A pinch on the Neural Band of simulated glasses: it presses what the display highlights first, as a pinch does on
    /// real glasses. Without a display it is a select through Meta's mock input.
    func simulatePinch() {
        #if DEBUG || targetEnvironment(simulator)
        guard let mock = device as? MockGlassesDevice else { return }
        if hasDisplay {
            if let focused = shown?.focused { press(focused) }
        } else {
            log.info("Simulated pinch: select through Meta's mock input")
            mock.neuralBand(.select)
        }
        #endif
    }

    /// Presses a button or a row on simulated glasses' display: what GlassesKit says of a real press.
    func press(_ control: String) {
        guard let shown, shown.pressable.contains(control) else { return }
        log.info("Simulated press of \(control, privacy: .public)")
        onInput?(.press(control, screen: shown.id))
    }

    // MARK: - GlassesLink

    func connect() async {
        reconnecting?.cancel()
        do {
            try await device.connect()
        } catch GlassesError.busy {
            // Already connecting: its outcome arrives on the state stream.
        } catch {
            // The state stream says why (needs setup), or it is back to disconnected.
        }
    }

    func show(_ screen: GlassesScreen) {
        if screen.wakes, screen.id != shown?.id { opens = true }
        shown = screen
        send(screen)
    }

    func reopen() {
        guard let shown else { return }
        opens = true
        send(shown)
    }

    private func send(_ screen: GlassesScreen) {
        queued = screen
        guard !sending else { return }
        sending = true
        Task {
            defer { sending = false }
            var tries = 0
            while var next = queued {
                queued = nil
                guard status.isConnected, hasDisplay else { continue }
                next.wakes = opens
                do {
                    try await device.show(next)
                    opens = false
                    tries = 0
                } catch GlassesError.displayUnsupported {
                    hasDisplay = false
                } catch GlassesError.displayClosed {
                    // The wearer closed it: the next screen that matters opens it again.
                } catch {
                    // Lost on the way: sent again, unless a newer one is waiting.
                    log.error("Display: \(error.localizedDescription, privacy: .public)")
                    tries += 1
                    guard tries < 4 else { continue }
                    try? await Task.sleep(for: .seconds(tries))
                    if queued == nil { queued = shown }
                }
            }
        }
    }

    func capturePhoto() async throws -> Data? {
        guard status.isConnected else { throw GlassesError.disconnected }
        return try await device.capturePhoto()
    }

    func handle(_ url: URL) async -> Bool {
        (try? await device.handleURL(url)) ?? false
    }

    // MARK: - State and gestures

    private func read() {
        let device = device
        readers = [
            Task { [weak self] in
                for await state in device.state {
                    guard let self, self.device === device else { return }
                    self.apply(state)
                }
            },
            Task { [weak self] in
                for await gesture in device.gestures {
                    guard let self, self.device === device else { return }
                    if let input = GlassesInput(gesture) { self.onInput?(input) }
                }
            },
        ]
    }

    private func apply(_ state: GlassesState) {
        let was = status
        switch state {
        case .disconnected: status = .disconnected
        case .registering: status = .registering
        case .searching: status = .searching
        case .connecting: status = .connecting
        case .paused: status = .paused
        case .connected(let name, let battery): status = .connected(name: name, battery: battery)
        case .needsSetup(let reason): status = .needsSetup(reason: reason)
        }
        if status.isConnected {
            everConnected = true
            hasDisplay = device.hasDisplay
            if !isSimulated { UserDefaults.standard.set(true, forKey: "glasses.setUp") }
            // What the phone showed while the glasses were away goes to them now.
            if !was.isConnected { reopen() }
        } else if was.isConnected, status == .disconnected, everConnected {
            // Lost them (taken off, out of reach): try again once, quietly. The chip connects by hand after that.
            reconnecting = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self, self.status == .disconnected else { return }
                await self.connect()
            }
        }
    }
}

private extension GlassesInput {
    init?(_ gesture: GlassesGesture) {
        switch gesture {
        case .press(let control, let screen): self = .press(control, screen: screen)
        case .select: self = .select
        case .back: self = .back
        case .action: self = .action
        // Navigation moves the display's own focus; the shutter takes the glasses' own photo.
        case .up, .down, .left, .right, .drag, .capture: return nil
        }
    }
}

private let log = Logger(subsystem: "sh.fleetd.glasses", category: "glasses")

