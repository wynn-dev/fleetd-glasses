import AVFoundation

/// What the speaker is doing, as it changes.
public enum SpeakerEvent: Sendable, Equatable {
    /// It started saying these words, a sentence of this reply when it is one with an id.
    case speaking(String, reply: String? = nil)
    /// It has nothing left to say: everything queued was said, or it was interrupted.
    case idle(interrupted: Bool)
}

/// The voice that says the words: the system's in the app, a silent one in tests.
@MainActor
public protocol SpeechVoice: AnyObject {
    /// Called once each time something said with `say` ends by itself or is cut off by the system (a phone call).
    /// Never after `stop()`.
    var onFinish: (@MainActor () -> Void)? { get set }
    func say(_ text: String)
    /// Stops at once.
    func stop()
}

/// Says the leads' replies, one after another, as words worth hearing. `interrupt()` when the person starts to talk.
@MainActor
public final class VoiceSpeaker {
    /// The most characters of one reply to say before "more on your phone".
    public var limit: Int
    public private(set) var isSpeaking = false
    /// The last reply said, as it was said, for "repeat".
    public private(set) var lastReply: String?
    /// What the speaker is doing, as it changes. For one reader.
    public let events: AsyncStream<SpeakerEvent>

    private let voice: any SpeechVoice
    private let report: AsyncStream<SpeakerEvent>.Continuation
    private var queue: [(text: String, reply: String?)] = []
    /// The replies said so far, by id: a sentence is said once, and nothing more of one that was cut off.
    private var progress: [String: Progress] = [:]

    private struct Progress {
        var said: [String] = []
        var length = 0
        /// Nothing more of it is said: it was said whole, reached the limit, or was interrupted.
        var isOver = false
    }

    public init(voice: (any SpeechVoice)? = nil, limit: Int = SpeechText.defaultLimit) {
        self.voice = voice ?? SystemVoice()
        self.limit = limit
        (events, report) = AsyncStream<SpeakerEvent>.makeStream()
        self.voice.onFinish = { [weak self] in self?.sayNext() }
    }

    /// Queues a lead's reply, cleaned of Markdown, a sentence at a time, up to the limit. One with nothing to say is
    /// skipped.
    ///
    /// A reply still being written is given again as it grows, with its `id` and `finished` false: each sentence is
    /// queued once, as soon as it is whole. `more` is said in place of what is over the limit.
    public func speak(_ reply: String, id: String? = nil, finished: Bool = true, more: String = SpeechText.more) {
        var progress = id.flatMap { self.progress[$0] } ?? Progress()
        guard !progress.isOver else { return }
        let sentences = finished ? SpeechText.sentences(reply) : SpeechText.ready(reply)
        // The final text may differ from the streamed one: it goes on after the last sentence said.
        let start = sentences.starts(with: progress.said) ? progress.said.count
            : progress.said.last.flatMap { sentences.lastIndex(of: $0) }.map { $0 + 1 } ?? min(progress.said.count, sentences.count)
        var next = Array(sentences[start...])
        while let sentence = next.first {
            guard progress.length + sentence.count <= limit else {
                let cut = progress.said.isEmpty ? [SpeechText.cut(sentence, limit: limit)] : []
                progress.said += cut + [more]
                (cut + [more]).forEach { enqueue($0, reply: id) }
                progress.isOver = true
                break
            }
            next.removeFirst()
            progress.said.append(sentence)
            progress.length += sentence.count + 1
            enqueue(sentence, reply: id)
        }
        if finished { progress.isOver = true }
        if !progress.said.isEmpty { lastReply = progress.said.joined(separator: " ") }
        if let id { self.progress[id] = progress }
    }

    /// Queues a short line of the app's own, said as written: "Sent to Atlas."
    public func say(_ line: String) {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        enqueue(text)
    }

    /// Says the last reply again, now. `false` when there is none.
    @discardableResult
    public func repeatLast() -> Bool {
        guard let lastReply else { return false }
        interrupt()
        enqueue(lastReply)
        return true
    }

    /// Stops and forgets the last reply too: it was another workspace's, so "repeat" has nothing to say.
    public func forget() {
        interrupt()
        lastReply = nil
    }

    /// The person barged in: stops mid-word and drops everything queued. A reply still being written isn't taken up again.
    public func interrupt() {
        queue = []
        for id in progress.keys { progress[id]?.isOver = true }
        guard isSpeaking else { return }
        voice.stop()
        isSpeaking = false
        report.yield(.idle(interrupted: true))
    }

    private func enqueue(_ text: String, reply: String? = nil) {
        queue.append((text, reply))
        if !isSpeaking { sayNext() }
    }

    private func sayNext() {
        guard !queue.isEmpty else {
            if isSpeaking { report.yield(.idle(interrupted: false)) }
            isSpeaking = false
            return
        }
        let (text, reply) = queue.removeFirst()
        isSpeaking = true
        report.yield(.speaking(text, reply: reply))
        voice.say(text)
    }
}

/// The system's speech synthesizer, with the best voice installed for the language. It plays through the app's audio
/// session, so it comes out of the glasses when the app has routed audio there.
@MainActor
public final class SystemVoice: NSObject, SpeechVoice, AVSpeechSynthesizerDelegate {
    public var onFinish: (@MainActor () -> Void)?

    private let synthesizer = AVSpeechSynthesizer()
    private let voice: AVSpeechSynthesisVoice?
    private var current: ObjectIdentifier?

    /// `language` is a BCP 47 code such as "en-US"; the system's own when `nil`.
    public init(language: String? = nil) {
        voice = Self.bestVoice(for: language ?? AVSpeechSynthesisVoice.currentLanguageCode())
        super.init()
        synthesizer.delegate = self
    }

    public func say(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        current = ObjectIdentifier(utterance)
        synthesizer.speak(utterance)
    }

    public func stop() {
        current = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    /// The most natural voice installed for the language: premium over enhanced over the compact default.
    static func bestVoice(for language: String) -> AVSpeechSynthesisVoice? {
        let base = language.split(separator: "-").first.map(String.init) ?? language
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { !$0.voiceTraits.contains(.isNoveltyVoice) }
        let exact = voices.filter { $0.language == language }
        let candidates = exact.isEmpty ? voices.filter { $0.language.hasPrefix(base + "-") || $0.language == base } : exact
        return candidates.max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language: language)
    }

    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        ended(ObjectIdentifier(utterance))
    }

    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        ended(ObjectIdentifier(utterance))
    }

    private nonisolated func ended(_ utterance: ObjectIdentifier) {
        Task { @MainActor in
            // One that `stop()` ended, or that was replaced since, isn't the current one any more.
            guard self.current == utterance else { return }
            self.current = nil
            self.onFinish?()
        }
    }
}
