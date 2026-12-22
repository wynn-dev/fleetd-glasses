import FleetdKit
import Foundation
import GlassesKit
import Testing
import VoiceKit
@testable import FleetdGlasses

/// Talking with a bot's lead on the glasses: what the display shows and the voice says from the person's words to the
/// end of the reply, and what may come between.
@MainActor @Suite struct ConversationTests {
    let glasses = FakeGlasses()
    let voice = FakeVoice(said: "ship it")

    /// A pinch on what the display shows now.
    private func press(_ control: String) {
        glasses.onInput?(.press(control, screen: glasses.shown?.id ?? ""))
    }

    /// Waits until the display shows this conversation.
    private func shows(_ said: [String], at place: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<500 where glasses.shown?.said != said { try await Task.sleep(for: .milliseconds(10)) }
        #expect(glasses.shown?.said == said, sourceLocation: place)
    }

    /// At docs' conversation, with "ship it" sent.
    private func sent(older: [(mine: Bool, text: String)] = [], pace: HandsFree.Pace = Workshop.atOnce) async throws -> Workshop {
        let shop = try Workshop(glasses: glasses, voice: voice, quiet: true, current: Workshop.docs, older: older, pace: pace)
        press(Screens.open(Workshop.docs))
        try await eventually("its chat was read") { shop.workspace.chats[Workshop.docs]?.waitingRead == true }
        // Past the time a pinch may be for the screen before.
        try await Task.sleep(for: pace.stale)
        press("talk")
        try await eventually("it was sent") { shop.hub.calls("chat_send").count == 1 && glasses.shown?.said.last == "Sent" }
        return shop
    }

    // MARK: Streaming

    @Test func aReplyIsShownAndSaidAsItIsWritten() async throws {
        let shop = try await sent()
        defer { shop.handsFree.close() }
        let id = glasses.shown?.id
        let start = glasses.sent.count - 1
        #expect(glasses.shown?.said == ["You: ship it", "Sent"])
        try shop.works("docs")
        try await shows(["You: ship it", "Working"])

        try shop.writes("r1", in: "docs", "Shipped")
        try await shows(["You: ship it", "Shipped"])
        // While it is written, Talk is the only button: a pinch can't hit another one than the wearer sees.
        #expect(glasses.shown?.pressable == ["talk"])
        try shop.writes("r1", in: "docs", "Shipped it. All tests")
        try await eventually("it goes on") { glasses.shown?.said.last == "Shipped it. All tests" }
        #expect(voice.replies["r1"]?.text == "Shipped it. All tests" && voice.replies["r1"]?.finished == false)
        try shop.arrives("r1", in: "docs", "Shipped it. All tests pass.")
        try shop.works("docs", false)
        try await eventually("it is whole") { glasses.shown?.said == ["You: ship it", "Shipped it. All tests pass."] && glasses.shown?.pressable == ["talk", "earlier", "home"] }
        #expect(voice.replies["r1"]?.finished == true)

        // One screen all along, and nothing on it ever moved: each line stays or grows where it is.
        let all = glasses.sent[start...]
        #expect(all.allSatisfy { $0.id == id && $0.said.first == "You: ship it" && $0.focused == "talk" && $0.thread?.name == "docs" })
    }

    @Test func aCardHasItsLineWhileTheReplyIsStillWritten() async throws {
        let shop = try await sent()
        defer { shop.handsFree.close() }
        let card = "```fleetd-block\n{\"v\":1,\"kind\":\"chart\",\"chart\":\"bar\",\"title\":\"Orders\",\"x\":[\"Mon\",\"Tue\"],\"series\":[{\"name\":\"Orders\",\"values\":[3,5]}]}\n```"
        try shop.writes("r1", in: "docs", "[m3] Shipped it.\n\n\(card)\n\nMore orders")
        try await shows(["You: ship it", "Shipped it.", "Chart: Orders", "More orders"])
        // The marks for the phone are neither shown nor said.
        #expect(voice.replies["r1"]?.text.hasPrefix("Shipped it.") == true)
        try shop.arrives("r1", in: "docs", "Shipped it.\n\n\(card)\n\nMore orders than Monday.")
        try await shows(["You: ship it", "Shipped it.", "Chart: Orders", "More orders than Monday."])
    }

    @Test func aLongReplyTurnsItsPagesWithTheVoice() async throws {
        let shop = try await sent()
        defer { shop.handsFree.close() }
        let sentences = (1...12).map { "Shelf \($0) was counted twice this morning." }
        try shop.writes("r1", in: "docs", sentences.joined(separator: " "))
        try await eventually("it shows") { glasses.shown?.said.last?.contains("Shelf 1 was") == true }
        voice.says(sentences[0], of: "r1")
        #expect(glasses.shown?.said.first == "You: ship it")
        // What is on the page is said to its end before it turns.
        voice.says(sentences[2], of: "r1")
        #expect(glasses.shown?.said.first == "You: ship it")
        voice.says(sentences[9], of: "r1")
        #expect(glasses.shown?.said.first?.hasPrefix("You") == false && glasses.shown?.said.joined(separator: " ").contains("Shelf 10 was") == true)
        #expect(glasses.shown?.pressable == ["talk"])
        try shop.arrives("r1", in: "docs", sentences.joined(separator: " "))
        voice.says(nil, of: "r1")
        try await eventually("it can be read back") { glasses.shown?.pressable == ["talk", "earlier", "home"] }
    }

