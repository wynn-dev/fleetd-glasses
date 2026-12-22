import Foundation

/// What the listener hears, in order: the utterance so far each time it changes, then how it ended.
public enum ListenerEvent: Sendable, Equatable {
    /// The whole utterance so far. Replaces the one before.
    case partial(String)
    /// The finished utterance: after `stop()`, or once the person fell silent. Empty when nothing was said.
    case final(String)
    /// Listening couldn't start or broke off. What was heard until then is no finished utterance: never act on
    /// the partials before it.
    case failed(VoiceError)
}

/// Hears one utterance at a time: `start()` on push-to-talk, then `stop()` on release, or leave it to end by itself
/// once the person has stopped talking. On-device, through whatever microphone the app's audio session routes.
@MainActor
public final class VoiceListener {
    public struct Options: Sendable, Equatable {
        /// How long the person may pause before the utterance is taken as finished. `nil` listens until `stop()`.
        public var silenceTimeout: Duration?
        /// The same, once the words end as a sentence does (".", "?"): there is less to wait for.
        public var sentenceTimeout: Duration
        /// How long to wait for a first word before giving up with an empty utterance.
        public var noSpeechTimeout: Duration

        public init(silenceTimeout: Duration? = .milliseconds(1600), sentenceTimeout: Duration = .milliseconds(1000), noSpeechTimeout: Duration = .seconds(8)) {
            self.silenceTimeout = silenceTimeout
            self.sentenceTimeout = sentenceTimeout
            self.noSpeechTimeout = noSpeechTimeout
        }
    }

    public var options: Options
    public private(set) var isListening = false

    private let audio: any AudioInput
    private let transcriber: any Transcriber
    /// Counts utterances, so what's left of an old one can tell it is no longer the current one.
    private var current = 0
    private var capturing = false
    private var stopRequested = false
    /// Why the audio broke off, when it did not end by itself or at `stop()`.
    private var cutOff: VoiceError?
    private var silence = SilenceDetector(silenceTimeout: nil, noSpeechTimeout: .zero)
    private var hearing: Task<Void, Never>?
    private var pump: Task<Void, Never>?
    private var events: AsyncStream<ListenerEvent>.Continuation?

    public init(audio: any AudioInput = MicrophoneInput(), transcriber: any Transcriber = SystemTranscriber(), options: Options = Options()) {
        self.audio = audio
        self.transcriber = transcriber
        self.options = options
    }

    /// Starts hearing a new utterance, dropping one still being heard. The stream carries its partial transcripts,
    /// then one `final` or `failed`, and ends. `hints` are words to expect, such as the bots' names. Asks for the
    /// microphone the first time.
    @discardableResult
    public func start(hints: [String] = []) -> AsyncStream<ListenerEvent> {
        cancel()
        current += 1
        let utterance = current
        let (stream, continuation) = AsyncStream<ListenerEvent>.makeStream()
        events = continuation
        isListening = true
        stopRequested = false
        cutOff = nil
        silence = SilenceDetector(silenceTimeout: options.silenceTimeout, sentenceTimeout: options.sentenceTimeout, noSpeechTimeout: options.noSpeechTimeout)
        // Whoever reads the stream walked away: stop hearing.
        continuation.onTermination = { [weak self] reason in
            guard case .cancelled = reason else { return }
            Task { @MainActor in
                if self?.current == utterance { self?.cancel() }
            }
        }
        // One utterance at a time holds the audio input: the one before lets go of it first.
        let previous = hearing
        hearing = Task {
            await previous?.value
            await self.hear(utterance, hints: hints, into: continuation)
        }
        return stream
    }

    /// Push-to-talk released: finishes the utterance. Its `final` transcript follows on the stream.
    public func stop() {
        guard isListening else { return }
        stopRequested = true
        if capturing { audio.stop() }
    }

    /// Drops the utterance: the stream ends with no `final`.
    public func cancel() {
        guard isListening else { return }
        current += 1
        end()
    }

    private func end() {
        isListening = false
        capturing = false
        hearing?.cancel()
        pump?.cancel()
        pump = nil
        audio.stop()
        events?.finish()
        events = nil
    }

    private func hear(_ utterance: Int, hints: [String], into continuation: AsyncStream<ListenerEvent>.Continuation) async {
        var latest = ""
        var outcome: ListenerEvent
        do {
            let chunks = try await audio.start()
            // Cancelled while the system asked for the microphone.
            guard current == utterance else { return audio.stop() }
            capturing = true
            if stopRequested { audio.stop() }
            let (heard, feed) = AsyncStream<AudioChunk>.makeStream()
            pump = Task {
                do {
                    for try await chunk in chunks {
                        feed.yield(chunk)
                        self.silence.heard(chunk.duration)
                        if self.current == utterance, self.silence.isOver { break }
                    }
                } catch {
                    // The microphone was cut off: the words so far may be half a sentence ("Yes" of "Yes, but …").
                    if self.current == utterance { self.cutOff = VoiceError(error) }
                }
                if self.current == utterance { self.audio.stop() }
                feed.finish()
            }
            for try await text in transcriber.transcribe(heard, hints: hints) where text != latest {
                guard current == utterance else { return }
                latest = text
                silence.transcriptChanged(to: text)
                continuation.yield(.partial(text))
            }
            outcome = cutOff.map { .failed($0) } ?? .final(latest)
        } catch {
            outcome = .failed(VoiceError(error))
        }
        guard current == utterance else { return }
        continuation.yield(outcome)
        end()
    }
}

/// Decides when an utterance is over, by the clock of the audio itself: the person has said something and the
/// transcript hasn't changed for the silence timeout, or nothing was said for the no-speech timeout. Listening to
/// the transcript, not the loudness, keeps a noisy street from holding the microphone open.
struct SilenceDetector {
    let silenceTimeout: Duration?
    let sentenceTimeout: Duration
    let noSpeechTimeout: Duration
    private var position = Duration.zero
    private var lastChange: Duration?
    private var endsSentence = false
    /// The words heard last, without marks.
    private var words = ""

    init(silenceTimeout: Duration?, sentenceTimeout: Duration? = nil, noSpeechTimeout: Duration) {
        self.silenceTimeout = silenceTimeout
        self.sentenceTimeout = sentenceTimeout ?? silenceTimeout ?? .zero
        self.noSpeechTimeout = noSpeechTimeout
    }

    mutating func heard(_ duration: Duration) {
        position += duration
    }

    mutating func transcriptChanged(to text: String = "") {
        endsSentence = text.last.map { ".?!".contains($0) } ?? false
        // The recognizer adds marks and capitals about a second after the words: the person has been silent since those.
        let heard = text.lowercased().filter { $0.isLetter || $0.isNumber }
        if lastChange != nil, heard == words, !heard.isEmpty { return }
        words = heard
        lastChange = position
    }

    var isOver: Bool {
        guard let silenceTimeout else { return false }
        guard let lastChange else { return position >= noSpeechTimeout }
        return position - lastChange >= (endsSentence ? min(sentenceTimeout, silenceTimeout) : silenceTimeout)
    }
}
