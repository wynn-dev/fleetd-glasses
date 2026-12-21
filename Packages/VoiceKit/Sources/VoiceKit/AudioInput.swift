@preconcurrency import AVFoundation

/// A run of captured audio. The buffer is never written to after it is made, so it may cross between tasks.
public struct AudioChunk: @unchecked Sendable {
    public let buffer: AVAudioPCMBuffer

    public init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    /// How much sound it holds.
    public var duration: Duration {
        let rate = buffer.format.sampleRate
        return rate > 0 ? .seconds(Double(buffer.frameLength) / rate) : .zero
    }
}

/// Where the listener hears from: the microphone in the app, a file or a script in tests and on a simulator.
public protocol AudioInput: Sendable {
    /// Starts capturing. The stream ends at `stop()` or when the source runs out, and throws when the source is cut
    /// off or fails: what was heard until then is not a finished utterance.
    func start() async throws -> AsyncThrowingStream<AudioChunk, any Error>
    func stop()
}

/// The microphone, through whatever input the app's audio session routes: the glasses over Bluetooth, or the phone.
/// It never touches the session itself; the app must have made it active and able to record.
public final class MicrophoneInput: AudioInput, @unchecked Sendable {
    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var continuation: AsyncThrowingStream<AudioChunk, any Error>.Continuation?
    private var observer: (any NSObjectProtocol)?

    public init() {}

    deinit { stop() }

    public func start() async throws -> AsyncThrowingStream<AudioChunk, any Error> {
        guard await VoicePermissions.requestMicrophone() else { throw VoiceError.microphoneDenied }
        stop()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        // A session that can't record reports an input with no channels; tapping it would raise.
        guard format.sampleRate > 0, format.channelCount > 0 else { throw VoiceError.noMicrophone }
        let (stream, continuation) = AsyncThrowingStream<AudioChunk, any Error>.makeStream()
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            continuation.yield(AudioChunk(buffer))
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw VoiceError.failed(error.localizedDescription)
        }
        // The route changed under us (the glasses connected or dropped): the person may have been cut off mid
        // sentence, so this is a failure, never a finished utterance. Off the engine's own thread, which mustn't be
        // made to wait on itself.
        let observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            guard let self else { return }
            DispatchQueue.global(qos: .userInitiated).async { self.finish(throwing: VoiceError.interrupted) }
        }
        lock.withLock {
            self.engine = engine
            self.continuation = continuation
            self.observer = observer
        }
        return stream
    }

    public func stop() {
        finish(throwing: nil)
    }

    private func finish(throwing error: (any Error)?) {
        let (engine, continuation, observer) = lock.withLock {
            defer { (self.engine, self.continuation, self.observer) = (nil, nil, nil) }
            return (self.engine, self.continuation, self.observer)
        }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        continuation?.finish(throwing: error)
    }
}

/// A recording played to the listener in place of the microphone, as fast as it reads: for tests, and for trying the
/// app on a simulator with no one to talk to it. Listen with `silenceTimeout: nil`, since it runs ahead of real time.
public final class AudioFileInput: AudioInput, @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var task: Task<Void, Never>?

    public init(url: URL) {
        self.url = url
    }

    public func start() async throws -> AsyncThrowingStream<AudioChunk, any Error> {
        stop()
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            throw VoiceError.failed(error.localizedDescription)
        }
        let (stream, continuation) = AsyncThrowingStream<AudioChunk, any Error>.makeStream()
        let task = Task {
            let format = file.processingFormat
            do {
                while !Task.isCancelled, file.framePosition < file.length,
                      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) {
                    try file.read(into: buffer)
                    guard buffer.frameLength > 0 else { break }
                    continuation.yield(AudioChunk(buffer))
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: VoiceError.failed(error.localizedDescription))
            }
        }
        lock.withLock { self.task = task }
        return stream
    }

    public func stop() {
        lock.withLock { task }?.cancel()
    }
}
