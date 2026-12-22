import Foundation
import GlassesKit
import Observation

// Where the glasses and the voice plug in. The app talks only to these two protocols: GlassesLayer and VoiceLayer
// adapt GlassesKit and VoiceKit to them, and AppModel takes them at launch (FleetdGlassesApp). The no-op ones below
// keep every screen working on a phone alone, and in previews.

/// The glasses as the app sees them.
public enum GlassesStatus: Equatable, Sendable {
    /// No glasses layer in this build, or the person chose the phone alone.
    case unavailable
    /// Paired with none, or none in reach.
    case disconnected
    case registering
    case searching
    case connecting
    case paused
    case connected(name: String, battery: Int?)
    /// Connecting stopped on something the person fixes: Meta AI's developer mode, registration, a permission.
    case needsSetup(reason: String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

/// What the person did on the glasses or the Neural Band.
public enum GlassesInput: Equatable, Sendable {
    /// A pinch on a button or a row of the display, and the screen it was on.
    case press(String, screen: String)
    /// A pinch, or a tap on the touchpad, on glasses without a display.
    case select
    /// Back, on glasses without a display.
    case back
    /// The glasses' own button: push-to-talk.
    case action
}

/// The glasses: their state, their display, their camera. Implementations are @Observable, so the status chip follows.
@MainActor
public protocol GlassesLink: AnyObject {
    var status: GlassesStatus { get }
    /// The screen on the display now, as sent to it: the phone's preview draws the same.
    var shown: GlassesScreen? { get }
    /// Glasses made up by Meta's mock device kit, not real ones.
    var isSimulated: Bool { get }
    /// Whether the connected glasses have a display: camera-and-audio glasses don't.
    var hasDisplay: Bool { get }
    /// Called on each thing the person does on the glasses.
    var onInput: ((GlassesInput) -> Void)? { get set }
    /// Connects to the paired glasses, registering with Meta AI first when needed.
    func connect() async
    /// Shows a screen on the display, where the glasses have one, replacing the one before.
    func show(_ screen: GlassesScreen)
    /// Brings back a display the wearer closed.
    func reopen()
    /// A photo from the glasses' camera, as JPEG; nil when none was taken.
    func capturePhoto() async throws -> Data?
    /// Meta AI's way back into the app after registering. `true` when the URL was the glasses'.
    func handle(_ url: URL) async -> Bool
}

/// Speech in and out: through the glasses when connected, else the phone.
@MainActor
public protocol VoiceLink: AnyObject {
    /// Whether listening works in this build (permissions aside).
    var isAvailable: Bool { get }
    var isListening: Bool { get }
    /// Whether something is being said aloud.
    var isSpeaking: Bool { get }
    /// One utterance, transcribed; nil when nothing was said. `hints`: words to expect, such as the bots' names;
    /// `heard`: the words so far, each time they change.
    func listen(hints: [String], heard: @escaping @MainActor (String) -> Void) async throws -> String?
    /// Finishes the utterance being heard: `listen` returns what was said.
    func stopListening()
    /// Speaks a lead's reply (Markdown), after anything still being said. While it is being written it is given again as
    /// it grows, `finished` last: each sentence is said once, as soon as it is whole. A long one ends early, saying where
    /// the rest is: on the display, else on the phone.
    func speak(_ text: String, id: String, finished: Bool, onDisplay: Bool)
    /// Called with each sentence as it starts, and the id of the reply it is from (none for the app's own lines); then
    /// with neither, once nothing is left to say.
    var onSpeech: ((_ sentence: String?, _ reply: String?) -> Void)? { get set }
    /// Says a short line of the app's own, as written.
    func say(_ line: String)
    /// Says the last reply again. `false` when there is none.
    func repeatLast() -> Bool
    /// Stops talking at once, for good: a reply being said isn't taken up again.
    func hush()
    /// Stops speaking and forgets the last reply: the workspace changed, so "repeat" has nothing to say.
    func forget()
}

/// No glasses layer: the chip says so and the camera item stays off.
@MainActor @Observable
public final class NoGlasses: GlassesLink {
    public init() {}
    public var status: GlassesStatus { .unavailable }
    public var shown: GlassesScreen? { nil }
    public var isSimulated: Bool { false }
    public var hasDisplay: Bool { false }
    public var onInput: ((GlassesInput) -> Void)?
    public func connect() async {}
    public func show(_ screen: GlassesScreen) {}
    public func reopen() {}
    public func capturePhoto() async throws -> Data? { nil }
    public func handle(_ url: URL) async -> Bool { false }
}

/// No voice layer: the mic shows, dimmed.
@MainActor @Observable
public final class NoVoice: VoiceLink {
    public init() {}
    public var isAvailable: Bool { false }
    public var isListening: Bool { false }
    public var isSpeaking: Bool { false }
    public func listen(hints: [String], heard: @escaping @MainActor (String) -> Void) async throws -> String? { nil }
    public func stopListening() {}
    public func speak(_ text: String, id: String, finished: Bool, onDisplay: Bool) {}
    public var onSpeech: ((_ sentence: String?, _ reply: String?) -> Void)?
    public func say(_ line: String) {}
    public func repeatLast() -> Bool { false }
    public func hush() {}
    public func forget() {}
}
