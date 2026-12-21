@preconcurrency import AVFoundation
import Foundation
import Speech
import Testing
@testable import VoiceKit

/// The real engines end to end: the system's voice says a sentence into a file, and the listener hears it back
/// through SpeechAnalyzer. Off unless `VOICEKIT_LIVE=1`, since it needs the speech models of the machine it runs
/// on: a Mac or a real device. A simulator has none, so it is skipped there.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["VOICEKIT_LIVE"] == "1" && SpeechTranscriber.isAvailable))
struct LiveSpeech {
    @Test func theListenerHearsWhatTheSystemVoiceSays() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("voicekit-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        try await record("Tell Atlas to ship the release tonight.", to: url)

        let listener = VoiceListener(
            audio: AudioFileInput(url: url),
            transcriber: SystemTranscriber(locale: Locale(identifier: "en-US")),
            options: .init(silenceTimeout: nil)
        )
        var partials = 0
        var heard: ListenerEvent?
        for await event in listener.start(hints: ["Atlas"]) {
            if case .partial = event { partials += 1 } else { heard = event }
        }
        guard case .final(let transcript) = heard else {
            Issue.record("Listening ended with \(String(describing: heard))")
            return
        }
        #expect(partials > 0)
        #expect(Words.texts(transcript).contains("ship"))
        #expect(Words.texts(transcript).contains("release"))
        #expect(CommandParser.parse(transcript, context: VoiceContext(bots: ["Atlas"])) != nil)
    }

    /// Writes the sentence, as the system's voice says it, to an audio file.
    private func record(_ sentence: String, to url: URL) async throws {
        let synthesizer = AVSpeechSynthesizer()
        let utterance = AVSpeechUtterance(string: sentence)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        let writer = Writer(url: url)
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            synthesizer.write(utterance) { buffer in
                writer.take(buffer, done: done)
            }
        }
    }

    private final class Writer: @unchecked Sendable {
        private let url: URL
        private var file: AVAudioFile?
        private var finished = false

        init(url: URL) { self.url = url }

        func take(_ buffer: AVAudioBuffer, done: CheckedContinuation<Void, any Error>) {
            guard !finished else { return }
            // The synthesizer ends with an empty buffer.
            guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else {
                finished = true
                file = nil
                return done.resume()
            }
            do {
                if file == nil {
                    file = try AVAudioFile(forWriting: url, settings: pcm.format.settings, commonFormat: pcm.format.commonFormat, interleaved: pcm.format.isInterleaved)
                }
                try file?.write(from: pcm)
            } catch {
                finished = true
                done.resume(throwing: error)
            }
        }
    }
}
