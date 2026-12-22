import FleetdKit
import Foundation
import GlassesKit
import Testing
@testable import FleetdGlasses

/// Every screen on Meta's mock glasses, through the SDK: what the wearer does, and what the display is then sent. With
/// `PAYLOADS` set to a folder, each screen's content is kept there, to draw with the SDK's own renderer.
@MainActor @Suite(.serialized) struct MockDisplayTests {
    private static let paired = GlassesLayer(simulated: true)
    private var glasses: GlassesLayer { Self.paired }

    /// Waits until the display was sent a screen holding `words`, and keeps it.
    private func expect(_ words: String, _ name: String) async throws {
        var content = Data()
        var shown = ""
        for _ in 0..<500 {
            content = try await glasses.simulatorContent() ?? Data()
            shown = Self.words(try JSONSerialization.jsonObject(with: content))
            if shown.contains(words) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(shown.contains(words), "\(name)")
        if let folder = ProcessInfo.processInfo.environment["PAYLOADS"] {
            try content.write(to: URL(filePath: folder).appending(path: "\(name).json"))
        }
    }

    /// All the words of the components, in order.
    private static func words(_ node: Any) -> String {
        if let list = node as? [Any] { return list.map(words).joined(separator: "\n") }
        guard let node = node as? [String: Any] else { return "" }
        return (["content", "title", "children", "root"].compactMap { key in (node[key] as? String) ?? node[key].map(words) }).joined(separator: "\n")
    }

    private func shop(_ voice: FakeVoice = FakeVoice(waits: true), quiet: Bool = false, current: ProjectRef? = nil, options: [String]? = nil) async throws -> Workshop {
        await glasses.connect()
        try await eventually("the mock glasses connected: \(glasses.status)") { glasses.status.isConnected }
        if let options { return try Workshop(glasses: glasses, voice: voice, quiet: quiet, current: current, options: options) }
        return try Workshop(glasses: glasses, voice: voice, quiet: quiet, current: current)
    }

    @Test func longContent() async throws {
        let voice = FakeVoice(said: "tell inventory to run the full block for all three regions and check that every shelf is counted twice before the morning shift starts", waits: true)
        let shop = try await shop(voice, current: Workshop.storefront)
        defer { shop.handsFree.close() }
        try await expect("Skip tonight", "ask-4")
        glasses.press("option.2")
        try await expect("Send this answer?", "confirm-answer")
        glasses.press("cancel")
        glasses.press("back")
        try await eventually("support's approval was read") { glasses.shown?.rows[safe: 1]?.detail == "Approval" }
        try await expect("Approval", "home")
        glasses.press(Screens.open(Workshop.support))
        try await expect("needs approval", "approval")
        glasses.press("command")
        try await expect("rsync", "command-1")
        glasses.press("back")
        glasses.press("approve")
        try await expect("Approve this?", "confirm-approval")
        glasses.press("confirm")
        try await expect("Approved", "approved")
        glasses.press("home")
        glasses.press(Screens.open(Workshop.storefront))
        try await expect("I finished", "bot-1")
        glasses.press("next")
        try await expect("less work", "bot-2")
        glasses.press("talk")
        try await expect("shift starts", "listening")
        glasses.press("done")
        try await expect("This answers its question.", "confirm-message")
        voice.said = "take a picture and ask whether this pallet label matches the order that came in this morning"
        glasses.press("cancel")
        glasses.press("talk")
        try await eventually("it listens") { voice.isListening }
        glasses.press("done")
        try await expect("Send photo?", "confirm-photo")
        glasses.press("cancel")
        voice.said = "option nine"
        glasses.press("home")
        glasses.press(Screens.open(Workshop.inventory))
        glasses.press("talk")
        try await eventually("it listens") { voice.isListening }
        glasses.press("done")
        try await expect("Not done", "problem")
    }

    @Test func shortContent() async throws {
        let voice = FakeVoice(said: "ship it", waits: true)
        let shop = try await shop(voice, quiet: true, current: Workshop.docs)
        defer { shop.handsFree.close() }
        try await expect("All quiet", "short-home")
        glasses.press(Screens.open(Workshop.docs))
        try await expect("The setup guide", "short-bot")
        glasses.press("talk")
        try await expect("ship it", "short-listening")
        glasses.press("done")
        try await expect("Sent", "short-sent")
        try shop.works("docs")
        try await expect("Working", "short-working")
        try shop.writes("r1", in: "docs", "Shipped it. All")
        try await expect("All", "short-writing")
        try shop.arrives("r1", in: "docs", "Shipped it. All tests pass.")
        try shop.works("docs", false)
        try await expect("Earlier", "short-reply")
        glasses.press("earlier")
        try await expect("Newest", "short-earlier")
        glasses.press("newest")
        voice.said = ""
        try await talk(voice)
        try await expect("Didn't catch that", "short-not-heard")
        shop.hub.fail("chat_send", "The disk is full.")
        voice.said = "ship the guide too"
        try await talk(voice)
        try await expect("Not sent", "short-not-sent")
        glasses.press("home")
        try await expect("Not sent", "home-not-sent")
        // One that went since leaves it behind: Retry is with its words.
        glasses.press(Screens.open(Workshop.docs))
        shop.hub.fail("chat_send", nil)
        voice.said = "wait for the review first"
        try await talk(voice)
        try await expect("1 not sent", "short-one-not-sent")
        glasses.press("earlier")
        try await expect("Retry", "short-not-sent-earlier")
        glasses.press("home")
        glasses.press(Screens.open(Workshop.storefront))
        shop.hub.fail("chat_send", "Not connected.", code: "offline")
        shop.workspace.apply(.phase(.retrying(reason: "Not connected")))
        voice.said = "go live"
        try await talk(voice)
        try await expect("back online", "short-offline")
    }

    /// The lead waits for a code only the fleetd app takes: what is said waits for a pinch, and so do numbers whatever waits.
    @Test func besideACodeAskedFor() async throws {
        let voice = FakeVoice(said: "skip it for now", waits: true)
        let shop = try await shop(voice, quiet: true, current: Workshop.docs)
        defer { shop.handsFree.close() }
        glasses.press(Screens.open(Workshop.docs))
        try await expect("The setup guide", "short-bot")
        try shop.asksForCode("c1", in: "docs")
        try await expect("fleetd app", "code-asked")
        try await talk(voice)
        try await expect("skip it for now", "code-confirm-short")
        glasses.press("cancel")
        voice.said = "what is this code for, and can you carry on with the rest of the guide while I look for my phone, which I left somewhere in the kitchen this morning"
        try await talk(voice)
        try await expect("what is this code for", "code-confirm-long")
        glasses.press("cancel")
        voice.said = "take a picture and ask whether this is the right label"
        try await talk(voice)
        try await expect("Send photo?", "code-confirm-photo")
        glasses.press("cancel")
        try shop.asksForCode("c1", in: "docs", isOpen: false)
        voice.said = "run it with 3 workers"
        try await talk(voice)
        try await expect("run it with 3 workers", "numbers-confirm")
    }

    /// Says what the voice has to say, to the bot on the display.
    private func talk(_ voice: FakeVoice) async throws {
        try await eventually("Talk is there") { glasses.shown?.pressable.contains("talk") == true }
        glasses.press("talk")
        try await eventually("it listens") { voice.isListening }
        glasses.press("done")
    }

    /// A conversation of long words, a long reply written in Markdown, long names and a long history.
    @Test func aLongConversation() async throws {
        let voice = FakeVoice(said: "how did the restock go last night, and is there anything left that I should look at before the regional call this morning", waits: true)
        let older: [(mine: Bool, text: String)] = [
            (true, "Did the import finish?"), (false, "It did, at 02:14. Every file but one came through."),
            (true, "Which one?"), (false, "The north's price list. Their export stopped halfway, so I asked for a new one and it's in now."),
            (true, "Good. Run the restock tonight for all five regions, three at a time, and keep the two in the north for last"), (false, "On it. I'll start at midnight."),
        ]
        await glasses.connect()
        let shop = try Workshop(glasses: glasses, voice: voice, quiet: true, current: Workshop.docs, older: older)
        defer { shop.handsFree.close() }
        glasses.press(Screens.open(Workshop.docs))
        try await eventually("its chat was read") { shop.workspace.chats[Workshop.docs]?.waitingRead == true }
        glasses.press("talk")
        try await expect("this morning", "long-listening")
        glasses.press("done")
        try await expect("Sent", "long-sent")
        try shop.works("docs")
        try await expect("Working", "long-working")
        let start = "## Restock\nAll five regions ran. Four are done and the **north** is short.\n\n1. Coast: 1,240 items\n2. Hills: 890"
        try shop.writes("r1", in: "docs", start)
        try await expect("short.", "long-writing")
        let chart = "```fleetd-block\n{\"v\":1,\"kind\":\"chart\",\"chart\":\"bar\",\"title\":\"Items by region\",\"x\":[\"Coast\",\"Hills\"],\"series\":[{\"name\":\"Items\",\"values\":[1240,890]}]}\n```"
        let reply = start + " items\n3. Islands: 412 items\n\n\(chart)\n\nThe north ran out of pallets, so 38 shelves wait. Look at `north_orders.csv` before the call:\n\n```sh\npython3 check.py --region north\npython3 order.py --rush\n```\n\nSupplier details are at https://www.example.com/suppliers/north/2026/december?view=all."
        try shop.writes("r1", in: "docs", reply)
        voice.says("Look at north_orders.csv before the call.", of: "r1")
        try await expect("before the call", "long-reply")
        try shop.arrives("r1", in: "docs", reply)
        try shop.works("docs", false)
        voice.says("Supplier details are at example.com.", of: "r1")
        voice.says(nil, of: "r1")
        try await expect("example.com", "long-reply-end")
        voice.said = "order the pallets"
        try await talk(voice)
        try await expect("order the pallets", "long-next")
        await shop.handsFree.heard("tell storefront to go live after the call")
        try shop.arrives("r2", in: "docs", "The pallets are here.")
        try await expect("docs replied", "long-other-bot")
        glasses.press("home")
        try await expect("New", "home-news")
        glasses.press(Screens.open(Workshop.docs))
        try await expect("pallets are here", "long-newest")
        for page in 1...4 {
            let before = glasses.shown
            glasses.press("earlier")
            try await eventually("an earlier page shows") { glasses.shown?.thread?.status != "Loading" && glasses.shown?.thread != before?.thread }
            try await expect("Newest", "long-earlier-\(page)")
        }
        glasses.press("newest")
        voice.breaks = .interrupted
        voice.said = "yes, but keep the two warehouses in the north for last and"
        try await talk(voice)
        try await expect("Not done", "long-cut-off")
        glasses.press("home")
        glasses.press(Screens.open(Workshop.docs))
        shop.hub.fail("chat_send", Workshop.failure)
        voice.said = "order more pallets for the north and tell me when they ship"
        try await talk(voice)
        try await expect("Not sent", "long-not-sent")
    }

    /// A long name beside a status, with nothing said yet.
    @Test func aLongName() async throws {
        let shop = try await shop(FakeVoice(said: "hello", waits: true), quiet: true, current: Workshop.support)
        defer { shop.handsFree.close() }
        glasses.press(Screens.open(Workshop.support))
        try await expect("No messages yet", "name-empty")
        await shop.handsFree.heard("tell storefront to go live")
        glasses.press("home")
        glasses.press(Screens.open(Workshop.support))
        try shop.arrives("f2", in: "storefront", "It's live.")
        try await expect("storefront replied", "name-other-bot")
    }

    /// What is too long for a screen, and a question with no options.
    @Test func theLongestContent() async throws {
        let option = "All five regions, three at a time, counting every shelf twice before the morning shift starts and once more after it ends"
        await glasses.connect()
        try await eventually("the mock glasses connected: \(glasses.status)") { glasses.status.isConnected }
        let shop = try Workshop(glasses: glasses, voice: FakeVoice(waits: true), asking: "What should the release note say about the new coupon box?", command: Workshop.script, options: ["Only the north", option])
        defer { shop.handsFree.close() }
        try await expect("All five regions", "long-option")
        glasses.press("back")
        try await eventually("every ask was read") { glasses.shown?.rows.prefix(3).map(\.detail) == ["Question", "Approval", "Question"] }
        try await expect("docs", "home-written")
        glasses.press(Screens.open(Workshop.docs))
        try await expect("release note", "written")
        glasses.press("home")
        glasses.press(Screens.open(Workshop.support))
        glasses.press("command")
        try await expect("python3", "script")
        glasses.press("back")
        shop.hub.fail("approval_answer", Workshop.failure)
        glasses.press("approve")
        glasses.press("confirm")
        try await expect("Part 1", "problem-1")
        glasses.press("next")
        try await expect("2 of", "problem-2")
    }

    @Test func manyAndFewOptions() async throws {
        for (name, options) in [("ask-2", ["Yes", "No"]), ("ask-6", ["Aisle one", "Aisle two, with the cold store and the loading bay behind it", "Aisle three", "Aisle four", "Aisle five", "None of them"])] {
            let shop = try await shop(options: options)
            defer { shop.handsFree.close() }
            try await expect(options[1], name)
        }
    }
}
