import Testing
@testable import VoiceKit

@MainActor
@Suite struct Speaking {
    let voice = SilentVoice()

    @Test func aReplyIsSaidAsWordsNotMarkdown() {
        let speaker = VoiceSpeaker(voice: voice)
        speaker.speak("**Done**: see `main.swift`.\n\n```swift\nprint(1)\n```")
        #expect(voice.said == ["Done: see main.swift."])
        voice.finish()
        #expect(voice.said.last == "Code on your phone.")
        #expect(speaker.isSpeaking)
        #expect(speaker.lastReply == "Done: see main.swift. Code on your phone.")
    }

    @Test func aLongReplyIsCutToTheSpeakersLimit() {
        let speaker = VoiceSpeaker(voice: voice, limit: 30)
        speaker.speak("The first sentence is here. The second one never gets said.")
        voice.finish()
        voice.finish()
        #expect(voice.said == ["The first sentence is here.", "More on your phone."])
    }

    @Test func repliesQueueAndAreSaidInOrder() {
        let speaker = VoiceSpeaker(voice: voice)
        speaker.speak("One")
        speaker.speak("Two")
        speaker.say("Sent to Atlas")
        #expect(voice.said == ["One."])
        voice.finish()
        #expect(voice.said == ["One.", "Two."])
        voice.finish()
        #expect(voice.said == ["One.", "Two.", "Sent to Atlas"])
        #expect(speaker.isSpeaking)
        voice.finish()
        #expect(!speaker.isSpeaking)
        #expect(voice.stops == 0)
    }

    @Test func thePersonTalkingCutsItOffAndEmptiesTheQueue() {
        let speaker = VoiceSpeaker(voice: voice)
        speaker.speak("One")
        speaker.speak("Two")
        speaker.interrupt()
        #expect(voice.stops == 1)
        #expect(!speaker.isSpeaking)
        speaker.speak("Three")
        #expect(voice.said == ["One.", "Three."])
        #expect(speaker.isSpeaking)
    }

    @Test func interruptingSilenceDoesNothing() {
        let speaker = VoiceSpeaker(voice: voice)
        speaker.interrupt()
        #expect(voice.stops == 0)
        #expect(!speaker.isSpeaking)
    }

    @Test func repeatSaysTheLastReplyAgainRightAway() {
        let speaker = VoiceSpeaker(voice: voice)
        #expect(!speaker.repeatLast())
        speaker.speak("The build is green")
        voice.finish()
        speaker.say("Sent to Atlas")
        #expect(speaker.repeatLast())
        #expect(voice.stops == 1)
        #expect(voice.said == ["The build is green.", "Sent to Atlas", "The build is green."])
        #expect(speaker.lastReply == "The build is green.")
    }

    @Test func forgettingDropsTheLastReplyForGood() {
        let speaker = VoiceSpeaker(voice: voice)
        speaker.speak("Workspace A's reply")
        speaker.forget()
        // A reply with nothing to say doesn't bring the old one back.
        speaker.speak("👍")
        #expect(speaker.lastReply == nil)
        #expect(!speaker.repeatLast())
        #expect(voice.said == ["Workspace A's reply."])
    }

    @Test func aReplyWithNothingToSayIsSkipped() {
        let speaker = VoiceSpeaker(voice: voice)
        speaker.speak("")
        speaker.speak("  \n---\n ")
        speaker.say("   ")
        #expect(voice.said.isEmpty)
        #expect(!speaker.isSpeaking)
        #expect(speaker.lastReply == nil)
    }

    @Test func eventsFollowWhatIsSaid() async {
        let speaker = VoiceSpeaker(voice: voice)
        var events = speaker.events.makeAsyncIterator()
        speaker.speak("One")
        speaker.speak("Two")
        voice.finish()
        voice.finish()
        speaker.speak("Three", id: "m3")
        speaker.interrupt()
        #expect(await events.next() == .speaking("One."))
        #expect(await events.next() == .speaking("Two."))
        #expect(await events.next() == .idle(interrupted: false))
        #expect(await events.next() == .speaking("Three.", reply: "m3"))
        #expect(await events.next() == .idle(interrupted: true))
    }

    @Test func aReplyIsSaidSentenceBySentenceAsItIsWritten() {
        let speaker = VoiceSpeaker(voice: voice)
        speaker.speak("The build is", id: "m1", finished: false)
        #expect(voice.said.isEmpty)
        speaker.speak("The build is green. All 40", id: "m1", finished: false)
        #expect(voice.said == ["The build is green."])
        speaker.speak("The build is green. All 40 tests pass. Ship", id: "m1", finished: false)
        voice.finish()
        // Said out before more is written: silent, then on with what comes.
        voice.finish()
        #expect(!speaker.isSpeaking)
        speaker.speak("The build is green. All 40 tests pass. Ship it?", id: "m1")
        speaker.speak("The build is green. All 40 tests pass. Ship it?", id: "m1")
        voice.finish()
        #expect(voice.said == ["The build is green.", "All 40 tests pass.", "Ship it?"])
        #expect(speaker.lastReply == "The build is green. All 40 tests pass. Ship it?")
    }

    @Test func aReplyCutOffIsNotTakenUpAgain() {
        let speaker = VoiceSpeaker(voice: voice)
        speaker.speak("One is done. Two", id: "m1", finished: false)
        speaker.interrupt()
        speaker.speak("One is done. Two is done. Three", id: "m1", finished: false)
        speaker.speak("One is done. Two is done. Three is done.", id: "m1")
        #expect(voice.said == ["One is done."])
        #expect(!speaker.isSpeaking)
        // The next one is said.
        speaker.speak("Four is done.", id: "m2")
        #expect(voice.said.last == "Four is done.")
    }

    @Test func aFinalTextThatDiffersSaysNothingTwice() {
        let speaker = VoiceSpeaker(voice: voice)
        speaker.speak("Looking now. Found it. It", id: "m1", finished: false)
        speaker.speak("Found it. It was the cache.", id: "m1")
        for _ in 0..<4 { voice.finish() }
        #expect(voice.said == ["Looking now.", "Found it.", "It was the cache."])
    }

    @Test func aReplyOverTheLimitEndsOnceWithWhereTheRestIs() {
        let speaker = VoiceSpeaker(voice: voice, limit: 30)
        let reply = "The first sentence is here. The second one is too long. The third"
        speaker.speak(reply, id: "m1", finished: false, more: "More on the display.")
        speaker.speak(reply + " too.", id: "m1", more: "More on the display.")
        for _ in 0..<4 { voice.finish() }
        #expect(voice.said == ["The first sentence is here.", "More on the display."])
    }
}
