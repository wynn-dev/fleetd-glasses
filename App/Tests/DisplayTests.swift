import FleetdKit
import Foundation
import GlassesKit
import Testing
import UIKit
@testable import FleetdGlasses

/// Moving about the glasses' display: what each pinch does, how long text is read, and what may be sent.
@MainActor @Suite struct DisplayTests {
    let glasses = FakeGlasses()

    /// A pinch on what the display shows now.
    private func press(_ control: String) {
        glasses.onInput?(.press(control, screen: glasses.shown?.id ?? ""))
    }

    private func workshop(_ voice: FakeVoice = FakeVoice(), quiet: Bool = false, current: ProjectRef? = nil, options: [String] = ["North", "South"]) async throws -> Workshop {
        let shop = try Workshop(glasses: glasses, voice: voice, quiet: quiet, current: current, options: options)
        if quiet {
            #expect(glasses.shown?.id == "home")
        } else {
            try await eventually("the oldest ask shows") { glasses.shown?.caption == "inventory asks" }
        }
        return shop
    }

    @Test func homeListsWhoNeedsThePersonThenWhoIsWorking() async throws {
        let shop = try await workshop()
        defer { shop.handsFree.close() }
        press("back")
        try await eventually("support's approval was read") { glasses.shown?.rows[safe: 1]?.detail == "Approval" }
        let home = try #require(glasses.shown)
        #expect(home.id == "home")
        #expect(home.rows.map(\.detail) == ["Question", "Approval", "Working", "Working"])
        #expect(home.rows[0].title == "inventory")
        // A long name is shortened to its one line.
        #expect(home.rows[1].title.hasPrefix("customer-support") && home.rows[1].title.hasSuffix("…"))
        // A pinch without a swipe talks, here as everywhere.
        #expect(home.focused == "talk")

        press(home.rows[1].id)
        #expect(glasses.shown?.caption?.hasSuffix("needs approval") == true)
        #expect(shop.model.activeBot == Workshop.support)
        press("back")
        press(Screens.open(Workshop.storefront))
        try await eventually("its reply was read") { glasses.shown?.said.first?.hasPrefix("I finished") == true }
        #expect(glasses.shown?.thread?.name == "storefront" && glasses.shown?.thread?.status == "Working")
        // The question it went back from is still there to open.
        press("home")
        #expect(glasses.shown?.id == "home")
        press(Screens.open(Workshop.inventory))
        #expect(glasses.shown?.rows.map(\.title) == ["North", "South"])
    }

    /// A lead that asks for words, with no options to pick, waits on the person like any other.
    @Test func aQuestionToAnswerInWordsIsOnHomeAndItsAnswerWaitsForAYes() async throws {
        let shop = try Workshop(glasses: glasses, voice: FakeVoice(said: "Full changelog"), quiet: true, asking: "Short summary or a full changelog?")
        defer { shop.handsFree.close() }
        #expect(glasses.shown?.heading == nil)
        #expect(glasses.shown?.rows.first?.title == "docs")
        press(Screens.open(Workshop.docs))
        try await eventually("its question shows") { glasses.shown?.said == ["Short summary or a full changelog?"] }
        // The bot says more meanwhile: the question is still what opens.
        try await eventually("its chat was read") { shop.workspace.chats[Workshop.docs]?.waitingRead == true }
        try shop.arrives("d2", in: "docs", "The build is green.")
        press("home")
        #expect(glasses.shown?.rows.first?.detail == "Question")
        press(Screens.open(Workshop.docs))
        #expect(glasses.shown?.said == ["Short summary or a full changelog?", "The build is green."])

        press("talk")
        try await eventually("the answer waits for a yes") { shop.handsFree.pending != nil }
        #expect(glasses.shown?.heading == "Send this?")
        #expect(glasses.shown?.text == ["“Full changelog”"] && glasses.shown?.note == ["This answers its question."])
        #expect(shop.hub.calls("chat_send").isEmpty)
        press("confirm")
        // Until the hub has said it took the words, its question is still open.
        try await eventually("it was sent") { glasses.shown?.said.last == "Sent" }
        // Answered: the next message isn't asked about.
        await shop.handsFree.heard("tell docs thanks")
        #expect(shop.handsFree.pending == nil)
        #expect(shop.hub.calls("chat_send").count == 2)
    }