    @Test func wordsThatArriveFastRedrawTheDisplaySlowly() async throws {
        let shop = try await sent(pace: HandsFree.Pace(written: .milliseconds(400), rest: .milliseconds(400), stale: .zero))
        defer { shop.handsFree.close() }
        let before = glasses.sent.count
        let words = (1...30).map { "word\($0)" }
        for end in 1...30 {
            try shop.writes("r1", in: "docs", words.prefix(end).joined(separator: " "))
            try await Task.sleep(for: .milliseconds(20))
        }
        try await eventually("all of it shows") { glasses.shown?.said.last?.hasSuffix("word30") == true }
        #expect(glasses.sent.count - before <= 5)
    }

    // MARK: Interrupting

    @Test func pinchingToTalkStopsTheVoiceAndTheReplyStaysToRead() async throws {
        let shop = try await sent()
        defer { shop.handsFree.close() }
        try shop.writes("r1", in: "docs", "Shipped it. All tests")
        try await eventually("it shows") { glasses.shown?.said.last == "Shipped it. All tests" }
        voice.says("Shipped it.", of: "r1")
        let hushes = voice.hushes
        voice.said = "And tell QA"
        press("talk")
        #expect(voice.hushes == hushes + 1 && !voice.isSpeaking)
        try await eventually("the next message went to the same bot") { shop.hub.calls("chat_send").count == 2 }
        #expect(glasses.shown?.thread?.name == "docs")
        try await eventually("it follows on") { glasses.shown?.said == ["You: And tell QA", "Sent"] }
        // The reply before is one page back.
        press("earlier")
        #expect(glasses.shown?.said.contains("Shipped it. All tests") == true)
    }

    @Test func changingTheirMindLeavesTheDisplayToTheWearer() async throws {
        let voice = FakeVoice(said: "ship it", waits: true)
        let shop = try Workshop(glasses: glasses, voice: voice, quiet: true, current: Workshop.docs)
        defer { shop.handsFree.close() }
        press(Screens.open(Workshop.docs))
        try await eventually("its chat was read") { shop.workspace.chats[Workshop.docs]?.waitingRead == true }
        try shop.writes("r1", in: "docs", "Counting. Shelf one")
        try await eventually("it is being written") { glasses.shown?.pressable == ["talk"] }
        press("talk")
        #expect(glasses.shown?.id == "listening" && glasses.shown?.thread?.name == "docs")
        press("cancel")
        // The words keep coming, but not under their pinch: all the buttons are there and stay.
        #expect(glasses.shown?.pressable == ["talk", "earlier", "home"])
        let held = glasses.shown
        try shop.writes("r1", in: "docs", "Counting. Shelf one, two")
        try await Task.sleep(for: .milliseconds(60))
        #expect(glasses.shown == held)
        press("home")
        #expect(glasses.shown?.id == "home" && shop.hub.calls("chat_send").isEmpty)
    }

    // MARK: Reading back

    @Test func earlierMessagesAreReadWithTheBandAndNewestComesBack() async throws {
        let older = (1...20).map { (mine: $0 % 2 == 1, text: $0 % 2 == 1 ? "Question \($0)?" : "Answer \($0), which takes a line or two of the display to say in full.") }
        let shop = try await sent(older: older)
        defer { shop.handsFree.close() }
        let newest = try #require(glasses.shown)
        #expect(newest.pressable == ["talk", "earlier", "home"])
        var pages: [[String]] = []
        press("earlier")
        for _ in 0..<20 {
            try await eventually("a page shows") { glasses.shown?.thread?.status != "Loading" && glasses.shown?.said != pages.last }
            let page = try #require(glasses.shown)
            pages.append(page.said)
            #expect(page.pressable.last == "newest" && page.thread?.name == "docs")
            guard page.pressable.contains("earlier") else { break }
            // The next pinch goes on the same way.
            #expect(page.focused == "earlier")
            press("earlier")
        }
        #expect(pages.last?.first == "You: Question 1?")
        // Nothing is skipped between a page and the next, and the person's own words are marked as theirs.
        let all = older.map { ($0.mine ? "You: " : "") + $0.text } + ["The setup guide is up to date.", "You: ship it", "Sent"]
        var at = 0
        for page in pages.reversed() {
            let first = try #require(all.firstIndex(of: page[0]))
            #expect(first <= at && all[first...].starts(with: page.dropLast()))
            at = first + page.count
        }
        #expect(pages.first?.contains("The setup guide is up to date.") == true)

        // What comes meanwhile is told, not shown, and Newest goes there.
        try shop.arrives("r1", in: "docs", "Shipped it.")
        try await Task.sleep(for: .milliseconds(50))
        #expect(glasses.shown?.said == pages.last)
        press("newest")
        #expect(glasses.shown?.said == ["You: ship it", "Shipped it."] && glasses.shown?.focused == "talk")
    }

