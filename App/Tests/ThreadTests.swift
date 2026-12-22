import FleetdKit
import SwiftUI
import Testing
import UIKit
@testable import FleetdGlasses

private let cafe = ProjectRef(machineId: "devbox", projectId: "cafe")

private func message(_ n: Int, _ author: String = "lead", _ text: String? = nil, state: String = "final", at: String = "2026-10-28T12:00:00Z", replyTo: ChatReplyTo? = nil) -> ChatMessage {
    ChatMessage(messageId: "m\(n)", projectRef: cafe, seq: n, author: author, state: state, text: text ?? "Message \(n)", createdAt: at, replyTo: replyTo)
}

/// What a chat's messages become in the thread.
@MainActor @Suite struct ThreadRowTests {
    func rows(_ messages: [ChatMessage], _ change: (inout ChatLog) -> Void = { _ in }) -> [ThreadRow] {
        var log = ChatLog()
        log.messages = messages
        change(&log)
        return ThreadRow.rows(of: log, in: cafe, me: "p1")
    }

    @Test func timesComeWithANewDayOrAnHourLaterAndNowhereElse() {
        let rows = rows([
            message(1, at: "2026-10-28T12:00:00Z"), message(2, "human", at: "2026-10-28T12:20:00Z"),
            message(3, at: "2026-10-28T13:30:00Z"), message(4, at: "2026-10-31T13:31:00Z"),
        ])
        #expect(rows.map(\.id) == ["time m1", "m1", "m2", "time m3", "m3", "time m4", "m4", "note"])
    }

    @Test func aRunOfOneAuthorSitsTogether() {
        let rows = rows([message(1), message(2), message(3, "human"), message(4)])
        #expect(rows.compactMap { $0.message == nil ? nil : $0.gap } == [8, ThreadRow.tight, ThreadRow.wide, ThreadRow.wide])
    }

    @Test func whileThereIsMoreBeforeTheFirstTimeIsntClaimed() {
        let rows = rows([message(1)]) { ($0.moreBefore, $0.loadingOlder) = (true, true) }
        #expect(rows.map(\.id) == ["older", "m1", "note"])
        #expect(rows[0].content == .older(loading: true, error: nil))
    }

    @Test func aMessageOnItsWaySaysWhereItIs() {
        let rows = rows([message(1)]) {
            var waiting = OutgoingMessage(id: "b", text: "Two"), refused = OutgoingMessage(id: "c", text: "Three")
            waiting.waiting = true
            refused.failure = "The disk is full."
            $0.outgoing = [OutgoingMessage(id: "a", text: "One"), waiting, refused]
        }
        #expect(rows.compactMap(\.sending) == [.going, .waiting, .failed("The disk is full.")])
        #expect(rows.last?.id == "note", "the line under the newest message is always kept")
    }

    @Test func anAnswerInAMessageIsPutOnItsQuestion() {
        let answer = message(2, "human", "> Which oven?\n\nLeft", replyTo: ChatReplyTo(messageId: "m1", part: 0))
        #expect(rows([message(1), answer]).first { $0.id == "m1" }?.answers == ["m1#0": "Left"])
    }
}

/// The thread on a screen of 400 by 800 points, with rows of heights a test sets.
@MainActor private final class Bench {
    let thread = ThreadController()
    var tall: [String: CGFloat] = [:]
    private let window: UIWindow