    /// Whose question it is can't be told until the hub says who the wearer is: words that may answer it wait for a yes.
    @Test func aQuestionForSomeoneWaitsForAYesWhileTheWearerIsUnknown() async throws {
        let shop = try Workshop(glasses: glasses, voice: FakeVoice(), quiet: true, asking: "Short summary or a full changelog?", askedOf: "p1", current: Workshop.docs)
        defer { shop.handsFree.close() }
        await shop.workspace.open(Workshop.docs)
        try await eventually("who the wearer is was asked again") { shop.hub.calls("hub_info").count > 1 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(shop.workspace.me == nil && glasses.shown?.rows.first?.detail == "Checking")
        // Read once, not over and over: the chat's page, what waits behind it, and the glasses' own read.
        #expect(shop.hub.calls("chat_history").count <= 3)
        await shop.handsFree.heard("Full changelog")
        #expect(shop.handsFree.pending != nil && shop.hub.calls("chat_send").isEmpty)
        #expect(glasses.shown?.text == ["“Full changelog”"] && glasses.shown?.note == ["It may have a question waiting: this would answer it."])
        await shop.handsFree.heard("yes")
        #expect(shop.hub.calls("chat_send").count == 1)
    }

    @Test func homeIsCalmWithNothingWaiting() async throws {
        let shop = try await workshop(quiet: true)
        defer { shop.handsFree.close() }
        let home = try #require(glasses.shown)
        #expect(home.heading == "All quiet")
        #expect(home.focused == "talk")
        #expect(home.rows.count == 3)
        #expect(!home.wakes)
    }

    @Test func aLongReplyIsReadPageByPage() async throws {
        let shop = try await workshop(quiet: true, current: Workshop.storefront)
        defer { shop.handsFree.close() }
        #expect(glasses.shown?.aside == "to storefront")
        press(Screens.open(Workshop.storefront))
        try await eventually("its reply was read") { glasses.shown?.said.first?.hasPrefix("I finished") == true }
        var read = try #require(glasses.shown).said
        #expect(glasses.shown?.focused == "talk")
        while glasses.shown?.pressable.contains("next") == true {
            press("next")
            read += try #require(glasses.shown).said
            // Reading on is one pinch a page, until the last.
            #expect(glasses.shown?.focused == (glasses.shown?.pressable.contains("next") == true ? "next" : "talk"))
        }
        let words = read.joined(separator: " ")
        #expect(words.contains("the checkout work. The") && words.contains("• Split payment_form.tsx out") && words.hasSuffix("list on screen."))
        #expect(words.contains("npm run build"))
        // Another reply while they read back doesn't pull the page away.
        press("earlier")
        let page = try #require(glasses.shown)
        #expect(page.pressable == ["talk", "next", "newest"] || page.pressable == ["talk", "next", "earlier", "newest"])
        try shop.arrives("f2", in: "storefront", "One more thing.")
        #expect(glasses.shown == page)
        press("newest")
        try await eventually("the newest shows") { glasses.shown?.said == ["One more thing."] }
        press("home")
        #expect(glasses.shown?.id == "home")
    }

    @Test func anApprovalTakesASecondPinchOnWhatTheDisplayShows() async throws {
        let shop = try await workshop()
        defer { shop.handsFree.close() }
        press("back")
        try await eventually("support's approval was read") { glasses.shown?.rows[safe: 1]?.detail == "Approval" }
        press(Screens.open(Workshop.support))
        let ask = try #require(glasses.shown)
        #expect(ask.heading == "Copy December's stock levels to the backup")
        #expect(ask.text == ["On workshop, in /srv/warehouse"])
        #expect(!ask.text.joined().contains("rsync"))

        // The exact command is one pinch away, and can't be approved from there.
        press("command")
        var lines: [String] = []
        while true {
            let screen = try #require(glasses.shown)
            #expect(!screen.pressable.contains("approve") && !screen.pressable.contains("confirm"))
            lines += screen.text
            guard screen.pressable.contains("next") else { break }
            press("next")
        }
        let whole = lines.joined(separator: "\n").replacingOccurrences(of: "\\\n", with: "")
        #expect(whole == "rsync --archive --delete --exclude 'tmp files' /srv/warehouse/exports/2026/december/regional-stock-levels-final.csv backup-europe:/srv/archive/warehouse/exports/2026/december/ --log-file /var/log/warehouse/rsync-december.log")
        while glasses.shown?.id != ask.id { press("back") }

        press("approve")
        let confirm = try #require(glasses.shown)
        #expect(confirm.heading == "Approve this?")
        #expect(confirm.focused == "confirm")
        #expect(shop.hub.calls("approval_answer").isEmpty)
        // A pinch made on another screen, before or since, says nothing about this one.
        glasses.onInput?(.press("confirm", screen: ask.id))
        glasses.onInput?(.press("approve", screen: ask.id))
        glasses.onInput?(.press("confirm", screen: "confirm:another:0"))
        glasses.onInput?(.select)
        press("command")
        glasses.onInput?(.press("confirm", screen: confirm.id))
        #expect(shop.handsFree.pending != nil)
        press("back")
        press("cancel")
        #expect(glasses.shown?.id == ask.id)
        glasses.onInput?(.press("confirm", screen: confirm.id))
        try await Task.sleep(for: .milliseconds(50))
        #expect(shop.hub.calls("approval_answer").isEmpty)

        press("approve")
        press("confirm")
        try await eventually("it was approved") { glasses.shown?.heading == "Approved" }
        #expect(shop.hub.calls("approval_answer").count == 1)
        // Then on by itself, not to the approval again though the hub still lists it.
        try await eventually("the display moved on") { glasses.shown?.id != nil && glasses.shown?.heading != "Approved" }
        #expect(glasses.shown?.id == "home")
    }

    @Test func aLongAnswerIsReadToItsEndBeforeAPinchSendsIt() async throws {
        let long = (1...30).map { "Step \($0) counts shelf \($0) again." }.joined(separator: " ")
        let shop = try await workshop(options: ["No", long])
        defer { shop.handsFree.close() }
        #expect(glasses.shown?.focused == "talk")
        // The display can't scroll inside a row: the answer is only begun there.
        for row in try #require(glasses.shown).rows {
            #expect(GlassesText.lines(row.title, width: GlassesScreen.Row.titleWidth(detail: nil)).count <= 3)
        }
        #expect(glasses.shown?.rows[1].title.hasSuffix("…") == true)
        press("option.1")
        var read: [String] = []
        while glasses.shown?.pressable.contains("confirm") == false {
            read += try #require(glasses.shown).text
            #expect(glasses.shown?.focused == "next")
            press("next")
        }
        read += try #require(glasses.shown).text
        #expect(read.count > 1 && read.joined(separator: " ") == long)
        #expect(shop.hub.calls("chat_send").isEmpty)
        press("confirm")
        try await eventually("it was sent") { shop.hub.calls("chat_send").count == 1 }
    }

