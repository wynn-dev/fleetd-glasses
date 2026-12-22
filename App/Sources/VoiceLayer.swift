import GlassesKit
import Observation
import VoiceKit

/// VoiceKit behind the app's `VoiceLink`: on-device transcription in, the system's voice out, both through the
/// glasses when they are connected (GlassesAudio routes the audio session to them), else the phone.
@MainActor @Observable
final class VoiceLayer: VoiceLink {
    private(set) var isListening = false
    var isAvailable: Bool { true }

    @ObservationIgnored private let listener = VoiceListener()
    @ObservationIgnored private let speaker = VoiceSpeaker()
    /// Whether a reply was spoken since the workspace last changed: "repeat" says only this workspace's.
    @ObservationIgnored private var canRepeat = false
    /// The connected glasses' Bluetooth name, for routing: nil on the phone alone.
    @ObservationIgnored private let glassesName: @MainActor () -> String?

    init(glassesName: @escaping @MainActor () -> String?) {
        self.glassesName = glassesName
    }

    func listen(hints: [String], heard: @escaping @MainActor (String) -> Void) async throws -> String? {
        // The person talking cuts off whatever was being said.
        speaker.interrupt()
        route()
        isListening = true
        defer { isListening = false }
        for await event in listener.start(hints: hints) {
            switch event {
            case .partial(let text):
                heard(text)
            case .final(let text):
                let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
                return words.isEmpty ? nil : words
            case .failed(let error):
                throw error
            }
        }
        return nil
    }

    func stopListening() { listener.stop() }

    func speak(_ text: String) {
        canRepeat = true
        route()
        speaker.speak(text)
    }

    func say(_ line: String) {
        route()
        speaker.say(line)
    }

    func repeatLast() -> Bool { canRepeat && speaker.repeatLast() }

    func hush() { speaker.interrupt() }

    func forget() {
        speaker.interrupt()
        canRepeat = false
    }

    /// Sends the audio through the glasses when they are connected, else the phone's speaker and microphone.
    private func route() {
        try? GlassesAudio.configure(glassesName: glassesName())
    }
}
