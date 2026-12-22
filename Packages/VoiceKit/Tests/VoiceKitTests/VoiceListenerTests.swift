import Foundation
import Testing
@testable import VoiceKit

@MainActor
@Suite struct Listening {
    let audio = ScriptedAudio()

    private func listener(_ transcriber: ScriptedTranscriber, silence: Duration? = nil, noSpeech: Duration = .seconds(8)) -> VoiceListener {
        VoiceListener(audio: audio, transcriber: transcriber, options: .init(silenceTimeout: silence, noSpeechTimeout: noSpeech))
    }

    @Test func pushToTalkStreamsPartialsThenTheFinalTranscript() async {
        let transcriber = ScriptedTranscriber(after: [1: "Tell", 2: "Tell Atlas"], final: "Tell Atlas to ship it.")
        let listener = listener(transcriber)
        var events = listener.start(hints: ["Atlas", "Fleetd"]).makeAsyncIterator()
        #expect(listener.isListening)

        audio.play(0.5)
        #expect(await events.next() == .partial("Tell"))
        audio.play(0.5)
        #expect(await events.next() == .partial("Tell Atlas"))
        #expect(audio.isCapturing)

        listener.stop()
        #expect(await events.next() == .partial("Tell Atlas to ship it."))
        #expect(await events.next() == .final("Tell Atlas to ship it."))
        #expect(await events.next() == nil)
        #expect(!listener.isListening)
        #expect(!audio.isCapturing)
        #expect(transcriber.seen.hints == [["Atlas", "Fleetd"]])
    }

    @Test func anUnchangedTranscriptIsNotSentTwice() async {
        let listener = listener(ScriptedTranscriber(after: [1: "Ship it", 2: "Ship it", 3: "Ship it now"]))
        var events = listener.start().makeAsyncIterator()
        audio.play(0.2)
        audio.play(0.2)
        audio.play(0.2)
        #expect(await events.next() == .partial("Ship it"))
        #expect(await events.next() == .partial("Ship it now"))
        listener.stop()
        #expect(await events.next() == .final("Ship it now"))
        #expect(await events.next() == nil)
    }

    @Test func silenceAfterSpeechEndsTheUtterance() async {
        let listener = listener(ScriptedTranscriber(after: [1: "Ship it"]), silence: .milliseconds(1500))
        var events = listener.start().makeAsyncIterator()
        audio.play(0.5)
        #expect(await events.next() == .partial("Ship it"))
        // A second and a half with no new words.
        audio.play(0.5)
        audio.play(0.5)
        audio.play(0.5)
        #expect(await events.next() == .final("Ship it"))
        #expect(await events.next() == nil)
        #expect(!listener.isListening)
        #expect(!audio.isCapturing)
    }

    @Test func aShortPauseDoesNotEndIt() async {
        let listener = listener(ScriptedTranscriber(after: [1: "Ship it", 3: "Ship it after lunch"]), silence: .milliseconds(1500))
        var events = listener.start().makeAsyncIterator()
        audio.play(0.5)
        #expect(await events.next() == .partial("Ship it"))
        // One second of thinking, then more words: still the same utterance.
        audio.play(0.5)
        audio.play(0.5)
        #expect(await events.next() == .partial("Ship it after lunch"))
        #expect(listener.isListening)
        audio.play(0.5)
        audio.play(0.5)
        audio.play(0.5)
        #expect(await events.next() == .final("Ship it after lunch"))
    }

    @Test func nothingSaidGivesUpWithAnEmptyTranscript() async {
        let listener = listener(ScriptedTranscriber(), silence: .milliseconds(1500), noSpeech: .seconds(3))
        var events = listener.start().makeAsyncIterator()
        audio.play(1)
        audio.play(1)
        audio.play(1)
        #expect(await events.next() == .final(""))
        #expect(await events.next() == nil)
        #expect(!audio.isCapturing)
    }