    @Test func whyASendFailedIsReadToItsEnd() async throws {
        let shop = try await workshop(quiet: true, current: Workshop.docs)
        defer { shop.handsFree.close() }
        shop.hub.fail("chat_send", Workshop.failure)
        await shop.handsFree.heard("ship it")
        var read = try #require(glasses.shown).said
        #expect(read.prefix(2) == ["You: ship it", "Not sent"])
        #expect(glasses.shown?.controls.first?.label == "Retry" && glasses.shown?.pressable.contains("talk") == true)
        while glasses.shown?.pressable.contains("next") == true {
            press("next")
            read += try #require(glasses.shown).said
        }
        #expect(read.count > 3 && read.dropFirst(2).joined(separator: " ") == Workshop.failure)
        press("home")
        // It stays there to send again.
        #expect(glasses.shown?.rows.first?.title == "docs" && glasses.shown?.rows.first?.detail == "Not sent")
    }

    @Test func aChatThatCannotBeReadSaysWhy() async throws {
        let shop = try await workshop(quiet: true, current: Workshop.docs)
        defer { shop.handsFree.close() }
        shop.hub.fail("chat_history", Workshop.failure)
        press(Screens.open(Workshop.docs))
        try await eventually("why shows") { glasses.shown?.said.first?.hasPrefix("Part 1") == true }
        var read = try #require(glasses.shown).said
        while glasses.shown?.pressable.contains("next") == true {
            press("next")
            read += try #require(glasses.shown).said
        }
        #expect(read.joined(separator: " ") == Workshop.failure)
    }