    init(_ messages: [ChatMessage], tall: [String: CGFloat] = [:]) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        self.tall = tall
        thread.reduceMotion = true
        thread.content = { [weak self] row, _ in AnyView(Color.clear.frame(height: self?.height(row.id) ?? 0)) }
        thread.set(insets: UIEdgeInsets(top: 100, left: 0, bottom: 80, right: 0), animation: nil)
        show(messages)
        window.rootViewController = thread
        window.isHidden = false
        window.layoutIfNeeded()
    }

    private func height(_ id: String) -> CGFloat { tall[id] ?? 60 + CGFloat(id.count * 7 % 50) }

    func show(_ messages: [ChatMessage]) {
        thread.set(messages.map { ThreadRow(id: $0.rowId, content: .message($0), gap: 4) }, lit: nil)
        window.layoutIfNeeded()
    }

    func covers(top: CGFloat = 100, bottom: CGFloat) {
        thread.set(insets: UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0), animation: nil)
        window.layoutIfNeeded()
    }

    /// The reader's finger takes the thread there.
    func read(at y: CGFloat) {
        thread.scroll.contentOffset.y = y
        thread.read()
        window.layoutIfNeeded()
    }

    var y: CGFloat { thread.scroll.contentOffset.y }
    /// Where a row is on the screen.
    func top(_ id: String) -> CGFloat? { thread.frame(of: id).map { $0.minY - y } }
    func bottom(_ id: String) -> CGFloat? { thread.frame(of: id).map { $0.maxY - y } }
}

/// Where the thread is, whatever comes and goes around the reader.
@MainActor @Suite(.serialized) struct ThreadScrollTests {
    private func messages(_ range: ClosedRange<Int>) -> [ChatMessage] { range.map { message($0) } }

    @Test func opensOnTheNewestMessageOverTheBar() throws {
        let bench = try Bench(messages(1...300))
        #expect(bench.bottom("m300") == 720)
        #expect(bench.thread.children.count < 60, "only the rows around the screen are drawn")
    }

    @Test func aFewMessagesSitOnTheBar() throws {
        let bench = try Bench(messages(1...2))
        #expect(bench.bottom("m2") == 720)
        bench.show(messages(1...3))
        #expect(bench.bottom("m3") == 720)
    }

    @Test func olderMessagesPutInFrontMoveNothing() throws {
        let bench = try Bench(messages(101...160))
        bench.read(at: 500)
        let before = try #require(bench.top("m108"))
        bench.show(messages(51...160))
        #expect(bench.top("m108") == before)
        bench.show(messages(1...160))
        #expect(bench.top("m108") == before)
        #expect(!bench.thread.place.atEnd)
    }

    @Test func aReaderFurtherUpIsNeverMoved() throws {
        let bench = try Bench(messages(1...60))
        bench.read(at: 900)
        let row = try #require((1...60).map { "m\($0)" }.first { (bench.top($0) ?? -1) > 100 })
        let before = bench.top(row)
        // A reply comes, grows and is done, and the bar under it changes.
        for length in 1...20 { bench.show(messages(1...60) + [message(61, "lead", String(repeating: "word ", count: length), state: "streaming")]) }
        bench.show(messages(1...61))
        bench.covers(bottom: 140)
        #expect(bench.top(row) == before)
        #expect(bench.thread.place.far)
    }

    @Test func aReaderAtTheEndFollows() throws {
        let bench = try Bench(messages(1...60))
        bench.show(messages(1...61))
        #expect(bench.bottom("m61") == 720)
        bench.covers(bottom: 140)
        #expect(bench.bottom("m61") == 660)
    }

    @Test func aLongReplyIsFollowedUntilItsFirstLineIsAtTheTop() throws {
        let bench = try Bench(messages(1...60), tall: ["m61": 300])
        let writing = { (words: String) in self.messages(1...60) + [message(61, "lead", words, state: "streaming")] }
        bench.show(writing("Some"))
        #expect(bench.bottom("m61") == 720)
        bench.tall["m61"] = 900
        bench.show(writing("Some more"))
        #expect(bench.top("m61").map { $0 > 100 && $0 < 120 } == true)
        let held = bench.y
        bench.tall["m61"] = 1400
        bench.show(writing("Some more words"))
        #expect(bench.y == held)
        // The person's next message goes to the end all the same.
        bench.show(messages(1...61) + [message(62, "human")])
        bench.thread.toEnd()
        #expect(bench.bottom("m62") == 720)
    }

