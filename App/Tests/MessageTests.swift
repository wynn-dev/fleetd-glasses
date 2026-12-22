import FleetdKit
import SwiftUI
import Testing
@testable import FleetdGlasses

/// What a message's bubbles are made of: which parts get cards, what a table and a chart do with their room, and that
/// every card draws at a height it keeps.
@MainActor @Suite struct MessageTests {
    private func sections(_ source: String, streaming: Bool = false) -> [MarkupBubble.Section] {
        MarkupBubble.sections(Markup(source, streaming: streaming).blocks, streaming: streaming)
    }

    @Test func wideBlocksStandApartFromProse() {
        let all = sections("# Hi\n\nWords\n\n```swift\nlet a = 1\n```\n\nMore\n\n- one\n\n| A | B |\n|---|---|\n| 1 | 2 |")
        #expect(all.count == 4)
        guard case .prose(let first) = all[0], case .code(let language, let code) = all[1], case .prose(let second) = all[2], case .table(let header, let rows) = all[3] else { Issue.record("\(all)"); return }
        #expect(first.count == 2 && second.count == 2 && language == "swift" && code == "let a = 1" && header.count == 2 && rows.count == 1)
    }

    @Test func aRuleAloneIsOnlyRoom() {
        #expect(sections("---") == [])
        #expect(sections("```\na\n```\n\n---\n\n```\nb\n```").count == 2)
    }

    @Test func aCardStillBeingWrittenIsNeverItsData() {
        let half = "Here:\n\n```fleetd-block\n{\"kind\":\"checklist\",\"items\":[{\"te"
        #expect(sections(half, streaming: true).last == .arriving)
        #expect(sections("```fleetd-block\n{\"kind\":\"checklist\",\"items\":[{\"text\":\"Cups\",\"done\":true}]}\n```") == [.card(.checklist(Checklist(items: [.init(text: "Cups", done: true)])))])
        #expect(sections("```fleetd-block\nnot json\n```") == [.card(.other(kind: "", words: []))])
    }

    /// Nothing already drawn goes away or changes kind while the rest of a reply arrives.
    @Test func aStreamingReplyOnlyGrows() {
        let whole = "Done. **Two** things:\n\n1. One `code`\n2. Two\n\n| Drink | Cups |\n|---|---:|\n| Flat white | 212 |\n\n```swift\nlet a = 1\n```\n\nBye."
        var before: [String] = []
        for end in whole.indices {
            let kinds = sections(String(whole[..<end]), streaming: true).map { section -> String in
                switch section { case .prose: "prose"; case .code: "code"; case .table: "table"; case .card: "card"; case .arriving: "arriving" }
            }
            #expect(kinds.starts(with: before), "at \(whole[..<end].suffix(12))")
            before = kinds
        }
        #expect(before == ["prose", "table", "code", "prose"])
    }

    // MARK: Tables

    @Test func columnsThatFitShareTheRoomLeft() {
        #expect(TableLayout.widths([60, 80, 40], room: 300, widest: 200) == [100, 120, 80])
    }

    @Test func theWidestColumnGivesWayFirst() {
        let widths = TableLayout.widths([60, 400, 40], room: 300, widest: 240)
        #expect(widths[0] == 60 && widths[2] == 40 && widths[1] <= 200 && widths[1] > 190)
    }

    @Test func columnsTooManyToReadScrollInstead() {
        #expect(TableLayout.widths([120, 120, 120, 120], room: 300, widest: 200) == [120, 120, 120, 120])
    }

    @Test(arguments: [(["1,204", "-3.5%", "$12", ""], true), (["4 ms", "12 kg"], true), (["12", "about 3"], false), (["-", ""], false), (["Dec 1"], false)])
    func numbersLineUpOnTheirRight(cells: [String], numeric: Bool) {
        #expect(TableGrid.isNumeric(cells.map { AttributedString($0) }) == numeric)
    }

    // MARK: Charts

    private func bars(_ x: [String], _ values: [Double?]? = nil, sideways: Bool = false) -> FleetdKit.Chart {
        FleetdKit.Chart(form: .bar, x: x, series: [.init(name: "A", values: values ?? x.map { _ in 1 })], sideways: sideways)
    }