    @Test func aCommandKeepsItsLinesAndSpaces() {
        func shown(_ command: String) -> [String] { Screens.command(command, id: "c", bot: "docs", page: 0).text }
        let gap = "\u{a0}"
        #expect(shown("python3 -c 'if ready:\n    send()\nlog()'") == ["python3 -c 'if ready:", "\(gap)\(gap)\(gap)\(gap)send()", "log()'"])
        #expect(shown("printf 'a  b\n\n\tc\r'") == ["printf 'a \(gap)b", gap, "\\tc\\r'"])
        // A space that isn't one, and marks that turn text around, are spelled out.
        #expect(shown("rm a\u{a0}b \u{202e}c") == ["rm a\\u{a0}b \\u{202e}c"])
        // Different commands never look the same: a tab and a backslash with a t, a space that ends a line and none.
        #expect(shown("cut -d '\t' -f2") == ["cut -d '\\t' -f2"])
        #expect(shown(#"cut -d '\t' -f2"#) == [#"cut -d '\\t' -f2"#])
        #expect(shown("echo 'a \n  \nb'") == [#"echo 'a\u{20}"#, "\(gap)\\u{20}", "b'"])
        // Nor is an escape cut in two where a long word goes on.
        for before in 1...8 {
            let word = shown(String(repeating: "x", count: before) + String(repeating: "\\", count: 120))
            #expect(word.count > 1 && word.dropLast().allSatisfy { !$0.reversed().prefix { $0 == "\\" }.count.isMultiple(of: 2) })
        }
        // A line that goes on in the next says so; one that ends doesn't.
        let long = "echo " + (1...12).map { "shelf-\($0)" }.joined(separator: " ")
        let lines = shown(long + "\ndone")
        #expect(lines.dropLast(2).allSatisfy { $0.hasSuffix(" \\") } && lines.suffix(2).allSatisfy { !$0.hasSuffix("\\") })
        #expect(lines.joined(separator: "\n").replacingOccurrences(of: "\\\n", with: "") == long + "\ndone")
    }

    @Test func aNewAskDoesNotPullTheDisplayFromUnderThePinch() async throws {
        let voice = FakeVoice()
        let shop = try await workshop(voice, quiet: true)
        defer { shop.handsFree.close() }
        press(Screens.open(Workshop.docs))
        try await eventually("its reply was read") { glasses.shown?.said == ["The setup guide is up to date."] }
        try shop.arrives("d2", in: "docs", "Publish it?", options: ["Yes", "Later"])
        try await Task.sleep(for: .milliseconds(100))
        #expect(glasses.shown?.thread?.name == "docs")
        #expect(!voice.spoken.contains { $0.contains("Publish") })
    }

    @Test func aReplyAndANewAskTakeAnIdleDisplay() async throws {
        let voice = FakeVoice()
        let shop = try await workshop(voice, quiet: true)
        defer { shop.handsFree.close() }
        shop.model.path = [Workshop.docs]
        await shop.workspace.open(Workshop.docs)
        try shop.arrives("d2", in: "docs", "Published the guide.")
        #expect(glasses.shown?.said == ["Published the guide."])
        #expect(voice.spoken == ["Published the guide."])
    }

    @Test func listeningStaysStillAsWordsArrive() async throws {
        let said = "tell inventory to run the full block for all three regions and check that every shelf is counted twice before the morning shift starts"
        let voice = FakeVoice(said: said, waits: true)
        let shop = try await workshop(voice, quiet: true)
        defer { shop.handsFree.close() }
        let before = glasses.sent.count
        press("talk")
        try await eventually("the words are on the display") { glasses.shown?.text.last?.hasSuffix("shift starts") == true }
        // Two dozen words, and the display was redrawn once for them.
        let sent = glasses.sent[before...]
        #expect(sent.count == 2)
        for screen in sent {
            #expect(screen.text.count == 3 && screen.heading == "Listening" && screen.focused == "done")
        }
        press("done")
        try await eventually("it was sent") { glasses.shown?.said.last == "Sent" }
        #expect(glasses.shown?.thread?.name == "inventory")
        #expect(shop.hub.calls("chat_send").count == 1)
    }

