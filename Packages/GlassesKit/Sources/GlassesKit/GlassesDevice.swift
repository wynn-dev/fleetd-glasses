import Foundation

public protocol GlassesDevice: Sendable {
    var state: AsyncStream<GlassesState> { get }
    var gestures: AsyncStream<GlassesGesture> { get }
    func connect() async throws
    func capturePhoto() async throws -> Data
    func show(_ card: GlassesCard) async throws
}

public enum GlassesState: Sendable, Equatable {
    case disconnected
    case registering
    case searching
    case connecting
    case paused
    case connected(name: String, battery: Int?)
    case needsSetup(reason: String)
}

public enum GlassesGesture: Sendable, Equatable {
    case option(Int)
    case up, down, left, right, select, back, action, capture
    case drag(dx: Float, dy: Float)
}

public struct GlassesCard: Sendable, Equatable {
    public let title: String
    public let body: String
    public let options: [String]
    public let image: Data?

    public init(title: String, body: String, options: [String] = [], image: Data? = nil) {
        self.title = title
        self.body = body
        self.options = options
        self.image = image
    }
}

public enum GlassesError: LocalizedError, Equatable {
    case disconnected, busy, timedOut, cameraDenied, invalidImage, displayUnsupported, registrationEnded

    public var errorDescription: String? {
        switch self {
        case .disconnected: "Put on your glasses and reconnect."
        case .busy: "Another glasses operation is in progress."
        case .timedOut: "The glasses didn’t respond. Check the connection in Meta AI."
        case .registrationEnded: "Meta AI ended registration without approving Glasses. Turn on Developer Mode and try again."
        case .cameraDenied: "Allow camera access in Meta AI."
        case .invalidImage: "The image couldn’t be read."
        case .displayUnsupported: "These glasses don’t have a display."
        }
    }
}
