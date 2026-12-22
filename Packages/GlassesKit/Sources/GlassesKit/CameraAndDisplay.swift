import MWDATCamera
import MWDATCore
import MWDATDisplay
import UIKit

extension MetaGlassesDevice {
    public func capturePhoto() async throws -> Data {
        guard !capturing else { throw GlassesError.busy }
        capturing = true
        defer { capturing = false }
        let current = try activeSession()
        let wearables = Wearables.shared
        if try await wearables.checkPermissionStatus(.camera) != .granted {
            guard try await wearables.requestPermission(.camera) == .granted else {
                throw GlassesError.cameraDenied
            }
        }
        try Task.checkCancellation()
        guard let camera = try current.addCamera() else { throw GlassesError.disconnected }
        let photo = camera.photo
        let (result, capture) = AsyncThrowingStream<Data, Error>.makeStream()
        let listeners = [
            photo.photoDataPublisher.listen { capture.yield($0.imageData) },
            photo.errorPublisher.listen { capture.finish(throwing: $0) },
            photo.statePublisher.listen { [weak photo] state in
                if state == .started { photo?.capturePhoto() }
            },
            current.statePublisher.listen { state in
                if state == .stopped { capture.finish(throwing: GlassesError.disconnected) }
            }
        ]
        defer {
            photo.stop()
            camera.stop()
            Task { for listener in listeners { await listener.cancel() } }
        }
        photo.start()
        let bytes = try await first(result, capture, timeout: .seconds(60))
        guard let image = UIImage(data: bytes), let jpeg = image.jpegData(compressionQuality: 0.9) else {
            throw GlassesError.invalidImage
        }
        return jpeg
    }

    /// Shows a screen, replacing the one before. Nothing is sent to a display the wearer closed, unless the screen is
    /// one that brings it back.
    public func show(_ screen: GlassesScreen) async throws {
        guard !presenting else { throw GlassesError.busy }
        presenting = true
        defer { presenting = false }
        let current = try activeSession()
        guard current.device?.supportsDisplay() == true else { throw GlassesError.displayUnsupported }
        let image = try screen.image.map { data in
            guard let image = UIImage(data: data) else { throw GlassesError.invalidImage }
            return image.fitted(width: GlassesScreen.Layout.image.width, height: GlassesScreen.Layout.image.height)
        }
        if display?.state == .stopped || display?.state == .stopping {
            guard screen.wakes else { throw GlassesError.displayClosed }
            display = nil
        }
        let surface = try display ?? current.addDisplay()
        display = surface
        if surface.state != .started {
            let (result, ready) = AsyncThrowingStream<Void, Error>.makeStream()
            let token = surface.statePublisher.listen { state in
                if state == .started { ready.yield(()) }
            }
            defer { Task { await token.cancel() } }
            surface.start()
            do {
                try await first(result, ready)
            } catch {
                surface.stop()
                display = nil
                throw error
            }
        }
        try await surface.send(screen.view(image: image) { [events] control in
            events.yield(.press(control, screen: screen.id))
        })
    }
}

private extension UIImage {
    /// Shrunk to fit whole, a pixel to a point: the display draws a photo at its own size.
    func fitted(width: Double, height: Double) -> UIImage {
        let scale = min(1, width / max(size.width, 1), height / max(size.height, 1))
        let fitted = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: fitted, format: format).image { _ in draw(in: CGRect(origin: .zero, size: fitted)) }
    }
}
