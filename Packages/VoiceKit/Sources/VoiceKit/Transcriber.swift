@preconcurrency import AVFoundation
import Speech

/// Turns audio into words. The system's engines in the app; a script in tests.
public protocol Transcriber: Sendable {
    /// Transcribes `audio` until it ends. Each element is the whole utterance so far, sent again each time it
    /// changes; once the audio ends, the last element is the finished transcript and the stream ends. `hints` are
    /// words the person is likely to say, such as bot names.
    func transcribe(_ audio: AsyncStream<AudioChunk>, hints: [String]) -> AsyncThrowingStream<String, any Error>
}

/// On-device transcription with the system's best engine: SpeechAnalyzer where the device and language have it,
/// else SFSpeechRecognizer kept on the device.
public struct SystemTranscriber: Transcriber {
    public var locale: Locale
    /// Lets the older recognizer send audio to Apple when the device can't transcribe the language itself. Off on a
    /// device: what the person says stays on it, and listening fails with `recognitionUnavailable` instead. On by
    /// default on a simulator, which has no speech models of its own, so the app can be tried there.
    public var allowsServerRecognition: Bool

    public static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    public init(locale: Locale = .current, allowsServerRecognition: Bool = SystemTranscriber.isSimulator) {
        self.locale = locale
        self.allowsServerRecognition = allowsServerRecognition
    }

    public func transcribe(_ audio: AsyncStream<AudioChunk>, hints: [String]) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let engine: any Transcriber
                    if SpeechTranscriber.isAvailable, let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
                        engine = AnalyzerTranscriber(locale: supported)
                    } else {
                        engine = RecognizerTranscriber(locale: locale, allowsServerRecognition: allowsServerRecognition)
                    }
                    for try await text in engine.transcribe(audio, hints: hints) { continuation.yield(text) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// SpeechAnalyzer with a SpeechTranscriber: the system's newest on-device model, with results as the person speaks.
struct AnalyzerTranscriber: Transcriber {
    /// A locale SpeechTranscriber supports.
    let locale: Locale

    func transcribe(_ audio: AsyncStream<AudioChunk>, hints: [String]) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
                    // The language's model, fetched by the system the first time it is used.
                    if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                        try await request.downloadAndInstall()
                    }
                    let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .lingering))
                    if !hints.isEmpty {
                        let context = AnalysisContext()
                        context.contextualStrings[.general] = hints
                        try await analyzer.setContext(context)
                    }
                    let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
                    let (inputs, feed) = AsyncStream<AnalyzerInput>.makeStream()
                    try await analyzer.start(inputSequence: inputs)

                    // Finished text only grows; the rest is the model's current guess and is replaced as it listens.
                    let results = Task {
                        var finished = ""
                        do {
                            for try await result in transcriber.results {
                                let text = String(result.text.characters)
                                if result.isFinal { finished += text }
                                let whole = result.isFinal ? finished : finished + text
                                continuation.yield(whole.trimmingCharacters(in: .whitespacesAndNewlines))
                            }
                        } catch {
                            continuation.finish(throwing: error)
                        }
                    }
                    let converter = BufferConverter()
                    for await chunk in audio {
                        feed.yield(AnalyzerInput(buffer: try converter.convert(chunk.buffer, to: format)))
                    }
                    feed.finish()
                    if Task.isCancelled {
                        results.cancel()
                        await analyzer.cancelAndFinishNow()
                    } else {
                        try await analyzer.finalizeAndFinishThroughEndOfInput()
                        await results.value
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Converts the microphone's audio to the format the model wants.
private final class BufferConverter {
    private var converter: AVAudioConverter?

    func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat?) throws -> AVAudioPCMBuffer {
        guard let format, buffer.format != format else { return buffer }
        if converter == nil || converter?.inputFormat != buffer.format || converter?.outputFormat != format {
            converter = AVAudioConverter(from: buffer.format, to: format)
            // No priming: it would hold back the first samples of every buffer.
            converter?.primeMethod = .none
        }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1
        guard let converter, let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            throw VoiceError.failed("The microphone's audio format isn't supported.")
        }
        var failure: NSError?
        nonisolated(unsafe) var pending: AVAudioPCMBuffer? = buffer
        let status = converter.convert(to: converted, error: &failure) { _, inputStatus in
            defer { pending = nil }
            inputStatus.pointee = pending == nil ? .noDataNow : .haveData
            return pending
        }
        guard status != .error else {
            throw VoiceError.failed(failure?.localizedDescription ?? "The microphone's audio couldn't be converted.")
        }
        return converted
    }
}

/// SFSpeechRecognizer, for devices and languages SpeechAnalyzer doesn't cover.
struct RecognizerTranscriber: Transcriber {
    let locale: Locale
    let allowsServerRecognition: Bool

    func transcribe(_ audio: AsyncStream<AudioChunk>, hints: [String]) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let run = Run()
            let task = Task {
                guard await VoicePermissions.requestSpeechRecognition() else {
                    return continuation.finish(throwing: VoiceError.speechRecognitionDenied)
                }
                guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable,
                      recognizer.supportsOnDeviceRecognition || allowsServerRecognition else {
                    return continuation.finish(throwing: VoiceError.recognitionUnavailable)
                }
                let request = SFSpeechAudioBufferRecognitionRequest()
                request.shouldReportPartialResults = true
                request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
                request.addsPunctuation = true
                request.contextualStrings = hints
                let recognition = recognizer.recognitionTask(with: request) { result, error in
                    if let result {
                        continuation.yield(result.bestTranscription.formattedString)
                        if result.isFinal { continuation.finish() }
                    } else if run.audioEnded || Self.isNoSpeech(error) {
                        // Once the audio is over, an error only says there was nothing more to hear.
                        continuation.finish()
                    } else if let error {
                        continuation.finish(throwing: error)
                    }
                }
                run.set(recognition)
                for await chunk in audio { request.append(chunk.buffer) }
                run.endAudio()
                request.endAudio()
            }
            continuation.onTermination = { reason in
                task.cancel()
                if case .cancelled = reason { run.cancel() }
            }
        }
    }

    /// The recognizer's own "no speech detected": an empty utterance, not a failure.
    private static func isNoSpeech(_ error: (any Error)?) -> Bool {
        guard let error = error as NSError? else { return false }
        return error.domain == "kAFAssistantErrorDomain" && error.code == 1110
    }

    /// What one recognition shares between the task feeding it and the system's callbacks.
    private final class Run: @unchecked Sendable {
        private let lock = NSLock()
        private var recognition: SFSpeechRecognitionTask?
        private var ended = false
        private var cancelled = false

        var audioEnded: Bool { lock.withLock { ended } }

        func endAudio() { lock.withLock { ended = true } }

        func set(_ recognition: SFSpeechRecognitionTask) {
            let cancelNow = lock.withLock {
                self.recognition = recognition
                return cancelled
            }
            if cancelNow { recognition.cancel() }
        }

        func cancel() {
            lock.withLock {
                cancelled = true
                return recognition
            }?.cancel()
        }
    }
}
