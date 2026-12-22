import Testing
@testable import VoiceKit

/// One row of a table: a reply as written, and as it should be said.
struct Reply: Sendable, CustomTestStringConvertible {
    let markdown: String
    let spoken: String
    init(_ markdown: String, _ spoken: String) {
        self.markdown = markdown
        self.spoken = spoken
    }
    var testDescription: String { "\"\(markdown.prefix(60))\"" }
}

@Suite struct SpokenReplies {
    @Test(arguments: [
        Reply("", ""),
        Reply("  \n\n ", ""),
        Reply("The build is green.", "The build is green."),
        Reply("The build is green", "The build is green."),
        Reply("Done. Tests pass! Anything else?", "Done. Tests pass! Anything else?"),
        // Emphasis.
        Reply("**Done**: the *whole* suite passes", "Done: the whole suite passes."),
        Reply("It is __really__ _very_ ~~not~~ ***done***", "It is really very not done."),
        Reply("Set `max_retry_count` to 3 * 2 * 1", "Set max_retry_count to 3 * 2 * 1."),
        Reply("A snake_case_name and 2 * 3 stay", "A snake_case_name and 2 * 3 stay."),
        Reply("Escaped \\*stars\\* stay", "Escaped *stars* stay."),
        // Code.
        Reply("Run `swift test` first", "Run swift test first."),
        Reply("See `Sources/VoiceKit/CommandParser.swift` for it", "See CommandParser.swift for it."),
        Reply("Run `xcodebuild test -scheme VoiceKit -destination generic/platform=iOS` now", "Run some code now."),
        Reply("Here's the fix:\n\n```swift\nlet a = 1\nprint(a)\n```\n\nShall I ship it?", "Here's the fix. Code on your phone. Shall I ship it?"),
        Reply("~~~\nplain fence\n~~~", "Code on your phone."),
        Reply("First:\n```\na\n```\n```\nb\n```\nThen done.", "First. Code on your phone. Then done."),
        Reply("Still writing:\n\n```swift\nlet unfinished =", "Still writing. Code on your phone."),
        Reply("```mermaid\ngraph TD; a-->b\n```", "A diagram on your phone."),
        // Links.
        Reply("See [the pull request](https://example.com/pull/12) for details.", "See the pull request for details."),
        Reply("It's at https://example.com/a/b?c=d.", "It's at a link."),
        Reply("Docs: <https://example.com/docs>", "Docs: a link."),
        Reply("[https://example.com/x](https://example.com/x)", "a link."),
        Reply("Written up in [Voice notes](artifact:voice-notes).", "Written up in Voice notes."),
        Reply("Written up in artifact:voice-notes@2.", "Written up in a report."),
        Reply("[Ada](person:p_1) approved it", "Ada approved it."),
        Reply("![The login page](https://example.com/a.png)", "an image, The login page."),
        Reply("![](https://example.com/a.png)", "an image."),
        // Structure.
        Reply("# Summary\n\nAll good.\n\n## Next\nShip it", "Summary. All good. Next. Ship it."),
        Reply("Two things:\n- Fix the build\n- **Ship** it!\n* [x] Tested\n", "Two things. Fix the build. Ship it! Tested."),
        Reply("Pick one:\n1. Rebase\n2. Merge", "Pick one. 1, Rebase. 2, Merge."),
        Reply("> A quoted line\n> and another\n\nMy answer", "A quoted line and another. My answer."),
        Reply("Above\n\n---\n\nBelow", "Above. Below."),
        Reply("Line one\nline two", "Line one line two."),
        Reply("Results:\n\n| Test | Time |\n|------|-----:|\n| a | 1 s |\n| b | 2 s |\n\nAll fast.", "Results. A table on your phone. All fast."),
        Reply("Uses <b>bold</b> and &amp; and a<br>break", "Uses bold and & and abreak."),
        Reply("Shipped 🚀 ✅ nice", "Shipped nice."),
        Reply("Took 1.5 s, e.g. on a cold start. Fine.", "Took 1.5 s, e.g. on a cold start. Fine."),
        // fleetd blocks: what the card is, never its JSON.
        Reply("Here it is:\n\n```fleetd-block\n{\"v\":1,\"kind\":\"image\",\"attachmentId\":\"F12\",\"caption\":\"The login page\"}\n```", "Here it is. A photo on your phone: The login page."),
        Reply("```fleetd-block\n{\"v\":1,\"kind\":\"file\",\"attachmentId\":\"F3\"}\n```", "A file on your phone."),
        Reply("```fleetd-block\n{\"v\":1,\"kind\":\"table\",\"title\":\"Slow tests\",\"columns\":[\"a\"],\"rows\":[[\"b\"]]}\n```", "A table on your phone: Slow tests."),
        Reply("```fleetd-block\n{\"v\":1,\"kind\":\"chart\",\"x\":[\"Mon\"],\"series\":[]}\n```", "A chart on your phone."),
        Reply("```fleetd-block\n{\"v\":1,\"kind\":\"checklist\",\"items\":[]}\n```", "A checklist on your phone."),
        Reply("```fleetd-block\n{\"v\":1,\"kind\":\"preview\",\"url\":\"https://example.com\"}\n```", "A card on your phone."),
        Reply("```fleetd-block\nnot json\n```", "A card on your phone."),
    ])
    func cleanup(_ row: Reply) {
        #expect(SpeechText.spoken(row.markdown) == row.spoken)
    }

