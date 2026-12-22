import Foundation

public protocol GlassesDevice: Sendable {
    var state: AsyncStream<GlassesState> { get }
    var gestures: AsyncStream<GlassesGesture> { get }
    func connect() async throws
    func capturePhoto() async throws -> Data
    func show(_ screen: GlassesScreen) async throws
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
    /// A pinch on a control or a row of the display, by its id, and the id of the screen it was on.
    case press(String, screen: String)
    case up, down, left, right, select, back, action, capture
    case drag(dx: Float, dy: Float)
}

public enum GlassesError: LocalizedError, Equatable {
    case disconnected, busy, timedOut, cameraDenied, invalidImage, displayUnsupported, displayClosed, registrationEnded

    public var errorDescription: String? {
        switch self {
        case .disconnected: "Put on your glasses and reconnect."
        case .busy: "Another glasses operation is in progress."
        case .timedOut: "The glasses didn’t respond. Check the connection in Meta AI."
        case .registrationEnded: "Meta AI ended registration without approving Glasses. Turn on Developer Mode and try again."
        case .cameraDenied: "Allow camera access in Meta AI."
        case .invalidImage: "The image couldn’t be read."
        case .displayUnsupported: "These glasses don’t have a display."
        case .displayClosed: "The display was closed on the glasses."
        }
    }
}