    /// Only begun over the reply, a chat's first words are read whole with Earlier.
    @Test func aFirstMessageCutOffIsReadWhole() async throws {
        let shop = try Workshop(glasses: glasses, voice: voice, quiet: true, current: Workshop.support)
        defer { shop.handsFree.close() }
        press(Screens.open(Workshop.support))
        try await eventually("its chat was read") { shop.workspace.chats[Workshop.support]?.waitingRead == true }
        await shop.handsFree.heard(String(repeating: "Hello how are you today? ", count: 12) + "END")
        try shop.arrives("r1", in: "support", String(repeating: "All is well here. ", count: 30))
        try await eventually("the reply shows") { glasses.shown?.said.contains { $0.hasPrefix("All is well") } == true }
        #expect(glasses.shown?.said.first?.hasSuffix("…") == true && glasses.shown?.pressable.contains("earlier") == true)
        press("earlier")
        #expect(glasses.shown?.said.first?.hasSuffix("END") == true && glasses.shown?.pressable.last == "newest", "\(glasses.shown?.said ?? [])")
        // There is nothing before it.
        #expect(glasses.shown?.pressable.contains("earlier") == false)
        press("newest")
        #expect(glasses.shown?.said.first?.hasSuffix("…") == true)
    }

    @Test func messagesThatCannotBeReadSaySo() async throws {
        let shop = try await sent(older: [(mine: true, text: "Hello")])
        defer { shop.handsFree.close() }
        press("earlier")
        let page = ["The setup guide is up to date.", "You: ship it", "Sent"]
        #expect(glasses.shown?.said == page)
        shop.hub.fail("chat_history", "The workspace is busy.")
        press("earlier")
        try await eventually("why shows") { glasses.shown?.thread?.status == "Couldn't load more" }
        #expect(glasses.shown?.said == page)
    }

    // MARK: Other bots

    @Test func anotherBotsReplyNeverTakesOverAConversation() async throws {
        let shop = try await sent()
        defer { shop.handsFree.close() }
        let shown = glasses.shown
        try shop.arrives("f2", in: "storefront", "The storefront is live.")
        try await Task.sleep(for: .milliseconds(50))
        // One they never asked says nothing at all here.
        #expect(glasses.shown == shown && !voice.spoken.contains { $0.contains("storefront") })
        press("home")
        #expect(glasses.shown?.rows.first?.title == "storefront" && glasses.shown?.rows.first?.detail == "New")
        press(Screens.open(Workshop.storefront))
        #expect(glasses.shown?.thread?.name == "storefront")
        press("home")
        #expect(glasses.shown?.rows.contains { $0.detail == "New" } == false)
    }

    @Test func aBotTheyAskedIsMarkedWhileTheyTalkWithAnother() async throws {
        let shop = try await sent()
        defer { shop.handsFree.close() }
        await shop.handsFree.heard("tell storefront to go live")
        #expect(glasses.shown?.thread?.name == "storefront")
        try shop.arrives("r1", in: "docs", "Shipped it.")
        try await eventually("a mark shows") { glasses.shown?.thread?.status == "docs replied" }
        #expect(glasses.shown?.thread?.name == "storefront" && voice.replies["r1"] == nil)
        // And the words they say next still go to the one on the display.
        voice.said = "Thanks"
        press("talk")
        try await eventually("it was sent") { shop.hub.calls("chat_send").count == 3 }
        #expect(glasses.shown?.thread?.name == "storefront")
    }

    /// "Yes" on docs' screen is for docs, though inventory's question and support's approval wait.
    @Test func whatIsSaidInAConversationNeverAnswersAnotherBot() async throws {
        voice.said = "Yes"
        let shop = try Workshop(glasses: glasses, voice: voice, current: Workshop.docs)
        defer { shop.handsFree.close() }
        try await eventually("the asks were read") { glasses.shown?.caption == "inventory asks" }
        press("back")
        press(Screens.open(Workshop.docs))
        try await eventually("its chat was read") { shop.workspace.chats[Workshop.docs]?.waitingRead == true }
        press("talk")
        try await eventually("it was sent") { shop.hub.calls("chat_send").count == 1 }
        #expect(shop.handsFree.pending == nil && shop.hub.calls("approval_answer").isEmpty)
        #expect(glasses.shown?.thread?.name == "docs" && glasses.shown?.said.first == "You: Yes")
    }

    // MARK: Pinches

    @Test func aPinchMadeAsTheScreenChangedUnderItDoesNothing() async throws {
        let shop = try await sent(pace: HandsFree.Pace(written: .zero, rest: .zero, stale: .milliseconds(300)))
        defer { shop.handsFree.close() }
        #expect(glasses.shown?.pressable == ["talk", "earlier", "home"])
        // The wearer moved to Home; the reply comes and the highlight is back on Talk as they pinch.
        try shop.writes("r1", in: "docs", "Shipped")
        try await eventually("it shows") { glasses.shown?.pressable == ["talk"] }
        press("talk")
        #expect(!shop.handsFree.listening)
        try await Task.sleep(for: .milliseconds(320))
        // From one button to the same one there is nothing to mistake.
        try shop.writes("r1", in: "docs", "Shipped it")
        try await eventually("it goes on") { glasses.shown?.said.last == "Shipped it" }
        press("talk")
        #expect(shop.handsFree.listening)
        // Nor does one for a screen that is gone, or a button that is.
        shop.handsFree.cancelListening()
        glasses.onInput?(.press("home", screen: "listening"))
        glasses.onInput?(.press("retry.none", screen: glasses.shown?.id ?? ""))
        #expect(glasses.shown?.thread?.name == "docs")
    }

    // MARK: Problems

