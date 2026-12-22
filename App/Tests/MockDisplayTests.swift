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
        try await expect("2 of", "bot-2")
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
        glasses.press("back")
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
        glasses.press("back")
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
