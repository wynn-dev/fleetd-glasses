import Foundation
import Observation

// Where the glasses and the voice plug in. The app talks only to these two protocols; GlassesKit and VoiceKit
// provide the real ones, and AppModel takes them at launch (FleetdGlassesApp). Until then the no-op ones below keep
// every screen working on a phone alone.

/// The glasses as the app sees them.
public enum GlassesStatus: Equatable, Sendable {
    /// No glasses layer in this build.
    case unavailable
    /// Paired with none, or none in reach.
    case disconnected
    case connecting
    case connected(name: String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

/// What the glasses' display shows: a reply or an ask, glanceable.
public struct GlassesCard: Equatable, Sendable {
    /// The bot it comes from.
    public let title: String
    public let body: String
    /// An ask's answers, said or picked with the Neural Band; empty for a reply.
    public let options: [String]

    public init(title: String, body: String, options: [String] = []) {
        self.title = title
        self.body = body
        self.options = options
    }
}

/// The glasses: their state, their display, their camera. Implementations are @Observable, so the status chip follows.
@MainActor
public protocol GlassesLink: AnyObject {
    var status: GlassesStatus { get }
    /// Connects to the paired glasses, registering with Meta AI first when needed.
    func connect() async
    /// Shows a card on the display, where the glasses have one.
    func show(_ card: GlassesCard)
    /// A photo from the glasses' camera, as JPEG; nil when none was taken.
    func capturePhoto() async throws -> Data?
}

/// Speech in and out: through the glasses when connected, else the phone.
@MainActor
public protocol VoiceLink: AnyObject {
    /// Whether listening works in this build (permissions aside).
    var isAvailable: Bool { get }
    var isListening: Bool { get }
    /// One utterance, transcribed; nil when nothing was said or listening was stopped.
    func listen() async throws -> String?
    func stopListening()
    /// Speaks `text`, cutting off anything still being said.
    func speak(_ text: String)
}

/// No glasses layer: the chip says so and the camera item stays off.
@MainActor @Observable
public final class NoGlasses: GlassesLink {
    public init() {}
    public var status: GlassesStatus { .unavailable }
    public func connect() async {}
    public func show(_ card: GlassesCard) {}
    public func capturePhoto() async throws -> Data? { nil }
}

/// No voice layer: the mic shows, dimmed.
@MainActor @Observable
public final class NoVoice: VoiceLink {
    public init() {}
    public var isAvailable: Bool { false }
    public var isListening: Bool { false }
    public func listen() async throws -> String? { nil }
    public func stopListening() {}
    public func speak(_ text: String) {}
}