    @Test func aMessageThatDidNotGoIsSentAgainWithAPinch() async throws {
        let shop = try Workshop(glasses: glasses, voice: voice, quiet: true, current: Workshop.docs)
        defer { shop.handsFree.close() }
        press(Screens.open(Workshop.docs))
        try await eventually("its chat was read") { shop.workspace.chats[Workshop.docs]?.waitingRead == true }
        shop.hub.fail("chat_send", "The disk is full.")
        press("talk")
        try await shows(["You: ship it", "Not sent", "The disk is full."])
        #expect(voice.spoken.last == "The disk is full.")
        let retry = try #require(glasses.shown?.controls.first)
        #expect(retry.label == "Retry" && glasses.shown?.focused == retry.id)
        shop.hub.fail("chat_send", nil)
        press(retry.id)
        try await shows(["You: ship it", "Sent"])
        #expect(shop.hub.calls("chat_send").count == 2)
    }

    /// What didn't go stays where it was said: Retry is with its words, never on a page that shows others.
    @Test func anOlderMessageThatDidNotGoLeavesTheNewerOneAlone() async throws {
        let shop = try Workshop(glasses: glasses, voice: voice, quiet: true, current: Workshop.docs)
        defer { shop.handsFree.close() }
        press(Screens.open(Workshop.docs))
        try await eventually("its chat was read") { shop.workspace.chats[Workshop.docs]?.waitingRead == true }
        shop.hub.fail("chat_send", "The disk is full.")
        await shop.handsFree.heard("Publish the guide")
        try await shows(["You: Publish the guide", "Not sent", "The disk is full."])
        let failed = try #require(glasses.shown?.focused)
        shop.hub.fail("chat_send", nil)
        await shop.handsFree.heard("Wait for review")
        try await shows(["You: Wait for review", "Sent"])
        #expect(glasses.shown?.pressable == ["talk", "earlier", "home"] && glasses.shown?.thread?.status == "1 not sent")
        // The new reply goes on as any other: Talk alone while it is written, and no Retry on its pages.
        try shop.writes("r1", in: "docs", "Waiting for")
        try await shows(["You: Wait for review", "Waiting for"])
        #expect(glasses.shown?.pressable == ["talk"])
        try shop.arrives("r1", in: "docs", "Waiting for review.\n\n" + String(repeating: "Review pending. ", count: 28))
        try await eventually("it is whole") { glasses.shown?.pressable.contains("next") == true }
        #expect(glasses.shown?.focused == "talk" && glasses.shown?.pressable.contains(failed) == false)

        // Back at its words, Retry is there, and Talk is still the first.
        press("earlier")
        try await eventually("its words show") { glasses.shown?.said.contains("You: Publish the guide") == true }
        #expect(glasses.shown?.said.contains("The disk is full.") == true && glasses.shown?.controls.first?.id == "talk")
        #expect(glasses.shown?.pressable.contains(failed) == true)
        press(failed)
        try await shows(["You: Publish the guide", "Sent"])
        #expect(shop.hub.calls("chat_send").compactMap { $0["text"]?.string } == ["Publish the guide", "Wait for review", "Publish the guide"])
    }