    @Test func longNamesRunDownThePageAndDatesDoNot() {
        #expect(bars(["Longer opening hours", "Oat milk by default", "More seats outside", "Loyalty card"]).runsDown())
        #expect(bars(["Longer opening hours", "Oat milk by default", "More seats outside"]).runsDown())
        #expect(!bars(["Mon", "Tue", "Wed"]).runsDown())
        #expect(!bars(["Monday", "Tuesday", "Wednesday", "Thursday", "Friday"]).runsDown())
        #expect(!bars(["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]).runsDown())
        #expect(!bars((1...31).map { "December \($0)" }).runsDown())
        #expect(bars(["Mon", "Tue"], sideways: true).runsDown())
        #expect(!bars(["Mon", "Tue"], [1, -2], sideways: true).runsDown())
    }

    @Test func anAxisLabelsOnlyWhatItHasRoomFor() {
        #expect(bars(["A", "B", "C"]).ticks() == [0, 1, 2])
        #expect(bars(["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]).ticks().count == 7)
        // Large text has room for fewer.
        #expect(bars((1...14).map { "Dec \($0)" }).ticks(at: 1.8).count == 2)
        #expect(bars((1...400).map(String.init)).ticks().count <= 5)
        #expect(bars((1...30).map { "December \($0)" }).ticks().count <= 3)
    }

    @Test func aValueReadsWithItsUnit() {
        func reading(_ unit: String?, _ value: Double?) -> String { FleetdKit.Chart(form: .line, x: ["a"], series: [], unit: unit).reading(value) }
        #expect(reading("$", -12) == "-$12" && reading("%", 4.5) == "4.5%" && reading("cups", 1200) == "1,200 cups" && reading(nil, nil) == "none")
    }

    // MARK: Pictures

    @Test func aPictureKeepsItsShapeInsideTheMostItGets() {
        #expect(Pictures.box(Picture(attachmentId: "a", width: 1200, height: 900)) == CGSize(width: 260, height: 195))
        #expect(Pictures.box(Picture(attachmentId: "a", width: 900, height: 1200)) == CGSize(width: 255, height: 340))
        #expect(Pictures.box(Picture(attachmentId: "a")) == CGSize(width: 240, height: 180))
        let sliver = Pictures.box(Picture(attachmentId: "a", width: 6000, height: 100))
        #expect(sliver.width == 260 && sliver.height >= 100)
    }