    @Test func theKeyboardTakesTheThreadUpAndPutsItBack() throws {
        let bench = try Bench(messages(1...60))
        bench.covers(bottom: 400)
        #expect(bench.bottom("m60") == 400)
        bench.covers(bottom: 80)
        #expect(bench.bottom("m60") == 720)
        // Further up too: what was just over the field stays there, to be seen while it is replied to.
        bench.read(at: 900)
        let row = try #require((1...60).map { "m\($0)" }.last { (bench.bottom($0) ?? 900) < 720 }), before = try #require(bench.bottom(row))
        bench.covers(bottom: 400)
        #expect(bench.bottom(row) == before - 320)
        bench.covers(bottom: 80)
        #expect(bench.bottom(row) == before)
    }

    @Test func aQuotedMessageIsBroughtToTheMiddle() throws {
        let bench = try Bench(messages(1...300))
        bench.thread.show("m40")
        let top = try #require(bench.top("m40")), bottom = try #require(bench.bottom("m40"))
        #expect(abs((top + bottom) / 2 - 410) < 4, "between the bars")
        bench.thread.toEnd()
        #expect(bench.bottom("m300") == 720)
    }
}

extension ThreadScrollTests {
    /// The bubble a quote is of, near the end of a message taller than the screen.
    @Test func aQuoteOfALaterBubbleBringsThatBubbleToTheScreen() throws {
        let words = String(repeating: "The bread is out at seven and the counter opens at eight. ", count: 6), length = words.utf16.count
        let parts = (0..<12).map { #"{"start":\#($0 * length),"end":\#(($0 + 1) * length)}"# }.joined(separator: ",")
        let long = try JSONDecoder().decode(ChatMessage.self, from: Data(#"{"messageId":"m30","projectRef":{"machineId":"devbox","projectId":"cafe"},"seq":30,"author":"lead","state":"final","text":"\#(String(repeating: words, count: 12))","createdAt":"2026-10-28T12:00:00Z","parts":[\#(parts)]}"#.utf8))
        let workspace = Workspace(paired: PairedWorkspace(hub: "http://devbox:4790", key: "fld_example_key", hubName: "Acme"), hub: FakeHub())
        let bench = try Bench(messages(1...60))
        let thread = bench.thread
        var places: [Int: CGRect] = [:]
        let actions = ThreadActions(reply: { _ in }, show: { _ in }, placed: { row, part, frame in
            places[part] = frame
            thread.placed(part, of: row, at: frame)
        }, retry: { _ in }, discard: { _ in })
        thread.content = { row, _ in AnyView(MessageRow(row: row, message: row.message!, workspace: workspace, lit: nil, actions: actions)) }
        bench.show(messages(1...29) + [long] + messages(31...61))
        thread.show("m30", part: 10)
        let row = try #require(bench.top("m30")), bubble = try #require(places[10])
        #expect(bubble.minY > 800, "well below the row's start")
        #expect(abs(row + bubble.midY - 410) < 4, "between the bars")
    }

    @Test func aQuoteOfTheNewestMessagesStillFollows() throws {
        let bench = try Bench(messages(1...60))
        bench.thread.show("m59")
        #expect(bench.thread.place.atEnd)
        bench.show(messages(1...61))
        #expect(bench.bottom("m61") == 720)
    }
}

/// A chat as it is on screen, over a workspace with messages 1 to 100 of which this phone kept the last 60.
@MainActor private final class Reader {
    let hub: FakeHub
    let workspace: Workspace
    private let window: UIWindow
    private let root = FileManager.default.temporaryDirectory.appending(path: "reader-\(UUID().uuidString)")

    nonisolated private static func said(_ n: Int, _ author: String = "lead", _ text: String? = nil) -> [String: Any] {
        ["messageId": "m\(n)", "projectRef": ["machineId": "devbox", "projectId": "cafe"], "seq": n, "author": author, "state": "final", "text": text ?? "Message \(n)", "createdAt": "2026-10-28T12:00:00Z"]
    }

    init() async throws {
        hub = FakeHub { tool, input in
            switch tool {
            case "chat_history":
                let older = input["before"] != nil, waiting = input["waiting"] != nil
                return ["messages": waiting ? [] : (older ? 1...40 : 41...100).map { Self.said($0) }, "moreBefore": !older && !waiting, "moreAfter": false, "state": ["projectRef": ["machineId": "devbox", "projectId": "cafe"], "lastSeq": 100, "leadWorking": false, "needsYou": false]]
            case "chat_send":
                guard case .string(let text)? = input["text"], text != "Refused", case .string(let id)? = input["clientRequestId"] else { return nil }
                return ["message": Self.said(text.hasSuffix("First") ? 101 : text.hasSuffix("Second") ? 102 : 103, "human", text).merging(text.hasPrefix(">") ? ["clientRequestId": "key_1:\(id)", "replyTo": ["messageId": "m60", "part": 0]] : ["clientRequestId": "key_1:\(id)"]) { $1 }]
            default: return nil
            }
        }
        let paired = PairedWorkspace(hub: "http://devbox:4790", key: "fld_example_key", hubName: "Acme")
        let before = Workspace(paired: paired, hub: hub, store: ChatStore(hub: paired.hub, root: root))
        await before.open(cafe)
        before.settle()
        workspace = Workspace(paired: paired, hub: hub, store: ChatStore(hub: paired.hub, root: root))
        workspace.apply(.phase(.live))
        workspace.restore(cafe)
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: ThreadView(workspace: workspace, ref: cafe, note: nil, reply: { _ in }))
        window.isHidden = false
        window.layoutIfNeeded()
    }

    var thread: ThreadController? {
        func find(_ controller: UIViewController?) -> ThreadController? {
            controller as? ThreadController ?? controller?.children.lazy.compactMap(find).first
        }
        return find(window.rootViewController)
    }

    var olderReads: Int { hub.calls("chat_history").filter { $0["before"] != nil }.count }

    func toTop() throws {
        let thread = try #require(thread)
        thread.scroll.contentOffset.y = -thread.scroll.contentInset.top
        thread.read()
        window.layoutIfNeeded()
    }
}

@MainActor @Suite(.serialized) struct ReaderTests {
    @Test func aReaderAtTheTopBeforeTheChatIsReadGetsTheOlderMessages() async throws {
        let reader = try await Reader()
        try await eventually("the kept messages are there") { reader.thread?.rows.isEmpty == false }
        try reader.toTop()
        // What the phone kept is all there is until the workspace's own page comes, the same as it.
        try await Task.sleep(for: .milliseconds(200))
        #expect(reader.olderReads == 0)
        await reader.workspace.open(cafe)
        try await eventually("the older messages are read") { reader.workspace.chats[cafe]?.messages.first?.seq == 1 }
    }

    @Test func aReplyFromFurtherUpLeavesTheReaderThereAndAnythingElseGoesDown() async throws {
        let reader = try await Reader()
        await reader.workspace.open(cafe)
        try await eventually("the messages are there") { reader.thread?.rows.isEmpty == false }
        let thread = try #require(reader.thread)
        let quoted = Reply(to: ChatReplyTo(messageId: "m60", part: 0), quote: "Message 60")

        // At the newest message, a reply goes down with it.
        try await eventually("it opens on the newest") { thread.place.atEnd }
        reader.workspace.send(Draft(text: "First", reply: quoted), to: cafe)
        try await eventually("the reply is there") { thread.rows.contains { $0.message?.ownWords == "First" } }
        try await Task.sleep(for: .milliseconds(200))
        #expect(thread.place.atEnd)

        try reader.toTop()
        try await eventually("the older messages are read") { reader.workspace.chats[cafe]?.messages.first?.seq == 1 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!thread.place.atEnd)
        let row = "m45", before = try #require(thread.frame(of: row)).minY - thread.scroll.contentOffset.y
        reader.workspace.send(Draft(text: "Second", reply: quoted), to: cafe)
        try await eventually("the reply is there") { thread.rows.contains { $0.message?.ownWords == "Second" } }
        try await Task.sleep(for: .milliseconds(400))
        #expect(!thread.place.atEnd)
        #expect(try abs(#require(thread.frame(of: row)).minY - thread.scroll.contentOffset.y - before) < 1, "nothing moved")

        reader.workspace.send(Draft(text: "Third"), to: cafe)
        try await eventually("any other message goes down") { thread.place.atEnd }
    }

    @Test func aFailedMessageLeftInTheThreadDoesntPullTheReaderDown() async throws {
        let reader = try await Reader()
        await reader.workspace.open(cafe)
        try await eventually("the messages are there") { reader.thread?.rows.isEmpty == false }
        let thread = try #require(reader.thread)
        func failed() -> Bool { thread.rows.contains { if case .failed? = $0.sending { true } else { false } } }
        reader.workspace.send(Draft(text: "Refused"), to: cafe)
        try await eventually("it failed") { failed() }

        try reader.toTop()
        try await eventually("the older messages are read") { reader.workspace.chats[cafe]?.messages.first?.seq == 1 }
        try await Task.sleep(for: .milliseconds(200))
        let row = "m45", before = try #require(thread.frame(of: row)).minY - thread.scroll.contentOffset.y
        reader.workspace.send(Draft(text: "Second", reply: Reply(to: ChatReplyTo(messageId: "m60", part: 0), quote: "Message 60")), to: cafe)
        // Once it went, the failed one is the last in the thread again.
        try await eventually("the reply went") { thread.rows.contains { $0.message?.ownWords == "Second" && $0.sending == nil } }
        try await Task.sleep(for: .milliseconds(400))
        #expect(failed() && !thread.place.atEnd)
        #expect(try abs(#require(thread.frame(of: row)).minY - thread.scroll.contentOffset.y - before) < 1, "nothing moved")

        reader.workspace.send(Draft(text: "Third"), to: cafe)
        try await eventually("a new message still goes down") { thread.place.atEnd }
    }
}

/// The field, and the draft it writes.
@MainActor @Suite struct MessageFieldTests {
    @MainActor private final class Desk {
        var draft = ""
        let field = MessageField.Field()
        lazy var coordinator = MessageField.Coordinator(view)
        var view: MessageField {
            MessageField(text: draft, read: { self.draft }, write: { new in
                // SwiftUI catches up on what changed before, with the draft of then, while it is told.
                self.coordinator.take(self.draft, into: self.field)
                self.draft = new
            }, writing: .constant(true), label: "Message", pasted: { _ in })
        }

        func type(_ letters: String) {
            for letter in letters {
                field.text += String(letter)
                coordinator.textViewDidChange(field)
            }
        }
    }

    @Test func lettersAreNeverTakenBack() {
        let desk = Desk()
        desk.type("Great, save me one")
        #expect(desk.field.text == "Great, save me one" && desk.draft == desk.field.text)
        // Typed, and the field is brought up to date before the draft hears of it.
        desk.field.text += "!"
        desk.coordinator.take(desk.draft, into: desk.field)
        #expect(desk.field.text == "Great, save me one!")
    }

    @Test func aSentDraftLeavesTheFieldEmpty() {
        let desk = Desk()
        desk.type("Hello")
        desk.draft = ""
        desk.coordinator.take(desk.draft, into: desk.field)
        #expect(desk.field.text.isEmpty)
    }

    @Test func aPictureIsPastedAsOneAndWordsAsWords() {
        let field = MessageField.Field()
        var pasted = 0
        field.pasted = { pasted += $0.count }
        UIPasteboard.general.image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { $0.fill(CGRect(x: 0, y: 0, width: 4, height: 4)) }
        #expect(field.canPerformAction(#selector(UIResponderStandardEditActions.paste(_:)), withSender: nil))
        field.paste(nil)
        #expect(pasted == 1 && field.text.isEmpty)
        UIPasteboard.general.string = "Two flat whites"
        field.paste(nil)
        #expect(pasted == 1)
        UIPasteboard.general.items = []
    }
}
