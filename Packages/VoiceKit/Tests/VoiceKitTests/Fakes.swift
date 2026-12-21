import AVFoundation
import Foundation
@testable import VoiceKit

/// A microphone the test plays sound into, by the second. Nothing here waits on a clock.
final class ScriptedAudio: AudioInput, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<AudioChunk, any Error>.Continuation?
    private var early: [AudioChunk] = []
    private var failure: VoiceError?
    private var startCount = 0

    var isCapturing: Bool { lock.withLock { continuation != nil } }
    var starts: Int { lock.withLock { startCount } }

    func fail(with error: VoiceError) { lock.withLock { failure = error } }

    func start() async throws -> AsyncThrowingStream<AudioChunk, any Error> {
        let (stream, continuation) = AsyncThrowingStream<AudioChunk, any Error>.makeStream()
        let waiting = try lock.withLock {
            if let failure { throw failure }
            startCount += 1
            self.continuation = continuation
            defer { early = [] }
            return early
        }
        waiting.forEach { continuation.yield($0) }
        return stream
    }

    func stop() {
        lock.withLock {
            defer { continuation = nil }
            return continuation
        }?.finish()
    }

    /// The microphone goes away mid-utterance, as when the glasses disconnect.
    func cutOff() {
        lock.withLock {
            defer { continuation = nil }
            return continuation
        }?.finish(throwing: VoiceError.interrupted)
    }

    /// The person makes `seconds` of sound. Sound made before the listener is ready is heard once it is.
    func play(_ seconds: Double) {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * 16_000))!
        buffer.frameLength = buffer.frameCapacity
        let chunk = AudioChunk(buffer)
        let live = lock.withLock {
            if continuation == nil { early.append(chunk) }
            return continuation
        }
        live?.yield(chunk)
    }
}

/// A transcriber that says what the script tells it to after the first, second, … piece of audio, and the final
/// transcript once the audio ends.
struct ScriptedTranscriber: Transcriber {
    struct Broken: Error, LocalizedError {
        var errorDescription: String? { "The model fell over." }
    }

    final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var value: [[String]] = []
        var hints: [[String]] { lock.withLock { value } }
        func add(_ hints: [String]) { lock.withLock { value.append(hints) } }
    }

    var after: [Int: String] = [:]
    var final: String?
    var breaksAt: Int?
    let seen = Seen()

    func transcribe(_ audio: AsyncStream<AudioChunk>, hints: [String]) -> AsyncThrowingStream<String, any Error> {
        seen.add(hints)
        return AsyncThrowingStream { continuation in
            let task = Task {
                var pieces = 0
                var last: String?
                for await _ in audio {
                    pieces += 1
                    if pieces == breaksAt { return continuation.finish(throwing: Broken()) }
                    if let text = after[pieces] {
                        last = text
                        continuation.yield(text)
                    }
                }
                if let text = final ?? last { continuation.yield(text) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// A voice that says nothing aloud and ends when the test says so.
@MainActor
final class SilentVoice: SpeechVoice {
    var onFinish: (@MainActor () -> Void)?
    private(set) var said: [String] = []
    private(set) var stops = 0

    func say(_ text: String) { said.append(text) }
    func stop() { stops += 1 }
    /// What was being said comes to its end.
    func finish() { onFinish?() }
}
