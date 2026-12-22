import Foundation
import Testing
@testable import FleetdKit

@Suite struct MarkupTests {
    /// Blocks in a compact form: what they are, and their words.
    private func shape(_ blocks: [Markup.Block]) -> [String] {
        blocks.map { block in
            switch block {
            case .paragraph(let words): "p \(String(words.characters))"
            case .heading(let level, let words): "h\(level) \(String(words.characters))"
            case .code(let language, let code): "code \(language ?? "-") \(code)"
            case .quote(let inner): "quote [\(shape(inner).joined(separator: "; "))]"
            case .list(let items): "list [" + items.map { item in
                let mark = switch item.mark {
                case .bullet: "-"
                case .number(let n): "\(n)."
                case .task(let done): done ? "[x]" : "[ ]"
                }
                return "\(mark) \(shape(item.blocks).joined(separator: "; "))"
            }.joined(separator: " | ") + "]"
            case .table(let header, let rows): "table " + ([header] + rows).map { $0.map { String($0.characters) }.joined(separator: ",") }.joined(separator: " / ")
            case .rule: "rule"
            }
        }
    }

    private func shape(_ source: String, streaming: Bool = false) -> [String] { shape(Markup(source, streaming: streaming).blocks) }

    private func links(_ source: String) -> [String] {
        guard case .paragraph(let words)? = Markup(source).blocks.first else { return [] }
        return words.runs.compactMap { $0.link?.absoluteString }
    }

    // MARK: Whole messages

