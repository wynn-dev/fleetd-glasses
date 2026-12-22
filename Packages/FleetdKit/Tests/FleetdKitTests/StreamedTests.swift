import Foundation
import Testing
@testable import FleetdKit

/// A reply being written has the bubbles the workspace will give the finished one.
@Suite struct StreamedTests {
    @Test(arguments: [
        ("", []),
        ("One line", ["One line"]),
        ("First.\nStill first.\n\nSecond.", ["First.\nStill first.", "Second."]),
        ("Two things:\n- oat milk\n\n- beans\n\nThat's all.", ["Two things:\n- oat milk\n\n- beans", "That's all."]),
        ("1. Grind\n\n   Fine.\n\n2. Pour", ["1. Grind\n\n   Fine.\n\n2. Pour"]),
        ("| a | b |\n|---|---|\n| 1 | 2 |\n\nDone", ["| a | b |\n|---|---|\n| 1 | 2 |", "Done"]),
        ("Run:\n```sh\nmake\n\nmake test\n```\nThen rest.", ["Run:", "```sh\nmake\n\nmake test\n```", "Then rest."]),
        ("Here:\n```sh\nmake\n\nma", ["Here:", "```sh\nmake\n\nma"]),
        ("Pick one:\n\n```fleetd-block\n{\"kind\":\"ask\"", ["Pick one:"]),
        ("Pick one:\n\n```fleetd-block\n{}\n```\n\nNo hurry.", ["Pick one:", "", "No hurry."]),
    ] as [(String, [String])])
    func splitsAsTheWorkspaceDoes(_ text: String, _ bubbles: [String]) {
        #expect(Streamed.bubbles(of: text) == bubbles)
    }

    @Test func theLastOfTooManyHoldsTheRest() {
        let bubbles = Streamed.bubbles(of: (1...30).map { "Part \($0)" }.joined(separator: "\n\n"))
        #expect(bubbles.count == 24)
        #expect(bubbles.last?.hasPrefix("Part 24") == true && bubbles.last?.hasSuffix("Part 30") == true)
    }

    /// Words only ever go on at the end: a bubble once closed is never changed by what comes after it.
    @Test func aClosedBubbleStaysAsItIs() {
        let text = "First, the plan.\n\n- one\n- two\n\nThen `this`:\n\n```sh\nmake\n```\n\nAnd done."
        var before: [String] = []
        for end in text.indices {
            let now = Streamed.bubbles(of: String(text[...end]))
            #expect(now.count >= before.count)
            #expect(Array(now.prefix(max(0, before.count - 1))) == Array(before.dropLast()))
            before = now
        }
    }
}