    /// Two workspaces give the same id to different pictures.
    @Test func aPictureIsItsOwnWorkspacesOnly() async {
        func workspace(_ hub: String, _ color: UIColor) -> Workspace {
            let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { color.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 4, height: 4)) }
            let data = image.pngData()!.base64EncodedString()
            return Workspace(paired: PairedWorkspace(hub: hub, key: "key", hubName: "Studio"), hub: FakeHub { tool, _ in tool == "attachment_get" ? ["dataB64": data, "mime": "image/png", "bytes": 1, "name": "a.png"] : nil })
        }
        let picture = Picture(attachmentId: UUID().uuidString), project = ProjectRef(machineId: "m", projectId: "p")
        let first = workspace("http://one.test", .red), second = workspace("http://two.test", .blue)
        let held = await Pictures.load(picture, in: first, project: project)
        #expect(held != nil && Pictures.held(picture, in: first) === held)
        #expect(Pictures.held(picture, in: second) == nil)
        Pictures.forget()
        #expect(Pictures.held(picture, in: first) !== held)
    }

    /// Offline it says so, and it loads once asked again.
    @Test func aPictureThatCantLoadCanBeAskedForAgain() async {
        let offline = FakeHub(), files = PictureFiles(), picture = Picture(attachmentId: UUID().uuidString), project = ProjectRef(machineId: "m", projectId: "p")
        let paired = PairedWorkspace(hub: "http://studio.test", key: "key", hubName: "Studio")
        await files.load(picture, in: Workspace(paired: paired, hub: offline), project: project)
        #expect(files.failed == [picture.id] && files.ready.isEmpty)
        let back = FakeHub { _, _ in ["name": "a.png", "mime": "image/png", "bytes": 1, "offset": 0, "dataB64": "AQ=="] }
        await files.load(picture, in: Workspace(paired: paired, hub: back), project: project)
        #expect(files.failed.isEmpty && files.ready[picture.id] != nil)
    }

    // MARK: The person's own words

    @Test func whatAPersonWritesIsDrawnAsWritten() {
        guard case .heading(1, _)? = WordsBubble.blocks("# Beans\n\n| A | B |\n|---|---|\n| 1 | 2 |").first else { Issue.record("no heading"); return }
        #expect(WordsBubble.blocks("# Beans\n\n| A | B |\n|---|---|\n| 1 | 2 |").count == 2)
        // Never a card, and never nothing.
        #expect(WordsBubble.blocks("```fleetd-block\n{}\n```") == [.code(language: "fleetd-block", "{}")])
        #expect(WordsBubble.blocks("---") == [.paragraph(AttributedString("---"))])
        #expect(WordsBubble.blocks("One\nTwo").count == 1)
    }

    // MARK: Changes

    @Test func aCutLineSaysSo() {
        #expect(DiffStretch.words(DiffLine(kind: .add, text: "let a", cut: true)) == "let a … more on GitHub")
        #expect(DiffStretch.words(DiffLine(kind: .add, text: "let a")) == "let a")
    }

    // MARK: Every kind

    nonisolated private static let blocks: [(String, String)] = [
        ("chart", #"{"v":1,"kind":"chart","chart":"line","x":["a","b"],"series":[{"name":"A","values":[1,null]}]}"#),
        ("bars", #"{"v":1,"kind":"chart","chart":"bar","x":["a"],"series":[{"name":"A","values":[0]}]}"#),
        ("table", #"{"v":1,"kind":"table","columns":["A","B"],"rows":[["1"],["2","3","4"]]}"#),
        ("checklist", #"{"v":1,"kind":"checklist","items":[{"text":"One","done":true}]}"#),
        ("pull request", #"{"v":1,"kind":"pr","repo":"a/b","number":4}"#),
        ("titled pull request", #"{"v":1,"kind":"pr","repo":"a/b","number":4,"title":"Page the coupons"}"#),
        ("diff", #"{"v":1,"kind":"diff","files":[{"path":"a.swift","hunks":["@@ -1 +1 @@\n-a\n+b"]}]}"#),
        ("diff of a pull request", #"{"v":1,"kind":"diff","pr":{"repo":"a/b","number":4}}"#),
        ("agent", #"{"v":1,"kind":"agent","taskId":"x"}"#),
        ("file", #"{"v":1,"kind":"file","attachmentId":"x","name":"a.pdf"}"#),
        ("clip", #"{"v":1,"kind":"clip","attachmentId":"x"}"#),
        ("preview", #"{"v":1,"kind":"preview","name":"menu"}"#),
        ("a newer kind", #"{"v":1,"kind":"poll","question":"Which?","options":["A","B"]}"#),
        ("a broken chart", #"{"v":1,"kind":"chart","x":"no"}"#),
        ("nothing", "{}"),
    ]

    /// Each draws at some height, and at the same one before and after what it loads arrives.
    @Test(arguments: blocks) func everyCardDrawsAndKeepsItsHeight(name: String, json: String) async throws {
        guard case .card(let card)? = ChatBlock(json: json) else { Issue.record("\(name) isn't a card"); return }
        let hub = FakeHub { tool, _ in
            switch tool {
            case "pr_get": ["pr": ["title": "A title far longer than one line of a card on a phone could ever hold", "state": "open", "checks": ["state": "failing"]]]
            case "task_get": ["task": ["title": "A title far longer than one line of a card on a phone could ever hold", "state": "running"]]
            default: nil
            }
        }
        let workspace = Workspace(paired: PairedWorkspace(hub: "http://studio.test", key: "key", hubName: "Studio"), hub: hub)
        let project = ProjectRef(machineId: "m", projectId: "p")
        func height() -> CGFloat {
            UIHostingController(rootView: CardView(card: card, workspace: workspace, project: project).frame(width: 374)).sizeThatFits(in: CGSize(width: 374, height: CGFloat.greatestFiniteMagnitude)).height
        }
        let before = height()
        #expect(before > 30, "\(name)")
        _ = await workspace.cards.read(PullRequestRef(repo: "a/b", number: 4))
        _ = await workspace.cards.read(agent: "x")
        #expect(height() == before, "\(name)")
    }
}