    @Test func readsEveryBlock() {
        #expect(shape("# Plan\n\nTwo *small* steps:\n\n1. Count\n2. Order\n\n> Careful\n\n```swift\nlet a = 1\n\nlet b = 2\n```\n\n---\n\nDone.") == [
            "h1 Plan", "p Two small steps:", "list [1. p Count | 2. p Order]", "quote [p Careful]", "code swift let a = 1\n\nlet b = 2", "rule", "p Done.",
        ])
    }

    @Test func keepsLineBreaksAsWritten() {
        #expect(shape("First line\nsecond line") == ["p First line\nsecond line"])
    }

    @Test func readsNestedListsAndTasks() {
        #expect(shape("- Fruit\n  - Apples\n  - Pears\n- Nuts") == ["list [- p Fruit; list [- p Apples | - p Pears] | - p Nuts]"])
        #expect(shape("- [x] Shipped\n- [ ] Announce **it**") == ["list [[x] p Shipped | [ ] p Announce it]"])
        #expect(shape("3. Three\n4. Four") == ["list [3. p Three | 4. p Four]"])
        // A blank line between items is still one list, counting on.
        #expect(shape("1. One\n\n2. Two\n\n   More on two\n\nAfter") == ["list [1. p One | 2. p Two; p More on two]", "p After"])
        #expect(shape("- Run it\n\n  ```sh\n  make\n  ```\n- Done") == ["list [- p Run it; code sh make | - p Done]"])
    }

    @Test func readsTablesWithEmptyAndMissingCells() {
        #expect(shape("| Shelf | Stock |\n|:--|--:|\n| A | 4 |\n| B | |\n| C |") == ["table Shelf,Stock / A,4 / B, / C,"])
    }

    @Test func aLineOfDashesUnderWordsIsARuleNotAHeading() {
        #expect(shape("Totals\n---\nNext") == ["p Totals", "rule", "p Next"])
    }

    @Test func keepsStylesTheChatDraws() throws {
        guard case .paragraph(let words)? = Markup("a **b** `c` ~~d~~ *e*").blocks.first else { Issue.record("no paragraph"); return }
        let styles = words.runs.compactMap { run in run.inlinePresentationIntent.map { (String(words[run.range].characters), $0) } }
        #expect(styles.map(\.0) == ["b", "c", "d", "e"])
        #expect(styles.map(\.1) == [.stronglyEmphasized, .code, .strikethrough, .emphasized])
    }

    @Test func linksOnlyWhatOpens() {
        #expect(links("See [docs](https://example.com/a) and https://example.com/b.") == ["https://example.com/a", "https://example.com/b"])
        #expect(links("(https://example.com/wiki/Shelf_(rack))") == ["https://example.com/wiki/Shelf_(rack)"])
        #expect(links("[mail](mailto:shop@example.com)") == ["mailto:shop@example.com"])
        #expect(links("[a](javascript:alert) [b](file:///etc/hosts) [c](fleetd://pair) [Kim](person:p_2)").isEmpty)
        #expect(shape("Ask [Kim](person:p_2)") == ["p Ask Kim"])
        #expect(links("`https://example.com`").isEmpty)
    }

    @Test func listsTheReportsItLinksOnce() {
        let markup = Markup("Read [Weekly stock](artifact:weekly-stock@3), then artifact:returns-audit.\n\n- [Weekly stock](artifact:weekly-stock@3)\n- [Bad](artifact:Not_A_Name!)")
        #expect(markup.reports == [ReportRef(name: "weekly-stock", version: 3, title: "Weekly stock"), ReportRef(name: "returns-audit", title: "artifact:returns-audit")])
        #expect(markup.reports.map(\.heading) == ["Weekly stock", "Returns audit"])
        #expect(ReportRef(link: "artifact:north-shop/weekly-stock")?.bot == "north-shop")
    }

    @Test func copiesAsPlainWords() {
        #expect(Markup("**Done**: see `x`\n\n- [ ] One\n- Two").plain == "Done: see x\nTo do: One\n- Two")
    }

    @Test func oddTextIsStillWords() {
        #expect(shape("") == [])
        #expect(shape("   \n\n ") == [])
        #expect(shape("2 * 3 * 4 and snake_case_name") == ["p 2 * 3 * 4 and snake_case_name"])
        #expect(shape("a\r\nb") == ["p a\nb"])
        #expect(shape("```\nnever closed\n\nstill code") == ["code - never closed\n\nstill code"])
        #expect(shape("| not a table") == ["p | not a table"])
    }

    // MARK: While it streams

    @Test func holdsBackWhatIsNotDecidedYet() {
        // Would be a heading underline, a bullet, a fence, a table.
        #expect(shape("Here:\n-", streaming: true) == ["p Here:"])
        #expect(shape("Here:\n--", streaming: true) == ["p Here:"])
        #expect(shape("Here:\n``", streaming: true) == ["p Here:"])
        #expect(shape("Here:\n\n```sw", streaming: true) == ["p Here:"])
        #expect(shape("Here:\n\n#", streaming: true) == ["p Here:"])
        #expect(shape("Here:\n\n| Shelf | St", streaming: true) == ["p Here:"])
        #expect(shape("Here:\n\n| Shelf | Stock |\n|--", streaming: true) == ["p Here:"])
    }

    @Test func aTableGrowsByWholeRows() {
        let head = "| Shelf | Stock |\n|---|---|\n"
        #expect(shape(head, streaming: true) == ["table Shelf,Stock"])
        #expect(shape(head + "| A | 1", streaming: true) == ["table Shelf,Stock"])
        #expect(shape(head + "| A | 12 |\n", streaming: true) == ["table Shelf,Stock / A,12"])
        #expect(shape(head + "| A | 12 |\n| B", streaming: true) == ["table Shelf,Stock / A,12"])
    }

    @Test func aFenceIsCodeFromItsFirstLine() {
        #expect(shape("```swift\nlet a", streaming: true) == ["code swift let a"])
        #expect(shape("```swift\nlet a = 1\n``", streaming: true) == ["code swift let a = 1"])
        #expect(shape("```swift\nlet a = 1\n```", streaming: true) == ["code swift let a = 1"])
    }

    @Test func closesOpenStylesAsTheyArrive() {
        #expect(Markup.closed("This is **bo") == "This is **bo**")
        #expect(Markup.closed("This is **") == "This is ")
        #expect(Markup.closed("This is **bold*") == "This is **bold**")
        #expect(Markup.closed("Run `npm i") == "Run `npm i`")
        #expect(Markup.closed("See [the docs](https://exa") == "See the docs")
        #expect(Markup.closed("See [the do") == "See the do")
        #expect(Markup.closed("See [the docs](https://example.com)") == "See [the docs](https://example.com)")
        #expect(Markup.closed("snake_case and 2 * 3") == "snake_case and 2 * 3")
        #expect(Markup.closed("**a** and *b") == "**a** and *b*")
    }

    /// Letter by letter, no mark ever shows as text and no finished block changes what it is.
    @Test func neverChangesItsMindAsItGrows() {
        let whole = "# Restock\n\nTwo **shelves** need `sku-42` and [the list](https://example.com/list) today:\n\n- North **aisle**\n  - Top shelf\n- [ ] South\n\n| Shelf | Stock |\n|---|---:|\n| North | 4 |\n| South | 11 |\n\n```sh\nmake order\n```\n\n1. Count\n2. Order\n\nThat's *all*."
        var before: [String] = []
        for end in 1...whole.count {
            let now = shape(String(whole.prefix(end)), streaming: true)
            for line in now {
                #expect(!line.contains("**") && !line.contains("`") && !line.contains("](") && !line.contains("|---"), "after \(end) letters: \(line)")
            }
            #expect(now.count >= before.count, "a block vanished after \(end) letters: \(before) to \(now)")
            for (was, new) in zip(before, now) {
                #expect(was.prefix { $0 != " " } == new.prefix { $0 != " " }, "a block changed kind after \(end) letters")
            }
            before = now
        }
        #expect(before == shape(whole))
    }

    private func bubbles(_ text: String, state: String) -> [[String]] {
        let message = ChatMessage(messageId: "m1", projectRef: ProjectRef(machineId: "studio", projectId: "atlas"), seq: 1, author: "lead", state: state, text: text, createdAt: "2026-12-01T09:00:00Z")
        return message.bubbles.compactMap { bubble in
            guard case .words(let words, _) = bubble else { return nil }
            let unfinished = message.unfinished(words)
            return shape(unfinished ?? words, streaming: unfinished != nil)
        }
    }

    /// A reply being written is several bubbles: all but the last are whole, a table's last row included.
    @Test func onlyTheLastBubbleOfAReplyIsUnfinished() {
        let table = "| Shelf | Stock |\n|---|---:|\n| North | 4 |\n| South | 11 |"
        let whole = "Two **shelves**:\n\n\(table)\n\n## Next\n\n1. Count\n2. Order\n\n```sh\nmake\n```\n\nThat's *all*."
        let last = [["p Two shelves:"], shape(table), ["h2 Next"], ["list [1. p Count | 2. p Order]"], ["code sh make"], ["p That's all."]]
        #expect(bubbles(whole, state: "streaming") == last)
        for end in 1...whole.count {
            let now = bubbles(String(whole.prefix(end)), state: "streaming")
            #expect(Array(now.dropLast()) == Array(last.prefix(max(0, now.count - 1))), "after \(end) letters")
        }
        #expect(bubbles("Here:\n\n| Shelf | Stock |\n", state: "streaming").last == [])
        #expect(bubbles(table + "\n", state: "streaming") == [shape(table)])
        #expect(bubbles(table, state: "streaming") == [["table Shelf,Stock / North,4"]])
        #expect(bubbles(table, state: "final") == [shape(table)])
    }

    @Test func parsesOnlyTheLastPieceAgain() {
        let first = "One.\n\n- a\n- b\n\n"
        #expect(Markup.pieces(of: first + "Tw", streaming: true) == ["One.", "- a\n- b", "Tw"])
        #expect(Markup.pieces(of: first + "Two more", streaming: true).dropLast() == ["One.", "- a\n- b"])
    }
}
