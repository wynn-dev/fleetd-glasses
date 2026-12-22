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
    private(set) var shown: GlassesCard?
    private(set) var isSimulated: Bool
    private(set) var hasDisplay = true
    @ObservationIgnored var onInput: ((GlassesInput) -> Void)?

    @ObservationIgnored private var device: MetaGlassesDevice
    @ObservationIgnored private var readers: [Task<Void, Never>] = []
    /// The card waiting to go to the display while another is being sent: only the newest matters.
    @ObservationIgnored private var queued: GlassesCard?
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

    /// A pinch on the Neural Band of simulated glasses. With buttons on the display it presses the focused one, the
    /// first, as a pinch does on real glasses. Without buttons it is a select through Meta's mock input.
    func simulatePinch() {
        #if DEBUG || targetEnvironment(simulator)
        guard let mock = device as? MockGlassesDevice else { return }
        if hasDisplay, shown?.options.isEmpty == false {
            press(0)
        } else {
            log.info("Simulated pinch: select through Meta's mock input")
            mock.neuralBand(.select)
        }
        #endif
    }

    /// Presses a button of the card on simulated glasses' display. Meta's mock display can't press a button by name
    /// (its buttons carry no identifier we set), so this delivers what GlassesKit emits for a real press: `.option`.
    func press(_ index: Int) {
        guard shown?.options.indices.contains(index) == true else { return }
        log.info("Simulated press of display button \(index)")
        onInput?(.option(index))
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

    func show(_ card: GlassesCard) {
        shown = card
        queued = card
        guard !sending else { return }
        sending = true
        Task {
            defer { sending = false }
            while let next = queued {
                queued = nil
                guard status.isConnected else { continue }
                do {
                    try await device.show(GlassesKit.GlassesCard(title: next.title, body: next.body, options: next.options, image: next.image.flatMap(Self.thumbnail)))
                    hasDisplay = true
                } catch GlassesError.displayUnsupported {
                    hasDisplay = false
                } catch {
                    // Camera-and-audio glasses have no display, and a card lost to a dropped link is replaced by the
                    // next one: the phone's preview still shows it.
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
            if !isSimulated { UserDefaults.standard.set(true, forKey: "glasses.setUp") }
            // What the phone showed while the glasses were away goes to them now.
            if !was.isConnected, let shown { show(shown) }
        } else if was.isConnected, status == .disconnected, everConnected {
            // Lost them (taken off, out of reach): try again once, quietly. The chip connects by hand after that.
            reconnecting = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self, self.status == .disconnected else { return }
                await self.connect()
            }
        }
    }

    /// A photo shrunk for the display's thumbnail: the glasses show an icon-sized image.
    private static func thumbnail(_ jpeg: Data) -> Data? {
        guard let image = UIImage(data: jpeg) else { return nil }
        let side: CGFloat = 320
        let scale = min(1, side / max(image.size.width, image.size.height, 1))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.8) { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}

private extension GlassesInput {
    init?(_ gesture: GlassesGesture) {
        switch gesture {
        case .option(let index): self = .option(index)
        case .select: self = .select
        case .back: self = .back
        case .action: self = .action
        // Navigation moves the display's own focus; the shutter takes the glasses' own photo.
        case .up, .down, .left, .right, .drag, .capture: return nil
        }
    }
}

private let log = Logger(subsystem: "sh.fleetd.glasses", category: "glasses")

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
