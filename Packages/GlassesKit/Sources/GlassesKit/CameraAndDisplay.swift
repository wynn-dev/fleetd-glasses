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

    public func show(_ card: GlassesCard) async throws {
        guard !presenting else { throw GlassesError.busy }
        presenting = true
        defer { presenting = false }
        let current = try activeSession()
        guard current.device?.supportsDisplay() == true else { throw GlassesError.displayUnsupported }
        let image = card.image.flatMap { UIImage(data: $0) }
        if card.image != nil && image == nil { throw GlassesError.invalidImage }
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
        try await surface.send(
            FlexBox(spacing: 12) { [events] in
                Text(card.title, style: .heading)
                if let image { Image(image: image, sizePreset: .icon, cornerRadius: .medium) }
                // One text per line: the display runs a line break into a space, and an approval's command must
                // stand on its own line, apart from the sentence before it.
                for line in card.body.split(separator: "\n", omittingEmptySubsequences: true) {
                    Text(String(line))
                }
                if !card.options.isEmpty {
                    ButtonGroup {
                        for index in card.options.indices {
                            Button(label: card.options[index]) { events.yield(.option(index)) }
                        }
                    }
                }
            }.padding(24)
        )
    }
}
