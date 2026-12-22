import Testing
@testable import VoiceKit

@MainActor
@Suite struct Speaking {
    let voice = SilentVoice()

    @Test func aReplyIsSaidAsWordsNotMarkdown() {
        let speaker = VoiceSpeaker(voice: voice)
        speaker.speak("**Done**: see `main.swift`.\n\n```swift\nprint(1)\n```")
        #expect(voice.said == ["Done: see main.swift. A code snippet."])
        #expect(speaker.isSpeaking)
        #expect(speaker.lastReply == "Done: see main.swift. A code snippet.")
    }

    @Test func aLongReplyIsCutToTheSpeakersLimit() {
        let speaker = VoiceSpeaker(voice: voice, limit: 30)
        speaker.speak("The first sentence is here. The second one never gets said.")
        #expect(voice.said == ["The first sentence is here. More on your phone."])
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
        speaker.speak("Three")
        speaker.interrupt()
        #expect(await events.next() == .speaking("One."))
        #expect(await events.next() == .speaking("Two."))
        #expect(await events.next() == .idle(interrupted: false))
        #expect(await events.next() == .speaking("Three."))
        #expect(await events.next() == .idle(interrupted: true))
    }
}
