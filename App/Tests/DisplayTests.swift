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
        try await eventually("its reply was read") { glasses.shown?.text.first?.hasPrefix("I finished") == true }
        #expect(glasses.shown?.heading == "storefront")
        // The question it went back from is still there to open.
        press("back")
        #expect(glasses.shown?.id == "home")
        press(Screens.open(Workshop.inventory))
        #expect(glasses.shown?.rows.map(\.title) == ["North", "South"])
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
        try await eventually("its reply was read") { glasses.shown?.text.first?.hasPrefix("I finished") == true }
        var read = try #require(glasses.shown).text
        #expect(glasses.shown?.focused == "talk")
        #expect(glasses.shown?.note.first?.hasPrefix("1 of ") == true)
        while glasses.shown?.pressable.contains("next") == true {
            press("next")
            read += try #require(glasses.shown).text
            // Reading on is one pinch a page, until the last.
            #expect(glasses.shown?.focused == (glasses.shown?.pressable.contains("next") == true ? "next" : "talk"))
        }
        let words = read.joined(separator: " ")
        #expect(words == Screens.paragraphs(Workshop.reply).joined(separator: " "))
        #expect(words.contains("the checkout work. The") && words.contains("- Split payment_form.tsx out") && words.hasSuffix("list on screen."))
        #expect(words.contains("Code on your phone") && !words.contains("npm"))
        // Another reply meanwhile doesn't pull the page away.
        let page = glasses.shown
        try shop.arrives("f2", in: "storefront", "One more thing.")
        #expect(glasses.shown == page)
        press("back")
        #expect(glasses.shown?.note.first?.hasPrefix("1 of ") == false)
        while glasses.shown?.id != "home" { press("back") }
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
        let whole = lines.joined(separator: "\n").replacingOccurrences(of: "\\\n", with: "").replacingOccurrences(of: "\n", with: " ")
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

    @Test func aNewAskDoesNotPullTheDisplayFromUnderThePinch() async throws {
        let voice = FakeVoice()
        let shop = try await workshop(voice, quiet: true)
        defer { shop.handsFree.close() }
        press(Screens.open(Workshop.docs))
        try await eventually("its reply was read") { glasses.shown?.text == ["The setup guide is up to date."] }
        try shop.arrives("d2", in: "docs", "Publish it?", options: ["Yes", "Later"])
        try await Task.sleep(for: .milliseconds(100))
        #expect(glasses.shown?.heading == "docs")
        #expect(!voice.spoken.contains { $0.contains("Publish") })
    }

    @Test func aReplyAndANewAskTakeAnIdleDisplay() async throws {
        let voice = FakeVoice()
        let shop = try await workshop(voice, quiet: true)
        defer { shop.handsFree.close() }
        shop.model.path = [Workshop.docs]
        await shop.workspace.open(Workshop.docs)
        try shop.arrives("d2", in: "docs", "Published the guide.")
        #expect(glasses.shown?.text == ["Published the guide."])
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
        try await eventually("it was sent") { glasses.shown?.heading == "Sent" }
        #expect(glasses.shown?.caption == "To inventory")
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

    @Test func markdownReadsAsPlainWords() {
        let rows: [(String, [String])] = [
            ("# Done\nAll *three* parts of `stock_sync_job` ran.\nNo errors.", ["Done", "All three parts of stock_sync_job ran. No errors."]),
            ("1. First\n2. Second\n\n---\n> Quoted", ["1. First", "2. Second", "Quoted"]),
            ("See [the plan](https://example.com/a) and 2 * 3 * 4.", ["See the plan and 2 * 3 * 4."]),
            ("| Shelf | Count |\n| --- | --- |\n| A | 4 |", ["Shelf, Count", "A, 4"]),
            ("Ran it:\n```\nmake\n```\nIt works.", ["Ran it:", "Code on your phone", "It works."]),
        ]
        for (markdown, plain) in rows { #expect(Screens.paragraphs(markdown) == plain) }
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
        for screen in glasses.sent {
            let width = GlassesScreen.Layout.text
            if let caption = screen.caption { #expect(GlassesText.width(caption, .meta) <= width) }
            for word in screen.text.flatMap({ $0.split(separator: " ") }) { #expect(GlassesText.width(String(word)) <= width) }
            for row in screen.rows {
                for word in row.title.split(separator: " ") { #expect(GlassesText.width(String(word)) <= GlassesScreen.Row.titleWidth(detail: row.detail)) }
            }
            // A button is its label and 52 of padding, the highlighted one 64 and larger.
            let bar = screen.controls.reduce(0) { $0 + GlassesText.width($1.label, .meta) + 72 }
            #expect(bar <= GlassesScreen.Layout.side - 24)
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