    @Test func aShortReplyIsSaidWhole() {
        let reply = "One. Two. Three."
        #expect(SpeechText.spoken(reply, limit: reply.count) == reply)
    }

    @Test func aLongReplyStopsAtASentenceAndPointsToThePhone() {
        let reply = "The first sentence is here. The second one follows it. The third never gets said."
        #expect(SpeechText.spoken(reply, limit: 60) == "The first sentence is here. The second one follows it. More on your phone.")
        #expect(SpeechText.spoken(reply, limit: 30) == "The first sentence is here. More on your phone.")
    }

    @Test func oneEndlessSentenceIsCutAtAWord() {
        let reply = "This single sentence simply goes on and on without ever reaching a full stop"
        #expect(SpeechText.spoken(reply, limit: 30) == "This single sentence simply. More on your phone.")
    }

    @Test func theDefaultLimitKeepsRepliesShort() {
        let reply = Array(repeating: "This is one more sentence of a very long reply.", count: 40).joined(separator: " ")
        let spoken = SpeechText.spoken(reply)
        #expect(spoken.hasSuffix(SpeechText.more))
        #expect(spoken.count <= SpeechText.defaultLimit + SpeechText.more.count + 1)
        #expect(spoken.count > SpeechText.defaultLimit / 2)
    }

    @Test func whatIsCutNeverLeavesMarkupBehind() {
        let reply = "**Bold start.** Then `code` and [a link](https://example.com). " + String(repeating: "More words here. ", count: 50)
        let spoken = SpeechText.spoken(reply, limit: 80)
        #expect(spoken.hasPrefix("Bold start. Then code and a link."))
        #expect(!spoken.contains("*") && !spoken.contains("`") && !spoken.contains("http"))
    }

    /// What may be said of a reply that isn't whole yet: never a word that the rest could change.
    @Test(arguments: [
        ("The build is gre", []),
        ("The build is green.", []),
        ("The build is green. ", []),
        ("The build is green. T", ["The build is green."]),
        ("The build is green.\n\n", ["The build is green."]),
        ("## Result\nAll of it", ["Result."]),
        ("Took 1.", []),
        ("Two things:\n- Fix the build\n- Sh", ["Two things.", "Fix the build."]),
        ("See **the plan. It is", []),
        ("Here is the fix.\n\n```sh\nmake", ["Here is the fix."]),
        ("Here is the fix.\n\n```sh\nmake\n```\n", ["Here is the fix.", "Code on your phone."]),
    ] as [(String, [String])])
    func aReplyBeingWritten(_ markdown: String, _ ready: [String]) {
        #expect(SpeechText.ready(markdown) == ready)
    }

    /// Whatever the reply, each sentence said while it is written is one of the whole reply's, in its order.
    @Test func sentencesSaidEarlyAreTheFinalOnes() {
        let reply = "I finished **the checkout**. It loads in 1.2 s, down from 4.8.\n\n1. Moved [the images](https://example.com/a) out\n2. Split `form.tsx`\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\n```sh\nmake\n```\n> Quoted *words*. And more.\n\nShip it?"
        let whole = SpeechText.sentences(reply)
        var said = 0
        for end in reply.indices {
            let ready = SpeechText.ready(String(reply[..<end]))
            #expect(whole.starts(with: ready), "\(reply[..<end])")
            said = max(said, ready.count)
        }
        #expect(said >= whole.count - 1)
    }
}
