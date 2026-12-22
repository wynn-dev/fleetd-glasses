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
    /// The bots list's navigation: the chat on screen, when one is.
    var path: [ProjectRef] = [] {
        // Its kept messages are in place before its first frame.
        didSet { if let ref = path.last, ref != oldValue.last { workspace?.restore(ref) } }
    }
    /// The workspace has been out of reach long enough to say so: a link that comes right back, as one does after each
    /// return to the app, isn't worth a word.
    private(set) var away = false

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
        if let paired = store.load() { connect(paired.active) }
    }

    /// The chat on screen: its lead's replies are spoken and shown on the glasses.
    var activeBot: ProjectRef? { path.last }

    // MARK: - Pairing

    /// The glasses toolkit returns here after registration.
    func open(_ url: URL) {
        guard url.scheme == "fleetdglasses" else { return }
        #if targetEnvironment(simulator)
        // `fleetdglasses://say?text=…`: an utterance as if heard, for a simulator with no microphone. Never on an
        // iPhone, where any app or page could open it and speak for the wearer.
        if url.host() == "say", let text = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "text" })?.value {
            handsFree.simulate(text)
            return
        }
        #endif
        Task { _ = await glasses.handle(url) }
    }

    func pair(_ link: PairLink) async {
        if case .pairing = pairing { return }
        switch link {
        case .workspace(let hub, _): pairing = .pairing(hub: hub)
        case .cloud: pairing = .pairing(hub: "fleetd cloud")
        }
        switch await pairer.pair(link, deviceName: Self.deviceName) {
        case .failure(let failure):
            pairing = .failed(failure)
        case .success(let paired):
            do {
                try store.save(paired)
            } catch {
                pairing = .failed(PairFailure(message: "This iPhone couldn't keep the workspace's key in its keychain.", fix: "Show a new code on the workspace and try again."))
                return
            }
            pairing = .idle
            workspace?.disconnect()
            Pictures.forget()
            path = []
            connect(paired.active)
        }
    }

    /// Drops the whole sign-in from the Keychain and returns to pairing.
    func unpair() {
        workspace?.disconnect()
        Pictures.forget()
        workspace = nil
        handsFree.close()
        handsFree = HandsFree(model: self, workspace: nil)
        path = []
        store.clear()
        pairing = .idle
    }

    /// Back in front: the glasses' display too, if the wearer closed it.
    func wake() {
        workspace?.wake()
        glasses.reopen()
    }

    /// The app leaves the screen: what was written is kept before it may be ended.
    func rest() { workspace?.settle() }

    /// Follows the workspace's link, as `away`.
    func watchLink() async {
        guard let workspace, workspace.phase != .live else { return away = false }
        try? await Task.sleep(for: .seconds(2))
        if !Task.isCancelled { away = true }
    }

    private func connect(_ paired: PairedWorkspace) {
        let workspace = Workspace.connect(paired, store: ChatStore(hub: paired.hub))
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