    @Test func withoutASilenceTimeoutOnlyStopEndsIt() async {
        let listener = listener(ScriptedTranscriber(after: [1: "Hello", 40: "Hello again"]), silence: nil, noSpeech: .seconds(1))
        var events = listener.start().makeAsyncIterator()
        for _ in 1...40 { audio.play(1) }
        #expect(await events.next() == .partial("Hello"))
        #expect(await events.next() == .partial("Hello again"))
        #expect(listener.isListening)
        listener.stop()
        #expect(await events.next() == .final("Hello again"))
    }

    @Test func stopBeforeAnythingIsHeardIsAnEmptyTranscript() async {
        let listener = listener(ScriptedTranscriber())
        var events = listener.start().makeAsyncIterator()
        listener.stop()
        #expect(await events.next() == .final(""))
        #expect(await events.next() == nil)
        #expect(!listener.isListening)
    }

    @Test func cancelDropsTheUtterance() async {
        let listener = listener(ScriptedTranscriber(after: [1: "Delete every"]))
        var events = listener.start().makeAsyncIterator()
        audio.play(0.5)
        #expect(await events.next() == .partial("Delete every"))
        listener.cancel()
        #expect(await events.next() == nil)
        #expect(!listener.isListening)
        #expect(!audio.isCapturing)
    }

    @Test func aDeniedMicrophoneIsReportedNotThrown() async {
        audio.fail(with: .microphoneDenied)
        let listener = listener(ScriptedTranscriber())
        var events = listener.start().makeAsyncIterator()
        #expect(await events.next() == .failed(.microphoneDenied))
        #expect(await events.next() == nil)
        #expect(!listener.isListening)
    }

    @Test func aBrokenTranscriberIsReportedAndTheMicrophoneLetGo() async {
        let listener = listener(ScriptedTranscriber(after: [1: "Ship"], breaksAt: 2))
        var events = listener.start().makeAsyncIterator()
        audio.play(0.5)
        #expect(await events.next() == .partial("Ship"))
        audio.play(0.5)
        #expect(await events.next() == .failed(.failed("The model fell over.")))
        #expect(await events.next() == nil)
        #expect(!listener.isListening)
        #expect(!audio.isCapturing)
    }

    @Test func aMicrophoneCutOffMidSentenceIsAFailureNotAnAnswer() async {
        // "Yes, but run the tests first", with the glasses dropping out after "Yes".
        let listener = listener(ScriptedTranscriber(after: [1: "Yes"]))
        var events = listener.start().makeAsyncIterator()
        audio.play(0.5)
        #expect(await events.next() == .partial("Yes"))
        audio.cutOff()
        #expect(await events.next() == .failed(.interrupted))
        #expect(await events.next() == nil)
        #expect(!listener.isListening)
        #expect(!audio.isCapturing)
    }

    @Test func startingAgainDropsTheUtteranceBefore() async {
        let listener = listener(ScriptedTranscriber(after: [1: "First"]))
        var first = listener.start().makeAsyncIterator()
        audio.play(0.5)
        #expect(await first.next() == .partial("First"))

        var second = listener.start().makeAsyncIterator()
        #expect(await first.next() == nil)
        #expect(listener.isListening)
        audio.play(0.5)
        #expect(await second.next() == .partial("First"))
        listener.stop()
        #expect(await second.next() == .final("First"))
        #expect(await second.next() == nil)
        #expect(audio.starts == 2)
    }

    @Test func stopAndCancelWhenIdleDoNothing() {
        let listener = listener(ScriptedTranscriber())
        listener.stop()
        listener.cancel()
        #expect(!listener.isListening)
        #expect(audio.starts == 0)
    }
}

