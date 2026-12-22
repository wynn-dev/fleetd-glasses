#if DEBUG || targetEnvironment(simulator)
import MWDATMockDevice
import UIKit

@MainActor
public final class MockGlassesDevice: MetaGlassesDevice {
    private let model: GlassesModel
    private var glasses: (any MockGlasses)?
    private let file = URL.temporaryDirectory.appending(path: "\(UUID()).jpg")

    public init(supportsDisplay: Bool = true) {
        model = supportsDisplay ? .metaRayBanDisplay : .rayBanMeta
        super.init()
    }

    override func prepareDevice() throws {
        if glasses == nil {
            let kit = MockDeviceKit.shared
            kit.enable()
            let device = try kit.pairGlasses(model: model)
            glasses = device
            try Self.testImage().write(to: file)
            device.services.cameraCapture.setCapturedPhoto(fileURL: file)
        }
        glasses?.powerOn()
        glasses?.unfold()
        glasses?.don()
        glasses?.setBatteryLevel(82)
    }

    public func displayPreview() -> UIView? {
        glasses?.services.display.createPreviewView()
    }

    /// What the mock display was last sent, as Meta's test server tells it: the components the display draws, as JSON.
    public func content() async throws -> Data {
        let port = try await MockDeviceKit.shared.startTestServer()
        let (data, _) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/display-preview/content")!)
        let content = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let payload = (content?["payload"] as? String).flatMap({ Data(base64Encoded: $0) }) else { throw URLError(.cannotParseResponse) }
        return payload
    }

    /// A Neural Band gesture on the mock glasses, delivered through the SDK's input stream as real ones are.
    public func neuralBand(_ gesture: GlassesGesture) {
        guard let input = glasses?.services.input else { return }
        switch gesture {
        case .left: input.navLeft(source: .neuralBand)
        case .right: input.navRight(source: .neuralBand)
        case .up: input.navUp(source: .neuralBand)
        case .down: input.navDown(source: .neuralBand)
        case .back: input.back(source: .neuralBand)
        default: input.select(source: .neuralBand)
        }
    }

    public func disconnect() async {
        reset()
        glasses?.powerOff()
        glasses = nil
        await MockDeviceKit.shared.disable()
        try? FileManager.default.removeItem(at: file)
    }

    private static func testImage() -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 960, height: 640), format: format)
        return renderer.jpegData(withCompressionQuality: 0.95) { context in
            UIColor(white: 0.94, alpha: 1).setFill()
            context.fill(context.format.bounds)
            let colors: [UIColor] = [.systemYellow, .systemTeal, .systemGreen, .systemPink, .systemRed, .systemBlue]
            for (index, color) in colors.enumerated() {
                color.setFill()
                context.fill(CGRect(x: 48 + index * 144, y: 48, width: 144, height: 340))
            }
            ("CAMERA TEST   /   01" as NSString).draw(at: CGPoint(x: 48, y: 440), withAttributes: [
                .font: UIFont.monospacedSystemFont(ofSize: 66, weight: .bold), .foregroundColor: UIColor.black
            ])
            ("META RAY-BAN  •  SIMULATOR" as NSString).draw(at: CGPoint(x: 50, y: 540), withAttributes: [
                .font: UIFont.monospacedSystemFont(ofSize: 32, weight: .regular), .foregroundColor: UIColor.darkGray
            ])
        }
    }
}
#endif
