import FleetdKit
import Foundation
import MediaPlayer
import Observation
import UIKit

/// The app's state: the paired workspace (or pairing), the chat on screen, and the glasses and voice layers.
@MainActor @Observable
final class AppModel {
    enum PairingState: Equatable {
        case idle
        /// Trading a code for a key with this hub.
        case pairing(hub: String)
        case failed(PairFailure)
    }

    let glasses: GlassesLink
    let voice: VoiceLink
    private(set) var workspace: Workspace?
    var pairing: PairingState = .idle
    /// A pairing link opened from outside the app (iOS's Camera, a page, a message): someone else may run its hub, so
    /// it asks before pairing, as fleetd's phone app does; while paired, pairing replaces the workspace.
    var pendingLink: PairLink?
    /// The bots list's navigation: the chat on screen, when one is.
    var path: [ProjectRef] = []

    /// The hands-free loop of the paired workspace: what is said, what the leads say back, confirmations on the
    /// glasses. A new one for each workspace.
    private(set) var handsFree: HandsFree!

    @ObservationIgnored private let store: CredentialStore
    @ObservationIgnored private let pairer: Pairing

    init(store: CredentialStore = KeychainCredentialStore(), glasses: GlassesLink = NoGlasses(), voice: VoiceLink = NoVoice(), pairer: Pairing = Pairing()) {
        self.store = store
        self.glasses = glasses
        self.voice = voice
        self.pairer = pairer
        handsFree = HandsFree(model: self, workspace: nil)
        // A headset's (or the glasses') play/pause button is push-to-talk too.
        MPRemoteCommandCenter.shared().togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.handsFree.talk() }
            return .success
        }
        if let paired = store.load() { connect(paired) }
    }

    /// Why pairing failed, when it did.
    var pairFailure: PairFailure? { if case .failed(let failure) = pairing { failure } else { nil } }

    /// The chat on screen: its lead's replies are spoken and shown on the glasses.
    var activeBot: ProjectRef? { path.last }

    // MARK: - Pairing

    /// A link the app was opened with: `fleetd://pair?…` pairs, Meta AI's `fleetdglasses://…` finishes registering the
    /// glasses; anything else is ignored.
    func open(_ url: URL) {
        if url.scheme == "fleetdglasses" {
            #if targetEnvironment(simulator)
            // `fleetdglasses://say?text=…`: an utterance as if heard, for a simulator with no microphone. Never on an
            // iPhone, where any app or page could open it and speak for the wearer.
            if url.host() == "say", let text = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "text" })?.value {
                handsFree.simulate(text)
                return
            }
            #endif
            Task { _ = await glasses.handle(url) }
            return
        }
        guard let parsed = PairLink.parse(url.absoluteString) else { return }
        switch parsed {
        case .failure(let failure):
            if workspace == nil { pairing = .failed(failure) }
        case .success(let link):
            // One question at a time: a link opened while another is still asked about is ignored, so Connect always
            // pairs with the address it shows.
            if pendingLink == nil { pendingLink = link }
        }
    }

    /// Pairs with the workspace of the link the person was shown and confirmed. One paired already stays until the new
    /// one is paired and kept.
    func confirm(_ link: PairLink) {
        pendingLink = nil
        Task { await pair(hub: link.hub, code: link.code) }
    }

    func pair(hub: String, code: String) async {
        if case .pairing = pairing { return }
        pairing = .pairing(hub: hub)
        switch await pairer.pair(hub: hub, code: code, deviceName: Self.deviceName) {
        case .failure(let failure):
            pairing = .failed(failure)
        case .success(let paired):
            do {
                // Replaces the key only once the new one is kept: a failure leaves the paired workspace as it was.
                try store.save(paired)
            } catch {
                pairing = .failed(PairFailure(message: "This iPhone couldn't keep the workspace's key in its keychain.", fix: "Show a new code on the workspace and try again."))
                return
            }
            pairing = .idle
            workspace?.disconnect()
            path = []
            connect(paired)
        }
    }

    /// Forgets the workspace: its key leaves the keychain and the app goes back to pairing.
    func unpair() {
        workspace?.disconnect()
        workspace = nil
        handsFree.close()
        handsFree = HandsFree(model: self, workspace: nil)
        path = []
        store.clear()
        pairing = .idle
    }

    /// Back in front.
    func wake() { workspace?.wake() }

    private func connect(_ paired: PairedWorkspace) {
        let workspace = Workspace.connect(paired)
        workspace.onLeadMessage = { [weak self] bot, message in self?.handsFree.announce(message, from: bot) }
        self.workspace = workspace
        handsFree.close()
        handsFree = HandsFree(model: self, workspace: workspace)
    }

    /// The name the workspace lists this device under.
    private static var deviceName: String { "Glasses on \(UIDevice.current.name)" }

    // MARK: - Hands-free

    /// Puts a bot's chat on screen, as the one spoken to.
    func go(to ref: ProjectRef) {
        guard path.last != ref else { return }
        path = [ref]
    }
}