/// What the older recognizer's callbacks become, without the recognizer.
@Suite struct RecognizerResults {
    private func heard(_ callbacks: [(text: String?, isFinal: Bool, error: (any Error)?)]) async -> (texts: [String], failed: Bool) {
        let (stream, continuation) = AsyncThrowingStream<String, any Error>.makeStream()
        for callback in callbacks {
            RecognizerTranscriber.pass(callback.text, isFinal: callback.isFinal, callback.error, to: continuation)
        }
        var texts: [String] = []
        do {
            for try await text in stream { texts.append(text) }
            return (texts, false)
        } catch {
            return (texts, true)
        }
    }

    @Test func aFinalResultFinishesTheTranscript() async {
        let result = await heard([("Yes", false, nil), ("Yes, go.", true, nil)])
        #expect(result.texts == ["Yes", "Yes, go."])
        #expect(!result.failed)
    }

    @Test func anErrorAfterAPartialFailsInsteadOfFinishingIt() async {
        let lost = NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost)
        let result = await heard([("Yes", false, nil), (nil, false, lost)])
        #expect(result.failed)
    }

    @Test func anErrorWithNothingHeardFailsInsteadOfAnEmptyTranscript() async {
        let result = await heard([(nil, false, NSError(domain: "kAFAssistantErrorDomain", code: 1101))])
        #expect(result.failed)
    }

    @Test func noSpeechDetectedIsAnEmptyTranscript() async {
        let result = await heard([(nil, false, NSError(domain: "kAFAssistantErrorDomain", code: 1110))])
        #expect(result.texts.isEmpty)
        #expect(!result.failed)
    }
}

@Suite struct Silence {
    @Test func endsOnceTheTranscriptHasBeenStillForTheTimeout() {
        var silence = SilenceDetector(silenceTimeout: .milliseconds(1500), noSpeechTimeout: .seconds(8))
        silence.heard(.seconds(3))
        #expect(!silence.isOver)
        silence.transcriptChanged()
        silence.heard(.milliseconds(1400))
        #expect(!silence.isOver)
        silence.transcriptChanged()
        silence.heard(.milliseconds(1400))
        #expect(!silence.isOver)
        silence.heard(.milliseconds(100))
        #expect(silence.isOver)
    }

    @Test func aFinishedSentenceNeedsLessSilence() {
        for (words, ends) in [("Ship it.", 1000), ("Ship it", 1500), ("Is it done?", 1000), ("Ship it. Then", 1500)] {
            var silence = SilenceDetector(silenceTimeout: .milliseconds(1500), sentenceTimeout: .milliseconds(1000), noSpeechTimeout: .seconds(8))
            silence.transcriptChanged(to: words)
            silence.heard(.milliseconds(ends - 1))
            #expect(!silence.isOver, "\(words)")
            silence.heard(.milliseconds(1))
            #expect(silence.isOver, "\(words)")
        }
    }

    @Test func marksAddedLaterAreNotMoreWords() {
        var silence = SilenceDetector(silenceTimeout: .milliseconds(1500), sentenceTimeout: .milliseconds(1000), noSpeechTimeout: .seconds(8))
        silence.transcriptChanged(to: "ship it")
        silence.heard(.milliseconds(900))
        silence.transcriptChanged(to: "Ship it.")
        #expect(!silence.isOver)
        silence.heard(.milliseconds(100))
        #expect(silence.isOver)
    }

    @Test func givesUpWhenNothingIsSaid() {
        var silence = SilenceDetector(silenceTimeout: .milliseconds(1500), noSpeechTimeout: .seconds(8))
        silence.heard(.milliseconds(7900))
        #expect(!silence.isOver)
        silence.heard(.milliseconds(100))
        #expect(silence.isOver)
    }

    @Test func neverEndsWithoutATimeout() {
        var silence = SilenceDetector(silenceTimeout: nil, noSpeechTimeout: .seconds(8))
        silence.heard(.seconds(60))
        #expect(!silence.isOver)
        silence.transcriptChanged()
        silence.heard(.seconds(60))
        #expect(!silence.isOver)
    }
}
