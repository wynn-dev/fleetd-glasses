import GlassesKit
import SwiftUI

@main
struct Demo: App {
    @State private var glasses = MockGlassesDevice()
    @State private var status = "Connecting…"
    @State private var photo: UIImage?
    @State private var preview: UIView?

    var body: some Scene {
        WindowGroup {
            VStack(alignment: .leading, spacing: 16) {
                Text("Meta Ray-Ban Display").font(.title.bold())
                Label(status, systemImage: "eyeglasses").foregroundStyle(.mint)
                if let photo {
                    Text("MOCK CAMERA  /  JPEG").font(.caption.monospaced())
                    Image(uiImage: photo).resizable().scaledToFit().clipShape(.rect(cornerRadius: 12))
                }
                if let preview {
                    Text("GLASSES DISPLAY").font(.caption.monospaced())
                    GeometryReader { area in
                        let side = min(area.size.width, area.size.height)
                        Preview(view: preview)
                            .frame(width: side, height: side)
                            .clipShape(.rect(cornerRadius: 16))
                            .overlay { RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.25)) }
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(24)
            .preferredColorScheme(.dark)
            .task {
                guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
                do {
                    try await glasses.connect()
                    status = "Connected to Meta’s simulator"
                    let jpeg = try await glasses.capturePhoto()
                    photo = UIImage(data: jpeg)
                    preview = glasses.displayPreview()
                    try await glasses.show(GlassesScreen(
                        id: "photo", caption: "Camera check", heading: "Share it?", text: ["The test chart"], image: jpeg,
                        controls: [.init("send", "Send"), .init("cancel", "Cancel")]))
                } catch {
                    status = error.localizedDescription
                }
            }
        }
    }
}

private struct Preview: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}