    @Test func talkingOnABotsScreenGoesToThatBot() async throws {
        let shop = try await workshop(FakeVoice(said: "ship it"))
        defer { shop.handsFree.close() }
        shop.model.path = [Workshop.docs]
        // Inventory's question is on the display, docs' chat on the phone.
        press("talk")
        try await eventually("a message to inventory waits for a yes") { shop.handsFree.pending != nil }
        #expect(shop.handsFree.pending?.bot == "inventory")
        #expect(glasses.shown?.heading == "Send this?")
    }

    @Test func glassesWithoutADisplayPinchToTalkAndToConfirm() async throws {
        let glasses = FakeGlasses(hasDisplay: false)
        let shop = try Workshop(glasses: glasses, voice: FakeVoice(said: "option two"), options: ["North", "South"])
        defer { shop.handsFree.close() }
        try await eventually("the question was read") { shop.handsFree.pending == nil && glasses.shown?.caption == "inventory asks" }
        glasses.onInput?(.select)
        try await eventually("the answer waits for a yes") { shop.handsFree.pending?.detail == "South" }
        #expect(shop.hub.calls("chat_send").isEmpty)
        glasses.onInput?(.select)
        try await eventually("it was sent") { shop.hub.calls("chat_send").count == 1 }
    }

    /// Nothing on any screen is wider than the display lets it be: names, captions, labels and the widest bar.
    @Test func everyLineFits() async throws {
        let shop = try await workshop(options: ["Yes", String(repeating: "unbroken", count: 20)])
        defer { shop.handsFree.close() }
        press("option.1")
        press("cancel")
        press("back")
        try await eventually("support's approval was read") { glasses.shown?.rows[safe: 1]?.detail == "Approval" }
        press(Screens.open(Workshop.support))
        press("command")
        press("next")
        press("back")
        press("back")
        press("approve")
        press("cancel")
        press("back")
        press(Screens.open(Workshop.storefront))
        try await eventually("its reply was read") { glasses.shown?.said.first?.hasPrefix("I finished") == true }
        while glasses.shown?.pressable.contains("next") == true { press("next") }
        press("earlier")
        for screen in glasses.sent {
            let width = GlassesScreen.Layout.text
            if let caption = screen.caption { #expect(GlassesText.width(caption, .meta) <= width) }
            for word in screen.text.flatMap({ $0.split(separator: " ") }) { #expect(GlassesText.width(String(word)) <= width) }
            for bubble in screen.thread?.bubbles ?? [] {
                let width = bubble.from == .you ? GlassesScreen.Layout.yours : width
                for paragraph in bubble.paragraphs {
                    for line in paragraph.lines { #expect(GlassesText.width(line, paragraph.style) + paragraph.indent <= width, "\(line)") }
                }
            }
            for row in screen.rows {
                for word in row.title.split(separator: " ") { #expect(GlassesText.width(String(word)) <= GlassesScreen.Row.titleWidth(detail: row.detail)) }
            }
            // A button is its label and 52 of padding, the highlighted one 64 and larger.
            let bar = screen.controls.reduce(0) { $0 + GlassesText.width($1.label, .meta) + 72 }
            #expect(bar <= GlassesScreen.Layout.side - 24)
        }
    }

    /// Home says whom Talk speaks to: another chat opened on the phone shows there without waiting.
    @Test func homeNamesTheChatOpenOnThePhoneAtOnce() async throws {
        let shop = try Workshop(glasses: glasses, voice: FakeVoice(), quiet: true, pace: HandsFree.Pace())
        defer { shop.handsFree.close() }
        try await eventually("Home shows") { glasses.shown?.aside == "to any bot" }
        shop.model.path = [Workshop.docs]
        try await eventually("it names docs") { glasses.shown?.aside == "to docs" }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