    /// Two that didn't go, with nothing said before them: each has a page with its own Retry.
    @Test func retryIsForTheWordsOnItsPage() async throws {
        let shop = try Workshop(glasses: glasses, voice: voice, quiet: true, current: Workshop.support)
        defer { shop.handsFree.close() }
        press(Screens.open(Workshop.support))
        try await eventually("its chat was read") { shop.workspace.chats[Workshop.support]?.waitingRead == true }
        shop.hub.fail("chat_send", "The disk is full.")
        for words in ["Hold the release", "Tell the shop", "Ship the release"] {
            await shop.handsFree.heard(words)
            try await shows(["You: \(words)", "Not sent", "The disk is full."])
        }
        press("earlier")
        try await shows(["You: Tell the shop", "Not sent", "The disk is full."])
        press("earlier")
        try await shows(["You: Hold the release", "Not sent", "The disk is full."])
        press("next")
        try await shows(["You: Tell the shop", "Not sent", "The disk is full."])
        press("earlier")
        try await shows(["You: Hold the release", "Not sent", "The disk is full."])
        shop.hub.fail("chat_send", nil)
        press(try #require(glasses.shown?.pressable.first { $0.hasPrefix("retry.") }))
        try await eventually("it went") { shop.hub.calls("chat_send").count == 4 }
        #expect(shop.hub.calls("chat_send").last?["text"]?.string == "Hold the release")
    }

    @Test func offlineItIsKeptAndGoesByItself() async throws {
        let shop = try Workshop(glasses: glasses, voice: voice, quiet: true, current: Workshop.docs)
        defer { shop.handsFree.close() }
        press(Screens.open(Workshop.docs))
        try await eventually("its chat was read") { shop.workspace.chats[Workshop.docs]?.waitingRead == true }
        shop.workspace.apply(.phase(.retrying(reason: "Not connected")))
        shop.hub.fail("chat_send", "Not connected to the workspace.", code: "offline")
        press("talk")
        try await shows(["You: ship it", "Sends once you're back online"])
        #expect(glasses.shown?.thread?.status == "Reconnecting" && glasses.shown?.focused == "talk")
        shop.hub.fail("chat_send", nil)
        shop.workspace.apply(.phase(.live))
        try shop.reconnects()
        try await eventually("it went") { glasses.shown?.said == ["You: ship it", "Sent"] && glasses.shown?.thread?.status == nil }
    }

    @Test func aRetryHeldForTheLinkAnswersNoQuestionTheyHadNotSeen() async throws {
        let shop = try Workshop(glasses: glasses, voice: voice, quiet: true, current: Workshop.docs)
        defer { shop.handsFree.close() }
        press(Screens.open(Workshop.docs))
        try await eventually("its chat was read") { shop.workspace.chats[Workshop.docs]?.waitingRead == true }
        shop.hub.fail("chat_send", "The disk is full.")
        press("talk")
        try await shows(["You: ship it", "Not sent", "The disk is full."])
        let retry = try #require(glasses.shown?.controls.first)
        shop.workspace.apply(.phase(.retrying(reason: "Not connected")))
        shop.hub.fail("chat_send", "Not connected to the workspace.", code: "offline")
        press(retry.id)
        try await shows(["You: ship it", "Sends once you're back online"])
        // The lead asks something before the link is back.
        try shop.arrives("q1", in: "docs", "Which guide?", options: ["Setup", "Billing"])
        shop.hub.fail("chat_send", nil)
        shop.workspace.apply(.phase(.live))
        try shop.reconnects()
        try await eventually("it is held") { shop.workspace.chats[Workshop.docs]?.outgoing.first?.failure != nil }
        #expect(shop.hub.calls("chat_send").count == 2)
        // Sent again it would answer the question: that takes a yes.
        // The question comes on the display; what they said waits behind it.
        try await eventually("the question shows") { glasses.shown?.text == ["Which guide?"] }
        press("back")
        try await eventually("Retry shows") { glasses.shown?.pressable.contains(retry.id) == true }
        #expect(glasses.shown?.said.contains("A question came in first. Retry sends this as the answer.") == true, "\(glasses.shown?.said ?? [])")
        press(retry.id)
        #expect(shop.handsFree.pending?.detail == "“ship it”\nThis answers its question.")
        #expect(shop.hub.calls("chat_send").count == 2)
        await shop.handsFree.confirm()
        try await eventually("it went") { shop.hub.calls("chat_send").count == 3 }
    }

    @Test func nothingHeardIsSaidWhereTheyAre() async throws {
        let shop = try await sent()
        defer { shop.handsFree.close() }
        voice.said = ""
        press("talk")
        try await eventually("it says so") { glasses.shown?.thread?.status == "Didn't catch that" }
        #expect(glasses.shown?.said == ["You: ship it", "Sent"] && glasses.shown?.focused == "talk")
        #expect(voice.spoken.last == "Didn't catch that.")
    }

    @Test func wordsCutOffAreShownNotSentAndNotLost() async throws {
        let shop = try await sent()
        defer { shop.handsFree.close() }
        voice.said = "Yes, but run the tests"
        voice.breaks = .interrupted
        press("talk")
        try await eventually("they show") { glasses.shown?.text.contains { $0.contains("Yes, but run the tests") } == true }
        #expect(glasses.shown?.heading == "Not done" && glasses.shown?.focused == "talk")
        #expect(shop.hub.calls("chat_send").count == 1)
        // A reply that comes while they read it follows after.
        try shop.arrives("r1", in: "docs", "All done.")
        #expect(glasses.shown?.heading == "Not done" && voice.replies["r1"] == nil)
        try await eventually("the reply follows") { voice.replies["r1"] != nil && glasses.shown?.said.last == "All done." }
    }

    // MARK: What waits for a yes

    private static let beside = "This doesn't answer “Code for Bean Supply”. Finish it in the fleetd app."

    /// At docs' conversation, its lead waiting for a code unless `asked` is false.
    private func coded(_ glasses: FakeGlasses? = nil, asked: Bool = true, asking: String? = nil) async throws -> Workshop {
        let glasses = glasses ?? self.glasses
        let shop = try Workshop(glasses: glasses, voice: voice, quiet: true, asking: asking, current: Workshop.docs)
        glasses.onInput?(.press(Screens.open(Workshop.docs), screen: glasses.shown?.id ?? ""))
        try await eventually("its chat was read") { shop.workspace.chats[Workshop.docs]?.waitingRead == true }
        if asked { try shop.asksForCode("c1", in: "docs") }
        return shop
    }

    /// The words are shown and said whole, with what they don't answer apart from them, and go as a plain message.
    @Test func wordsBesideACodeAskedForWaitForAPinch() async throws {
        voice.said = "skip it for now"
        let shop = try await coded()
        defer { shop.handsFree.close() }
        press("talk")
        try await eventually("they wait") { shop.handsFree.pending != nil }
        #expect(glasses.shown?.heading == "Send this?" && glasses.shown?.caption == "To docs")
        #expect(glasses.shown?.text == ["“skip it for now”"])
        #expect(glasses.shown?.note.joined(separator: " ").replacingOccurrences(of: "\n", with: " ") == Self.beside)
        #expect(voice.spoken.last == "Send as a message to docs?\n“skip it for now”\n\(Self.beside)\n Pinch to confirm.")
        #expect(shop.hub.calls("chat_send").isEmpty)
        press("confirm")
        try await eventually("they went") { shop.hub.calls("chat_send").count == 1 }
        let sent = try #require(shop.hub.calls("chat_send").first)
        #expect(sent["text"]?.string == "skip it for now" && sent["replyTo"] == nil)
        try await shows(["You: skip it for now", "Sent"])
    }

    /// With a question open too, digits aren't taken for its options: they wait as they were said, beside the code asked
    /// for now or as they began to talk.
    @Test(arguments: ["42", "2", "Left"], [true, false]) func anOptionSaidBesideACodeGoesAsItWasSaid(_ words: String, stillOpen: Bool) async throws {
        let voice = FakeVoice(said: words, waits: true)
        let shop = try Workshop(glasses: glasses, voice: voice, quiet: true, current: Workshop.docs)
        defer { shop.handsFree.close() }
        press(Screens.open(Workshop.docs))
        try await eventually("its chat was read") { shop.workspace.chats[Workshop.docs]?.waitingRead == true }
        try shop.arrives("q", in: "docs", "Which side?", options: ["Left", "Right"])
        try shop.asksForCode("c1", in: "docs")
        try await eventually("the question shows") { glasses.shown?.text == ["Which side?"] }
        press("talk")
        try await eventually("it listens") { voice.isListening }
        if !stillOpen { try shop.asksForCode("c1", in: "docs", isOpen: false) }
        voice.stopListening()
        try await eventually("they wait") { shop.handsFree.pending != nil }
        #expect(shop.handsFree.pending?.question == "Send as a message to docs?" && shop.handsFree.pending?.words == "“\(words)”")
        #expect(shop.handsFree.pending?.detail.contains("This answers its question.") == true && shop.handsFree.pending?.notes.count == 2)
        #expect(shop.hub.calls("chat_send").isEmpty)
        await shop.handsFree.confirm()
        try await eventually("they went") { shop.hub.calls("chat_send").count == 1 }
        #expect(shop.hub.calls("chat_send").first?["text"]?.string == words && shop.hub.calls("chat_send").first?["replyTo"] == nil)
    }

    @Test func numbersSaidInAConversationWaitToo() async throws {
        voice.said = "run it with 3 workers"
        let shop = try await coded(asked: false)
        defer { shop.handsFree.close() }
        press("talk")
        try await eventually("they wait") { shop.handsFree.pending?.detail == "“run it with 3 workers”" }
        #expect(shop.hub.calls("chat_send").isEmpty)
        press("confirm")
        try await shows(["You: run it with 3 workers", "Sent"])
    }

    @Test func cancelledWordsAreGone() async throws {
        voice.said = "my code is 123456"
        let shop = try await coded()
        defer { shop.handsFree.close() }
        press("talk")
        try await eventually("they wait") { shop.handsFree.pending != nil }
        press("cancel")
        #expect(shop.handsFree.pending == nil && shop.hub.calls("chat_send").isEmpty)
        #expect(shop.workspace.chats[Workshop.docs]?.outgoing.isEmpty == true)
        #expect(glasses.shown?.said.contains { $0.contains("123456") } == false && glasses.shown?.text.contains { $0.contains("123456") } == false)
    }

    /// Nobody has to sit through the card: a yes or a no while it is read counts at once, and the voice stops.
    @Test(arguments: ["confirm", "cancel"]) func aPinchWhileTheCardIsReadCountsAtOnce(control: String) async throws {
        voice.said = "run it with 3 workers"
        let shop = try await coded()
        defer { shop.handsFree.close() }
        press("talk")
        try await eventually("they wait") { shop.handsFree.pending != nil }
        voice.isSpeaking = true
        let hushes = voice.hushes
        press(control)
        try await eventually("it is settled") { shop.handsFree.pending == nil }
        #expect(voice.hushes == hushes + 1 && !voice.isSpeaking)
        if control == "confirm" { try await eventually("they went") { shop.hub.calls("chat_send").count == 1 } } else { #expect(shop.hub.calls("chat_send").isEmpty) }
    }

    /// The same by voice, with the glasses' button, and with a pinch on glasses without a display.
    @Test(arguments: [true, false]) func aYesWhileTheCardIsReadCountsAtOnce(display: Bool) async throws {
        let glasses = FakeGlasses(hasDisplay: display)
        voice.said = "run it with 3 workers"
        let shop = try Workshop(glasses: glasses, voice: voice, quiet: true, current: Workshop.docs)
        defer { shop.handsFree.close() }
        glasses.onInput?(.action)
        try await eventually("they wait") { shop.handsFree.pending != nil }
        #expect(voice.spoken.last?.contains("“run it with 3 workers”") == true)
        voice.isSpeaking = true
        voice.said = "yes"
        glasses.onInput?(display ? .action : .select)
        try await eventually("they went") { shop.hub.calls("chat_send").count == 1 }
        #expect(!voice.isSpeaking && shop.handsFree.pending == nil)
    }

    /// A request that comes to be known while a card is up: the first yes shows it again, saying so.
    @Test func aYesAsksAgainOnceACodeIsAskedFor() async throws {
        let shop = try await coded(asked: false, asking: "Which guide?")
        defer { shop.handsFree.close() }
        press("talk")
        try await eventually("it waits for a yes") { shop.handsFree.pending != nil }
        #expect(shop.handsFree.pending?.detail == "“ship it”\nThis answers its question.")
        try shop.asksForCode("c1", in: "docs")
        await shop.handsFree.heard("yes")
        #expect(shop.hub.calls("chat_send").isEmpty)
        #expect(shop.handsFree.pending?.detail == "“ship it”\nThis answers its question.\n\(Self.beside)")
        await shop.handsFree.heard("yes")
        #expect(shop.hub.calls("chat_send").count == 1)
    }

    /// Words said yes to once go again without another, numbers or not, with a request they knew of or none.
    @Test(arguments: [true, false]) func retryNeedsNoSecondYes(asked: Bool) async throws {
        voice.said = "run it with 3 workers"
        let shop = try await coded(asked: asked)
        defer { shop.handsFree.close() }
        shop.hub.fail("chat_send", "The disk is full.")
        press("talk")
        try await eventually("they wait") { shop.handsFree.pending != nil }
        press("confirm")
        try await eventually("Retry shows") { glasses.shown?.controls.first?.label == "Retry" }
        shop.hub.fail("chat_send", nil)
        press(try #require(glasses.shown?.controls.first).id)
        try await shows(["You: run it with 3 workers", "Sent"])
        #expect(shop.handsFree.pending == nil && shop.hub.calls("chat_send").count == 2)
    }

    @Test func retryAsksOnceForEachRequestComeSince() async throws {
        let shop = try await coded(asked: false)
        defer { shop.handsFree.close() }
        shop.hub.fail("chat_send", "The disk is full.")
        press("talk")
        try await shows(["You: ship it", "Not sent", "The disk is full."])
        let retry = try #require(glasses.shown?.controls.first)
        try shop.asksForCode("c1", in: "docs")
        try await eventually("Retry shows") { glasses.shown?.pressable.contains(retry.id) == true }
        press(retry.id)
        #expect(shop.handsFree.pending?.detail == "“ship it”\n\(Self.beside)" && shop.hub.calls("chat_send").count == 1)
        await shop.handsFree.confirm()
        try await eventually("it failed again") { shop.hub.calls("chat_send").count == 2 && glasses.shown?.pressable.contains(retry.id) == true }
        // Told of that one already.
        press(retry.id)
        #expect(shop.handsFree.pending == nil)
        try await eventually("it failed again") { shop.hub.calls("chat_send").count == 3 && glasses.shown?.pressable.contains(retry.id) == true }
        try shop.asksForCode("c2", in: "docs")
        shop.hub.fail("chat_send", nil)
        try await eventually("Retry shows") { glasses.shown?.pressable.contains(retry.id) == true }
        press(retry.id)
        #expect(shop.handsFree.pending != nil && shop.hub.calls("chat_send").count == 3)
        await shop.handsFree.confirm()
        try await eventually("it went") { shop.hub.calls("chat_send").count == 4 }
    }

    /// Without a link the check is the same, and what was let go goes by itself later, unless a request came meanwhile.
    @Test(arguments: [true, false]) func wordsSaidOfflineAskAgainOnlyWhenACodeIsAskedForMeanwhile(asked: Bool) async throws {
        voice.said = "run it with 3 workers"
        let shop = try await coded(asked: false)
        defer { shop.handsFree.close() }
        shop.workspace.apply(.phase(.retrying(reason: "Not connected")))
        shop.hub.fail("chat_send", "Not connected to the workspace.", code: "offline")
        press("talk")
        try await eventually("they wait") { shop.handsFree.pending != nil }
        #expect(shop.hub.calls("chat_send").isEmpty)
        press("confirm")
        try await shows(["You: run it with 3 workers", "Sends once you're back online"])
        if asked { try shop.asksForCode("c1", in: "docs") }
        shop.hub.fail("chat_send", nil)
        shop.workspace.apply(.phase(.live))
        try shop.reconnects()
        guard asked else {
            try await eventually("they went by themselves") { shop.hub.calls("chat_send").count == 2 }
            #expect(shop.handsFree.pending == nil)
            return
        }
        try await eventually("they are held") { shop.workspace.chats[Workshop.docs]?.outgoing.first?.failure != nil }
        #expect(shop.hub.calls("chat_send").count == 1)
        #expect(shop.workspace.chats[Workshop.docs]?.outgoing.first?.failure == "A request for the fleetd app came in first. Retry sends this as a message.")
        try await eventually("Retry shows") { glasses.shown?.controls.first?.label == "Retry" }
        press(try #require(glasses.shown?.controls.first).id)
        #expect(shop.handsFree.pending?.detail == "“run it with 3 workers”\n\(Self.beside)")
        await shop.handsFree.confirm()
        try await eventually("they went") { shop.hub.calls("chat_send").count == 2 }
    }

    @Test func aPhotosWordsAreAskedAboutBesideACodeToo() async throws {
        let glasses = FakeGlasses(photo: Data([1]))
        let shop = try await coded(glasses, asked: false)
        defer { shop.handsFree.close() }
        await shop.handsFree.heard("take a picture and ask if this label is right")
        let before = try #require(shop.handsFree.pending)
        #expect(before.notes.isEmpty)
        try shop.asksForCode("c1", in: "docs")
        await shop.handsFree.confirm()
        #expect(shop.handsFree.pending?.detail == "\(before.detail)\n\(Self.beside)")
        #expect(shop.handsFree.pending?.image != nil && shop.hub.calls("chat_send").isEmpty && shop.hub.calls("attachment_put").isEmpty)
        shop.handsFree.cancelPending()
        #expect(shop.workspace.chats[Workshop.docs]?.outgoing.isEmpty == true)
    }

    /// Once the code is given, words go at once as before.
    @Test func wordsGoAtOnceWhenTheCodeWasGiven() async throws {
        let shop = try await coded()
        defer { shop.handsFree.close() }
        try shop.asksForCode("c1", in: "docs", isOpen: false)
        press("talk")
        try await eventually("they went") { shop.hub.calls("chat_send").count == 1 }
        #expect(shop.handsFree.pending == nil)
    }

    // MARK: Without a display

    @Test func glassesWithoutADisplayHaveTheSameConversation() async throws {
        let glasses = FakeGlasses(hasDisplay: false)
        let shop = try Workshop(glasses: glasses, voice: voice, quiet: true, current: Workshop.docs)
        defer { shop.handsFree.close() }
        glasses.onInput?(.select)
        try await eventually("it was sent") { voice.spoken.last == "Sent to docs." }
        try shop.writes("r1", in: "docs", "Shipped it. All")
        try await eventually("its first sentence is said") { voice.replies["r1"]?.text == "Shipped it. All" }
        try shop.arrives("r1", in: "docs", "Shipped it. All tests pass.")
        // Another bot comes in between; the next words still go to docs.
        try shop.arrives("f2", in: "storefront", "The storefront is live.")
        let hushes = voice.hushes
        voice.said = "Thanks"
        glasses.onInput?(.select)
        #expect(voice.hushes == hushes + 1)
        try await eventually("it was sent") { shop.workspace.chats[Workshop.docs]?.messages.last?.text == "Thanks" }
        #expect(shop.hub.calls("chat_send").count == 2)
    }
}

/// A lead's Markdown on the display: what each block becomes.
@Suite struct ReadableTests {
    private func read(_ markdown: String, live: Bool = false) -> [String] {
        Conversation.paragraphs(markdown, live: live).map { ([$0.mark].compactMap { $0 } + $0.lines).joined(separator: " ") }
    }

    @Test func markdownReadsAsPlainWords() {
        let rows: [(String, [String])] = [
            ("# Done\nAll *three* parts of `stock_sync_job` ran.\n\nNo errors.", ["Done", "All three parts of stock_sync_job ran.", "No errors."]),
            ("1. First\n2. Second\n   - Inner\n\n---\n> Quoted", ["1. First", "2. Second", "• Inner", "Quoted"]),
            ("- [x] Counted\n- [ ] Packed", ["• Done: Counted", "• Packed"]),
            ("See [the plan](https://example.com/a) and 2 * 3 * 4.", ["See the plan and 2 * 3 * 4."]),
            ("It is at https://www.example.com/a/b?c=d now.", ["It is at example.com now."]),
            ("| Shelf | Count |\n| --- | --- |\n| A | 4 |", ["Shelf, Count", "A, 4"]),
            ("Ran it:\n```\nmake\n```\nIt works.", ["Ran it:", "make", "It works."]),
            ("Ran it:\n```\nmake\nmake test\n```", ["Ran it:", "Code on your phone"]),
            ("```mermaid\ngraph TD; a-->b\n```", ["Diagram on your phone"]),
        ]
        for (markdown, plain) in rows { #expect(read(markdown) == plain, "\(markdown)") }
        #expect(Conversation.paragraphs("# Done\nAll of it").map(\.tone) == [.label, .plain])
        #expect(Conversation.paragraphs("1. First").first?.indent ?? 0 > 0)
    }

    /// However deep a list goes, its words keep room, and nothing written is left out.
    @Test func deepListsKeepTheirWords() {
        #expect(read("123456789. 123456789. 123456789. text").joined(separator: " ") == "123456789. 123456789. 123456789. text")
        let deep = (0..<24).map { String(repeating: "  ", count: $0) + "- Level \($0)" }.joined(separator: "\n")
        for width in [GlassesScreen.Layout.text - 8, GlassesScreen.Layout.yours - 8] {
            let shown = Conversation.paragraphs(deep, width: width)
            #expect(shown.allSatisfy { $0.indent <= width / 2 })
            #expect(shown.flatMap(\.lines).contains { $0.hasSuffix("Level 23") })
        }
        // A width no letter fits in still ends.
        #expect(GlassesText.lines("text", width: -30) == ["t", "e", "x", "t"])
    }

    @Test func aCardIsOneLine() {
        let markdown = "Here:\n\n```fleetd-block\n{\"v\":1,\"kind\":\"chart\",\"chart\":\"bar\",\"title\":\"Orders\",\"x\":[\"Mon\",\"Tue\"],\"series\":[{\"name\":\"Orders\",\"values\":[3,5]}]}\n```"
        let shown = Conversation.paragraphs(markdown) { block in if case .card(let card) = block { card.summary } else { "" } }
        #expect(shown.flatMap(\.lines) == ["Here:", "Chart: Orders"])
        #expect(shown.last?.tone == .quiet)
    }

    /// Whatever is written, what the display already shows of it stays as it is.
    @Test func wordsOnTheDisplayStayWhereTheyAre() {
        var before: [String] = []
        let words = Workshop.reply.split(separator: " ", omittingEmptySubsequences: false)
        for end in 1...words.count {
            let lines = Conversation.paragraphs(words.prefix(end).joined(separator: " "), live: true).flatMap(\.lines)
            // The last line grows, or its last word goes to the next.
            #expect(lines.starts(with: before.dropLast(2)), "\(lines.suffix(3))")
            before = lines
        }
    }
}
