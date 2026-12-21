import FleetdKit
import Foundation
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

    @ObservationIgnored private let store: CredentialStore
    @ObservationIgnored private let pairer: Pairing

    init(store: CredentialStore = KeychainCredentialStore(), glasses: GlassesLink = NoGlasses(), voice: VoiceLink = NoVoice(), pairer: Pairing = Pairing()) {
        self.store = store
        self.glasses = glasses
        self.voice = voice
        self.pairer = pairer
        if let paired = store.load() { connect(paired) }
    }

    /// Why pairing failed, when it did.
    var pairFailure: PairFailure? { if case .failed(let failure) = pairing { failure } else { nil } }

    /// The chat on screen: its lead's replies are spoken and shown on the glasses.
    var activeBot: ProjectRef? { path.last }

    // MARK: - Pairing

    /// A link the app was opened with: `fleetd://pair?…` pairs; anything else is ignored.
    func open(_ url: URL) {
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
        path = []
        store.clear()
        pairing = .idle
    }

    /// Back in front.
    func wake() { workspace?.wake() }

    private func connect(_ paired: PairedWorkspace) {
        let workspace = Workspace.connect(paired)
        workspace.onLeadMessage = { [weak self] bot, message in self?.leadSaid(message, in: bot) }
        self.workspace = workspace
    }

    /// The name the workspace lists this device under.
    private static var deviceName: String { "Glasses on \(UIDevice.current.name)" }

    // MARK: - Hands-free

    /// A lead's reply arrived live: in the chat on screen it is spoken, and shown on the glasses with its ask's options.
    private func leadSaid(_ message: ChatMessage, in bot: Bot) {
        guard bot.ref == activeBot else { return }
        let card = Self.card(for: message, from: bot)
        guard !card.body.isEmpty else { return }
        voice.speak(card.body)
        glasses.show(card)
    }

    /// What a message says, glanceable: its words and its first question's options.
    static func card(for message: ChatMessage, from bot: Bot) -> GlassesCard {
        var lines: [String] = []
        var options: [String] = []
        for bubble in message.bubbles {
            switch bubble {
            case .words(let words, _):
                lines.append(words)
            case .ask(let question, let opts, _, let dismissed) where !dismissed:
                lines.append(question)
                if options.isEmpty { options = opts }
            default:
                break
            }
        }
        return GlassesCard(title: bot.title, body: lines.joined(separator: "\n\n"), options: options)
    }
}
