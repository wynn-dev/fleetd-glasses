import Foundation
import Testing
@testable import FleetdKit

@Suite struct CardTests {
    private func block(_ json: String) throws -> ChatBlock { try JSONDecoder().decode(ChatBlock.self, from: Data(json.utf8)) }

    @Test func readsEveryKind() throws {
        #expect(try block(#"{"v":1,"kind":"chart","chart":"bar","title":"Orders","unit":"orders","x":["Mon","Tue"],"series":[{"name":"Shop","values":[3,4.5]}]}"#)
            == .card(.chart(Chart(form: .bar, title: "Orders", x: ["Mon", "Tue"], series: [.init(name: "Shop", values: [3, 4.5])], unit: "orders"))))
        #expect(try block(#"{"v":1,"kind":"table","columns":["Shelf","Stock"],"rows":[["A","4"],["B"],["C",7,"extra"]]}"#)
            == .card(.table(TableCard(columns: ["Shelf", "Stock"], rows: [["A", "4"], ["B", ""], ["C", "7"]]))))
        #expect(try block(#"{"v":1,"kind":"checklist","title":"Launch","items":[{"text":"Count","done":true},{"text":"Order","done":false}]}"#)
            == .card(.checklist(Checklist(title: "Launch", items: [.init(text: "Count", done: true), .init(text: "Order", done: false)]))))
        #expect(try block(#"{"v":1,"kind":"pr","repo":"example/shop","number":12,"title":"Page the coupons"}"#)
            == .card(.pullRequest(PullRequestRef(repo: "example/shop", number: 12, title: "Page the coupons"))))
        #expect(try block(#"{"v":1,"kind":"diff","pr":{"repo":"example/shop","number":12}}"#)
            == .card(.diff(DiffCard(source: .pullRequest(PullRequestRef(repo: "example/shop", number: 12))))))
        #expect(try block(#"{"v":1,"kind":"agent","taskId":"T4"}"#) == .card(.agent(taskId: "T4")))
        #expect(try block(#"{"v":1,"kind":"agent","threadRef":{"machineId":"m","threadId":"t"}}"#) == .card(.agent(taskId: nil)))
        #expect(try block(#"{"v":1,"kind":"image","attachmentId":"F1","width":800,"height":600,"caption":"The shelf"}"#)
            == .image(Picture(attachmentId: "F1", width: 800, height: 600, caption: "The shelf")))
        #expect(try block(#"{"v":1,"kind":"clip","attachmentId":"F2","mime":"image/gif"}"#) == .card(.clip(Picture(attachmentId: "F2", mime: "image/gif"))))
        #expect(try block(#"{"v":1,"kind":"file","attachmentId":"F3","name":"stock.pdf","mime":"application/pdf","bytes":1200}"#)
            == .card(.file(Picture(attachmentId: "F3", name: "stock.pdf", mime: "application/pdf", bytes: 1200))))
        #expect(try block(#"{"v":1,"kind":"preview","name":"shop","label":"The new shop"}"#) == .card(.preview(PreviewRef(name: "shop", label: "The new shop"))))
        #expect(try block(#"{"v":1,"kind":"ask","question":"Ship it?"}"#) == .ask(question: "Ship it?", options: ["Approve", "Deny"]))
    }

    @Test func numbersADiffsLines() throws {
        guard case .card(.diff(let diff)) = try block(#"{"v":1,"kind":"diff","files":[{"path":"src/shelf.ts","hunks":["@@ -10,3 +10,4 @@ function count()\n a\n-b\n+c\n+d\n e\n\\ No newline at end of file"]}]}"#),
              case .files(let files) = diff.source, let file = files.first else { Issue.record("no diff"); return }
        #expect(file.lines == [
            DiffLine(kind: .hunk, text: "function count()", old: 10, new: 10), DiffLine(kind: .context, text: "a", old: 10, new: 10),
            DiffLine(kind: .del, text: "b", old: 11), DiffLine(kind: .add, text: "c", new: 11), DiffLine(kind: .add, text: "d", new: 12),
            DiffLine(kind: .context, text: "e", old: 12, new: 13),
        ])
        #expect((file.added, file.removed, file.name) == (2, 1, "shelf.ts"))
    }

    @Test(arguments: [
        (#"{"v":1,"kind":"poll","title":"Lunch","choices":["Soup","Salad"],"pollId":"P9"}"#, "poll", ["Lunch", "Soup", "Salad"]),
        // A newer version of a kind it knows.
        (#"{"v":2,"kind":"table","title":"Stock","columns":["Shelf"],"rows":[["A"]]}"#, "table", ["Stock", "Shelf", "A"]),
        (#"{"v":1,"kind":"chart","chart":"pie","title":"Orders","x":["Mon"],"series":[{"name":"Shop","values":[3]}]}"#, "chart", ["Orders", "Mon: 3"]),
        (#"{"v":1,"kind":"chart","chart":"bar","x":["Mon"],"series":[{"name":"Shop","values":["three"]}]}"#, "chart", ["Mon: three"]),
        (#"{"v":1,"kind":"checklist","items":["Count",{"text":"Order"}]}"#, "checklist", ["Count", "Order"]),
        (#"{"v":1,"kind":"pr","repo":"not a repo","number":1,"title":"Fix"}"#, "pr", ["Fix", "1", "not a repo"]),
        (#"{"v":1,"kind":"ask","question":"Which?","options":[1,2]}"#, "ask", ["Which?", "1", "2"]),
        (#"{"v":1,"kind":"image"}"#, "image", []),
        (#"{"v":1,"kind":"agent","taskId":7}"#, "agent", []),
        (#"{}"#, "", []),
        (#""words""#, "", []),
        (#"[1]"#, "", []),
    ] as [(String, String, [String])]) func aCardItCantDrawKeepsItsWords(json: String, kind: String, words: [String]) throws {
        #expect(try block(json) == .card(.other(kind: kind, words: words)))
    }

    @Test func aBrokenCardNeverFailsItsMessage() throws {
        let json = #"{"messageId":"m1","projectRef":{"machineId":"m","projectId":"p"},"seq":1,"author":"lead","state":"final","text":"Look","createdAt":"2026-10-28T10:00:00Z","artifact":{"odd":1},"parts":[{"start":0,"end":4},{"start":4,"end":4,"block":{"kind":"image","attachmentId":3}},{"start":4,"end":4,"block":{"v":1,"kind":"image","attachmentId":"F1"}},{"start":4,"end":4,"block":{"v":1,"kind":"image","attachmentId":"F2"}},{"start":4,"end":4,"block":{"v":1,"kind":"file","attachmentId":"F3"}}],"attachments":[{"attachmentId":"F3","name":"a.csv","mime":"text/csv","bytes":3},{"attachmentId":"F4","name":"b.csv","mime":"text/csv","bytes":3}]}"#
        let message = try JSONDecoder().decode(ChatMessage.self, from: Data(json.utf8))
        #expect(message.artifact?.ref == nil)
        // Pictures in a row are one bubble, a reply to it names the first, and a file on a card isn't listed again.
        #expect(message.bubbles == [
            .words("Look", part: 0), .card(.other(kind: "image", words: []), part: 1),
            .image([Picture(attachmentId: "F1"), Picture(attachmentId: "F2")], part: 2),
            .card(.file(Picture(attachmentId: "F3")), part: 4), .file(AttachmentRef(attachmentId: "F4", name: "b.csv", mime: "text/csv", bytes: 3)),
        ])
        #expect(message.bubbles.map(\.part) == [0, 1, 2, 4, nil])
    }

    @Test func largeNumbersKeepEveryDigit() {
        let chart = Chart(form: .bar, x: ["Mon", "Tue"], series: [.init(name: "Shop", values: [1_234_567, 1_234_568])])
        #expect(chart.table.rows == [["Mon", "1,234,567"], ["Tue", "1,234,568"]])
        #expect([1_234_567_890_123_456, 1_234_567_890_123_457].map(Chart.number) == ["1,234,567,890,123,456", "1,234,567,890,123,457"])
        #expect([0.1, 0.1234567890123456, 0.1234567890123457].map(Chart.number) == ["0.1", "0.1234567890123456", "0.1234567890123457"])
        #expect([4.5, 1.8, -98_765_432.25, 1e15, 0].map(Chart.number) == ["4.5", "1.8", "-98,765,432.25", "1,000,000,000,000,000", "0"])
    }

    @Test func aPullRequestGoesByItsTitleNow() {
        let ref = PullRequestRef(repo: "example/shop", number: 12, title: "Page the coupons")
        #expect(ref.title(now: PullRequest(title: "Page every coupon", state: .open)) == "Page every coupon")
        #expect(ref.title(now: nil) == "Page the coupons")
        #expect(ref.title(now: PullRequest(title: "PR #12", state: nil)) == "Page the coupons")
        #expect(PullRequestRef(repo: "example/shop", number: 12).title(now: nil) == "Pull request 12")
    }

    @Test func aDiffLineSaysWhenItWasCut() throws {
        let lines = try JSONDecoder().decode([DiffLine].self, from: Data(#"[{"kind":"add","text":"let a","new":1,"cut":true},{"kind":"add","text":"let b","new":2}]"#.utf8))
        #expect(lines.map(\.cut) == [true, false])
    }

    @Test func onlyAnAgentThatIsOverStopsChanging() {
        #expect([.queued, .running, .idle, .done, .failed, .cancelled].filter(\.isOver) == [AgentWork.State.done, .failed, .cancelled])
    }

    @Test func aChartHasATable() {
        let chart = Chart(form: .line, title: "Orders", x: ["Mon", "Tue"], series: [.init(name: "North", values: [1200, nil]), .init(name: "South", values: [3, 0.5])])
        #expect(chart.table == TableCard(title: "Orders", columns: ["", "North", "South"], rows: [["Mon", "1,200", "3"], ["Tue", "", "0.5"]]))
    }
}

/// Answers calls from a script, and counts them.
private actor ScriptedHub: HubCalling {
    private(set) var calls: [(tool: String, input: JSONValue)] = []
    let answer: @Sendable (String, JSONValue) -> Any?

    init(_ answer: @escaping @Sendable (String, JSONValue) -> Any?) { self.answer = answer }

    func call(_ tool: String, _ input: JSONValue, timeout: Duration) async -> Result<JSONValue, HubError> {
        calls.append((tool, input))
        guard let out = answer(tool, input), let data = try? JSONSerialization.data(withJSONObject: out), let value = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            return .failure(HubError(code: "not_found", message: "No such thing."))
        }
        return .success(value)
    }

    func watchChat(_ project: ProjectRef?) async {}
    func resync() async {}
}

@MainActor @Suite struct CardReadsTests {
    private let project = ProjectRef(machineId: "m", projectId: "p")

    private func folder() -> URL { .temporaryDirectory.appending(path: "CardReads-\(UUID().uuidString)") }

    @Test func keepsAPullRequestHalfAMinute() async throws {
        let hub = ScriptedHub { _, _ in ["pr": ["title": "Page the coupons", "state": "open", "url": "https://github.com/example/shop/pull/12", "checks": ["state": "passing"], "author": [String: Any]()], "additions": 40, "deletions": 6, "changedFiles": 3] }
        var now = Date(timeIntervalSince1970: 0)
        let reads = CardReads(hub: hub, root: folder(), folder: "a", now: { now })
        let ref = PullRequestRef(repo: "example/shop", number: 12, title: "From the card")
        #expect(reads.known(ref) == nil)
        let read = await reads.read(ref)
        #expect(read == PullRequest(title: "Page the coupons", state: .open, url: ref.url, checks: .passing, additions: 40, deletions: 6, changedFiles: 3))
        _ = await reads.read(PullRequestRef(repo: "example/shop", number: 12))
        #expect(await hub.calls.count == 1)
        now += 31
        #expect(reads.known(ref) == read)
        _ = await reads.read(ref)
        #expect(await hub.calls.count == 2)
    }

    @Test func aStateItDoesntKnowIsNone() async {
        let hub = ScriptedHub { tool, _ in tool == "task_get" ? ["task": ["title": "Count shelves", "state": "dreaming"]] : nil }
        let reads = CardReads(hub: hub, root: folder(), folder: "a")
        let work = await reads.read(agent: "T4")
        #expect(work?.title == "Count shelves")
        #expect(work?.state == nil)
        #expect(await reads.read(PullRequestRef(repo: "example/shop", number: 1)) == nil)
    }

    @Test func readsAFileInPiecesOnce() async throws {
        let whole = Data((0..<(attachmentPartBytes + 10)).map { UInt8($0 % 251) })
        let hub = ScriptedHub { _, input in
            guard case .number(let offset)? = input["offset"], case .number(let length)? = input["length"] else { return nil }
            let piece = whole[Int(offset)..<min(whole.count, Int(offset + length))]
            return ["name": "../a/b.csv", "mime": "text/csv", "bytes": whole.count, "offset": Int(offset), "dataB64": piece.base64EncodedString()]
        }
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let reads = CardReads(hub: hub, root: folder, folder: "a")
        let url = try await reads.file(Picture(attachmentId: "F1", name: "b.csv"), in: project)
        #expect(try Data(contentsOf: url) == whole)
        #expect(url.path.hasPrefix(folder.path) && url.lastPathComponent == "..-a-b.csv")
        #expect(try await reads.file(Picture(attachmentId: "F1"), in: project).lastPathComponent == url.lastPathComponent)
        #expect(await hub.calls.count == 2)
    }

    /// Two workspaces give the same id to different files, and unpairing leaves none behind.
    @Test func aFileIsItsOwnWorkspacesOnly() async throws {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        func workspace(_ key: String, _ words: String) -> Workspace {
            let hub = ScriptedHub { _, _ in ["name": "stock.csv", "bytes": words.utf8.count, "offset": 0, "dataB64": Data(words.utf8).base64EncodedString()] }
            return Workspace(paired: PairedWorkspace(hub: "http://studio.test", key: key, hubName: "Studio"), hub: hub, files: root)
        }
        let file = Picture(attachmentId: "F1", name: "stock.csv")
        let first = workspace("one", "Oat milk"), second = workspace("two", "Beans")
        let kept = try await first.cards.file(file, in: project)
        #expect(try String(contentsOf: await second.cards.file(file, in: project), encoding: .utf8) == "Beans")
        #expect(try String(contentsOf: kept, encoding: .utf8) == "Oat milk")
        first.disconnect()
        #expect(!FileManager.default.fileExists(atPath: root.path))
        // One still on its way isn't kept either.
        await #expect(throws: HubError.self) { try await first.cards.file(file, in: project) }
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test func aFileThatStopsShortIsNotKept() async {
        let hub = ScriptedHub { _, input in
            guard case .number(let offset)? = input["offset"] else { return nil }
            return ["name": "a.csv", "bytes": 100, "offset": Int(offset), "dataB64": offset == 0 ? Data([1, 2]).base64EncodedString() : ""]
        }
        let folder = folder()
        await #expect(throws: HubError.self) { try await CardReads(hub: hub, root: folder, folder: "a").file(Picture(attachmentId: "F1"), in: project) }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func opensAReportAndAPreview() async throws {
        let hub = ScriptedHub { tool, input in
            switch tool {
            case "artifact_get": ["artifact": ["title": "Weekly stock", "format": input["name"]?.string == "page" ? "html" : "md", "version": 3, "by": "Stock lead", "at": "2026-10-28T10:00:00Z"], "content": "# Hi"]
            case "share_link_open": input["name"]?.string == "shop" ? ["url": "https://shop.example.com/x"] : input["name"]?.string == "odd" ? ["url": "file:///x"] : ["stopped": true, "restartable": true]
            default: nil
            }
        }
        let reads = CardReads(hub: hub, root: folder(), folder: "a")
        let report = try await reads.report(ReportRef(name: "weekly-stock"), in: project)
        #expect(report.title == "Weekly stock" && report.isMarkdown && report.content == "# Hi")
        #expect(try await reads.report(ReportRef(name: "page"), in: project).isMarkdown == false)
        #expect(try await reads.open(PreviewRef(name: "shop")) == .open(URL(string: "https://shop.example.com/x")!))
        #expect(try await reads.open(PreviewRef(name: "off")) == .stopped(why: nil, restartable: true))
        #expect(try await reads.open(PreviewRef(name: "odd")) == .stopped(why: nil, restartable: false))
    }
}
