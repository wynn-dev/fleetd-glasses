import Foundation
import Testing
@testable import FleetdKit

private let bakery = ProjectRef(machineId: "devbox", projectId: "bakery")
private let florist = ProjectRef(machineId: "devbox", projectId: "florist")
private let paired = PairedWorkspace(hub: "http://devbox:4790", key: "fld_example_key", hubName: "Acme")

private func message(_ seq: Int, _ author: String = "lead", _ text: String? = nil, state: String = "final", in ref: ProjectRef = bakery, more: String = "") -> String {
    #"{"messageId":"m\#(seq)","projectRef":{"machineId":"devbox","projectId":"\#(ref.projectId)"},"seq":\#(seq),"author":"\#(author)","state":"\#(state)","text":"\#(text ?? "Message \(seq)")","createdAt":"2026-10-28T12:00:00Z"\#(more)}"#
}

private func page(_ messages: [String], more: Bool = false, in ref: ProjectRef = bakery) -> String {
    #"{"messages":[\#(messages.joined(separator: ","))],"moreBefore":\#(more),"moreAfter":false,"state":{"projectRef":{"machineId":"devbox","projectId":"\#(ref.projectId)"},"lastSeq":1,"leadWorking":false,"needsYou":false}}"#
}

private func page(_ seqs: ClosedRange<Int>, more: Bool = false) -> String { page(seqs.map { message($0) }, more: more) }

private func sent(_ seq: Int, _ id: String, _ text: String, more: String = "") -> String {
    #"{"message":\#(message(seq, "human", text, more: #","clientRequestId":"key_1:\#(id)"\#(more)"#))}"#
}

private func snapshot(lastSeqs: [ProjectRef: Int], needing: Set<ProjectRef> = []) -> HubFrame {
    let projects = lastSeqs.keys.map { #"{"machineId":"devbox","projectId":"\#($0.projectId)","title":"\#($0.projectId)","lastActivityAt":"2026-10-28T12:00:00Z"}"# }
    let chats = lastSeqs.map { #"{"projectRef":{"machineId":"devbox","projectId":"\#($0.projectId)"},"lastSeq":\#($1),"leadWorking":true,"needsYou":\#(needing.contains($0))}"# }
    let json = #"{"cursor":1,"projects":[\#(projects.joined(separator: ","))],"chats":[\#(chats.joined(separator: ","))]}"#
    return .snapshot(try! JSONDecoder().decode(FleetSnapshot.self, from: Data(json.utf8)))
}

private func arrives(_ message: String, seq: Int = 100) -> HubFrame {
    let head = try! JSONDecoder().decode(ChatMessage.self, from: Data(message.utf8))
    return .event(.test(seq: seq, type: "chat.message", data: #"{"projectRef":{"machineId":"devbox","projectId":"\#(head.projectRef.projectId)"},"messageId":"\#(head.messageId)","seq":\#(head.seq),"author":"\#(head.author)","state":"\#(head.state)","message":\#(message)}"#))
}

private func delta(_ seq: Int, at offset: Int, _ words: String) -> HubFrame {
    .chatDelta(ChatDelta(projectRef: bakery, messageId: "m\(seq)", offset: offset, append: words, seq: seq))
}

private let offline = HubError(code: "offline", message: "Not connected to the workspace.")

/// The chat a person sees, from this phone's storage, the workspace's pages and its live frames.
@MainActor @Suite struct ChatTests {
    let hub = FakeHub()
    let root = FileManager.default.temporaryDirectory.appending(path: "chats-\(UUID().uuidString)")

    /// The app, started on what the phone kept.
    func launch(ids prefix: String = "id") -> Workspace {
        var n = 0
        return Workspace(paired: paired, hub: hub, store: ChatStore(hub: paired.hub, root: root), files: root.appending(path: "Files"), newId: { n += 1; return "\(prefix)-\(n)" })
    }

    func until(_ what: Comment, _ done: () -> Bool) async throws {
        for _ in 0..<400 where !done() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(done(), what)
    }

    func texts(_ workspace: Workspace, _ ref: ProjectRef = bakery) -> [String] { workspace.chats[ref]?.messages.map(\.text) ?? [] }
    func seqs(_ workspace: Workspace, _ ref: ProjectRef = bakery) -> [Int] { workspace.chats[ref]?.messages.map(\.seq) ?? [] }

    // MARK: Kept on the phone

    @Test func opensOnWhatThePhoneKeptBeforeAnythingIsRead() async throws {
        let first = launch()
        first.apply(snapshot(lastSeqs: [bakery: 0]))
        hub.answer("chat_history", page(1...80, more: true))
        hub.answer("chat_history", page([]))
        await first.open(bakery)
        first.settle()

        let again = launch()
        // The bots, and the chat's last messages, are there with no call made.
        #expect(again.loaded && again.bots.map(\.title) == ["bakery"])
        #expect(again.bots[0].activity == .idle, "a kept bot isn't working")
        again.restore(bakery)
        let log = try #require(again.chats[bakery])
        #expect(log.messages.map(\.seq) == Array(21...80))
        #expect(log.loading && log.moreBefore)
    }

    @Test func refreshesBehindTheKeptMessagesKeepingThem() async throws {
        let first = launch()
        hub.answer("chat_history", page(1...10))
        hub.answer("chat_history", page([]))
        await first.open(bakery)
        first.settle()

        let again = launch()
        let edited = message(9, "lead", "Changed", more: #","updatedAt":"2026-10-28T13:00:00Z""#)
        hub.answer("chat_history", page([message(8), edited, message(10), message(11)], more: true))
        hub.answer("chat_history", page([]))
        await again.open(bakery)
        #expect(seqs(again) == Array(1...11))
        #expect(texts(again)[8] == "Changed")
        #expect(again.chats[bakery]?.moreBefore == false, "the oldest one held is the first there is")
    }

    @Test func aGapTooWideToReadDropsTheOldMessagesRatherThanHidingIt() async throws {
        let first = launch()
        hub.answer("chat_history", page(1...10))
        hub.answer("chat_history", page([]))
        await first.open(bakery)
        first.settle()

        let again = launch()
        for start in [900, 800, 700, 600, 500] { hub.answer("chat_history", page(start...(start + 99), more: true)) }
        hub.answer("chat_history", page([]))
        await again.open(bakery)
        #expect(seqs(again).first == 500 && seqs(again).last == 999)
        #expect(again.chats[bakery]?.moreBefore == true)
    }

    @Test func missingMoreThanAPageReadsBackToWhatIsHeld() async throws {
        let workspace = launch()
        hub.answer("chat_history", page(1...10))
        hub.answer("chat_history", page([]))
        await workspace.open(bakery)
        hub.answer("chat_history", page(101...160, more: true))
        hub.answer("chat_history", page(1...100))
        hub.answer("chat_history", page([]))
        await workspace.open(bakery)
        #expect(seqs(workspace) == Array(1...160))
    }

    @Test func aHalfWrittenReplyIsNotKept() async throws {
        let first = launch()
        hub.answer("chat_history", page([message(1), message(2, state: "streaming")]))
        hub.answer("chat_history", page([]))
        await first.open(bakery)
        first.settle()
        let again = launch()
        again.restore(bakery)
        #expect(seqs(again) == [1])
    }

    @Test func disconnectingDeletesEverythingKept() async throws {
        let workspace = launch()
        workspace.apply(snapshot(lastSeqs: [bakery: 0]))
        hub.answer("chat_history", page(1...3))
        hub.answer("chat_history", page([]))
        await workspace.open(bakery)
        workspace.write(Draft(text: "Order more", photos: [Photo(jpeg: Data([1, 2, 3]))]), to: bakery)
        workspace.settle()
        #expect(FileManager.default.fileExists(atPath: root.path()))
        workspace.disconnect()
        #expect(!FileManager.default.fileExists(atPath: root.path()))
        // What still arrives isn't written back.
        workspace.apply(arrives(message(4)))
        workspace.write(Draft(text: "More"), to: bakery)
        #expect(!FileManager.default.fileExists(atPath: root.path()))
    }

    @Test func anotherWorkspacesThingsAreNotShown() async throws {
        let first = launch()
        first.write(Draft(text: "Order more"), to: bakery)
        first.settle()
        let other = Workspace(paired: PairedWorkspace(hub: "http://other:4790", key: "k", hubName: "Other"), hub: hub, store: ChatStore(hub: "http://other:4790", root: root))
        #expect(other.drafts.isEmpty)
        other.settle()
        #expect(launch().drafts.isEmpty, "they went")
    }

    @Test func theLikeliestChatsCatchUpBeforeTheyAreOpened() async throws {
        let workspace = launch()
        hub.answer("chat_history", page([message(5, in: florist)], in: florist))
        workspace.apply(snapshot(lastSeqs: [bakery: 0, florist: 5]))
        try await until("florist was read") { workspace.chats[florist]?.messages.count == 1 }
        #expect(hub.calls("chat_history").count == 1, "bakery has nothing new")
        #expect(hub.watching.isEmpty)
    }

    @Test func aPictureJustSentIsHeldAndStaysHeld() async throws {
        let workspace = launch()
        let bytes = Data([9, 8, 7])
        hub.answer("attachment_put", #"{"attachmentId":"a1","bytes":3}"#)
        hub.answer("chat_send", sent(1, "id-1", ""))
        #expect(await workspace.send("", photo: Photo(jpeg: bytes), to: bakery) == nil)
        #expect(workspace.heldImage("a1") == bytes)
        workspace.settle()
        #expect(launch().heldImage("a1") == bytes)
        #expect(hub.calls("attachment_get").isEmpty)
    }

    @Test func aPhotoOnItsWayIsDrawnFromThisPhoneAsTheMessageWillBe() async throws {
        let workspace = launch()
        hub.fail("attachment_put", HubError(code: "failed", message: "The disk is full."))
        let photo = Photo(jpeg: Data([1, 2, 3])), to = ChatReplyTo(messageId: "m1", part: 0)
        workspace.send(Draft(text: "Like this", photos: [photo], reply: Reply(to: to, quote: "Which one?")), to: bakery)
        try await until("it was refused") { workspace.chats[bakery]?.outgoing.first?.failure != nil }
        let drawn = try #require(workspace.chats[bakery]?.outgoing.first).message(in: bakery)
        #expect(drawn.author == "human" && drawn.ownWords == "Like this" && drawn.reply == Reply(to: to, quote: "Which one?"))
        #expect(workspace.heldImage(try #require(drawn.attachments?.first?.attachmentId)) == photo.data)
        // The workspace's copy takes its place under the same id.
        let arrived = try JSONDecoder().decode(ChatMessage.self, from: Data(message(2, "human", "Like this", more: #","clientRequestId":"key_1:id-1""#).utf8))
        #expect(drawn.rowId == arrived.rowId)
    }

    @Test func whatABotWaitsForIsReadBeforeItsChatIsOpened() async throws {
        let workspace = launch()
        let asked = message(3, "lead", "Which oven?", in: florist, more: #","parts":[{"start":0,"end":11,"block":{"v":1,"kind":"ask","question":"Which oven?","options":["Left","Right"]}}]"#)
        hub.answer("chat_history", page([message(90, in: florist)], more: true, in: florist))
        hub.answer("chat_history", page([asked], in: florist))
        workspace.apply(snapshot(lastSeqs: [florist: 90], needing: [florist]))
        try await until("its question was read") { workspace.chats[florist]?.waitingRead == true }
        #expect(workspace.chats[florist]?.openAsks.map(\.messageId) == ["m3"])
        #expect(hub.calls("chat_history").last?["waiting"] == .bool(true))
    }

    @Test func anApprovalSettledWhileAwayIsntAskedAnyMore() async throws {
        let workspace = launch()
        let approval = message(2, more: #","item":{"kind":"command_approval","requestId":"R1","machineId":"devbox","state":"open","gated":{"argv":["./deploy.sh"],"class":"prod_write","reason":"Deploy","cwd":"/srv","timeoutSec":60}}"#)
        hub.answer("chat_history", page([message(1), approval, message(3)]))
        hub.answer("chat_history", page([approval]))
        await workspace.open(bakery)
        #expect(workspace.openAsks(bakery).map(\.messageId) == ["m2"])
        // Denied on the desktop meanwhile: the workspace leaves it out, and the next one after it comes instead.
        hub.answer("chat_history", page([message(1), message(3)]))
        hub.answer("chat_history", page([]))
        hub.answer("chat_history", page([message(3)]))
        workspace.apply(snapshot(lastSeqs: [bakery: 3]))
        try await until("it is gone") { workspace.openAsks(bakery).isEmpty }
        #expect(seqs(workspace) == [1, 3])
        workspace.settle()
        let again = launch()
        again.restore(bakery)
        #expect(seqs(again) == [1, 3])
    }

    /// Its chat isn't on screen as the link comes back, and nothing newer was said in it.
    @Test func aCodeGivenWhileAwayIsntWaitedForAnyMore() async throws {
        let workspace = launch()
        let code = message(2, more: #","item":{"kind":"secret_request","state":"open","secureInput":{"signIn":{"fields":["otp"]}}}"#)
        for _ in 0..<2 { hub.answer("chat_history", page([message(1), code])) }
        await workspace.open(bakery)
        await workspace.close(bakery)
        #expect(workspace.chats[bakery]?.handoffs.map(\.messageId) == ["m2"])
        hub.answer("chat_history", page([]))
        workspace.apply(snapshot(lastSeqs: [bakery: 2]))
        try await until("it is gone") { workspace.chats[bakery]?.handoffs.isEmpty == true }
        #expect(seqs(workspace) == [1])
    }

    /// The same for one behind the loaded page: known, and gone once finished, on reconnecting or opening the chat again.
    @Test(arguments: [true, false]) func aCodeFurtherBackSettlesToo(reconnects: Bool) async throws {
        let workspace = launch()
        hub.answer("chat_history", page(41...100, more: true))
        hub.answer("chat_history", page([message(2, more: #","item":{"kind":"secret_request","state":"open","secureInput":{"signIn":{"fields":["otp"]}}}"#)]))
        await workspace.open(bakery)
        #expect(workspace.chats[bakery]?.handoffs.map(\.messageId) == ["m2"])
        await workspace.close(bakery)
        if reconnects {
            hub.answer("chat_history", page([]))
            workspace.apply(snapshot(lastSeqs: [bakery: 100]))
        } else {
            hub.answer("chat_history", page(41...100, more: true))
            hub.answer("chat_history", page([]))
            await workspace.open(bakery)
        }
        try await until("it is gone") { workspace.chats[bakery]?.handoffs.isEmpty == true }
        #expect(seqs(workspace) == Array(41...100))
    }

    // MARK: Paging

    @Test func dismissingAQuestionFurtherBackSkipsNothing() async throws {
        let workspace = launch()
        func asked(_ more: String = "") -> String {
            message(30, "lead", "Which oven?", more: #","parts":[{"start":0,"end":11,"block":{"v":1,"kind":"ask","question":"Which oven?","options":["Left","Right"]}\#(more)}]"#)
        }
        hub.answer("chat_history", page(41...100, more: true))
        hub.answer("chat_history", page([asked()]))
        await workspace.open(bakery)
        #expect(workspace.openAsks(bakery).map(\.messageId) == ["m30"])
        workspace.apply(arrives(asked(#","dismissed":true"#)))
        #expect(workspace.openAsks(bakery).isEmpty)
        #expect(seqs(workspace) == Array(41...100))
        hub.answer("chat_history", page(1...40))
        await workspace.loadOlder(bakery)
        #expect(hub.calls("chat_history").last?["before"] == .number(41))
        #expect(seqs(workspace) == Array(1...100))
    }

    @Test func olderMessagesGoInFrontAndStopAtTheFirst() async throws {
        let workspace = launch()
        hub.answer("chat_history", page(101...160, more: true))
        hub.answer("chat_history", page([]))
        await workspace.open(bakery)
        hub.answer("chat_history", page(51...100, more: true))
        await workspace.loadOlder(bakery)
        #expect(hub.calls("chat_history").last?["before"] == .number(101))
        #expect(seqs(workspace) == Array(51...160))
        hub.answer("chat_history", page(1...50))
        await workspace.loadOlder(bakery)
        #expect(seqs(workspace) == Array(1...160))
        #expect(workspace.chats[bakery]?.moreBefore == false && workspace.chats[bakery]?.loadingOlder == false)
        let calls = hub.calls("chat_history").count
        await workspace.loadOlder(bakery)
        #expect(hub.calls("chat_history").count == calls, "there is nothing before the first")
    }

    @Test func onePageIsReadAtATimeWhileLiveMessagesLand() async throws {
        let workspace = launch()
        hub.answer("chat_history", page(51...60, more: true))
        hub.answer("chat_history", page([]))
        await workspace.open(bakery)
        hub.answer("chat_history", page(1...50), meanwhile: {
            await workspace.loadOlder(bakery)
            await MainActor.run { workspace.apply(arrives(message(61))) }
        })
        await workspace.loadOlder(bakery)
        #expect(seqs(workspace) == Array(1...61))
        #expect(hub.calls("chat_history").count == 3)
    }

    @Test func aFailedPageSaysWhyAndCanBeReadAgain() async throws {
        let workspace = launch()
        hub.answer("chat_history", page(51...60, more: true))
        hub.answer("chat_history", page([]))
        await workspace.open(bakery)
        hub.fail("chat_history", HubError(code: "timeout", message: "The workspace didn't answer."))
        await workspace.loadOlder(bakery)
        #expect(workspace.chats[bakery]?.olderError == "The workspace didn't answer.")
        #expect(workspace.chats[bakery]?.moreBefore == true)
        hub.answer("chat_history", page(1...50))
        await workspace.loadOlder(bakery)
        #expect(workspace.chats[bakery]?.olderError == nil && seqs(workspace).first == 1)
    }

    @Test func aQuotedMessageFarBackIsReadWithAllBetween() async throws {
        let workspace = launch()
        hub.answer("chat_history", page(301...360, more: true))
        hub.answer("chat_history", page([]))
        await workspace.open(bakery)
        hub.answer("chat_history", page([message(150)], more: true))
        hub.answer("chat_history", page(201...300, more: true))
        hub.answer("chat_history", page(101...200, more: true))
        #expect(await workspace.loadBack(to: "m150", in: bakery))
        #expect(seqs(workspace) == Array(101...360))
        // One that is gone isn't looked for page after page.
        hub.fail("chat_history", HubError(code: "not_found", message: "No such message."))
        #expect(await !workspace.loadBack(to: "m0", in: bakery))
        #expect(seqs(workspace).first == 101)
    }

    // MARK: Streaming

    @Test func streamedWordsLandOnceInOrder() async throws {
        let workspace = launch()
        hub.answer("chat_history", page([message(1, "human", "Hi")]))
        hub.answer("chat_history", page([]))
        await workspace.open(bakery)
        workspace.apply(arrives(message(2, "lead", "", state: "streaming")))
        workspace.apply(delta(2, at: 0, "Two "))
        workspace.apply(delta(2, at: 0, "Two "))
        workspace.apply(delta(2, at: 2, "o trays"))
        workspace.apply(delta(2, at: 9, " 🥐 left"))
        workspace.apply(delta(2, at: 12, " left."))
        #expect(texts(workspace).last == "Two trays 🥐 left.")
        // The finished message replaces them; words that come late change nothing.
        workspace.apply(arrives(message(2, "lead", "Two trays left.")))
        workspace.apply(delta(2, at: 15, " Hello"))
        workspace.apply(arrives(message(2, "lead", "Two", state: "streaming")))
        #expect(texts(workspace).last == "Two trays left.")
    }

    @Test func aGapInTheStreamReadsTheMessageOnce() async throws {
        let workspace = launch()
        hub.answer("chat_history", page([message(2, "lead", "One", state: "streaming")]))
        hub.answer("chat_history", page([]))
        await workspace.open(bakery)
        hub.answer("chat_history", page([message(2, "lead", "One two three", state: "streaming")]))
        workspace.apply(delta(2, at: 7, " three"))
        workspace.apply(delta(2, at: 13, " four"))
        try await until("the message was read whole") { texts(workspace).last == "One two three" }
        #expect(hub.calls("chat_history").count == 3)
        workspace.apply(delta(2, at: 13, " four"))
        #expect(texts(workspace).last == "One two three four")
    }

    @Test func aReplyStreamingWhenTheChatOpensIsAnnouncedWhenItFinishes() async throws {
        let workspace = launch()
        workspace.apply(snapshot(lastSeqs: [bakery: 0]))
        var told: [String] = []
        workspace.onLeadMessage = { told.append($1.text) }
        hub.answer("chat_history", page([message(1), message(2, "lead", "Wor", state: "streaming")]))
        hub.answer("chat_history", page([]))
        await workspace.open(bakery)
        #expect(told.isEmpty)
        workspace.apply(arrives(message(2, "lead", "Working")))
        workspace.apply(arrives(message(2, "lead", "Working")))
        #expect(told == ["Working"])
        // One that finished while the link was down is told when it is read.
        workspace.apply(arrives(message(3, "lead", "An", state: "streaming")))
        hub.answer("chat_history", page([message(2, "lead", "Working"), message(3, "lead", "And done")]))
        hub.answer("chat_history", page([]))
        await workspace.open(bakery)
        #expect(told == ["Working", "And done"])
    }

    @Test func anOlderCopyReadLateDoesntUndoANewerOne() async throws {
        let workspace = launch()
        hub.answer("chat_history", page([message(1, "lead", "Old")]), meanwhile: {
            await MainActor.run { workspace.apply(arrives(message(1, "lead", "New", more: #","updatedAt":"2026-10-28T13:00:00Z""#))) }
        })
        hub.answer("chat_history", page([]))
        await workspace.open(bakery)
        #expect(texts(workspace) == ["New"])
    }

    // MARK: Replies

    @Test func aReplyGoesWithItsQuoteAndNamesTheBubble() async throws {
        let workspace = launch()
        let reply = Reply(to: ChatReplyTo(messageId: "m1", part: 2), quote: Reply.quote(of: "## **Two** trays [left](https://example.com)\nMore"))
        #expect(reply.quote == "Two trays left")
        hub.answer("chat_send", sent(2, "id-1", #"> Two trays left\n\nBake four"#, more: #","replyTo":{"messageId":"m1","part":2}"#))
        workspace.send(Draft(text: " Bake four\n", reply: reply), to: bakery)
        #expect(workspace.chats[bakery]?.outgoing.map(\.text) == ["Bake four"], "it shows at once, without the quote's marks")
        try await until("it went") { workspace.chats[bakery]?.outgoing.isEmpty == true }
        let call = try #require(hub.calls("chat_send").first)
        #expect(call["text"] == .string("> Two trays left\n\nBake four"))
        #expect(call["replyTo"]?["messageId"] == .string("m1") && call["replyTo"]?["part"] == .number(2))
        let there = try #require(workspace.chats[bakery]?.messages.last)
        #expect(there.reply == reply && there.ownWords == "Bake four")
        #expect(there.rowId == "id-1", "the same row before and after")
    }

    @Test(arguments: [
        ("Plain words", "Plain words"), ("\n\n- [ ] Buy *flour*", "[ ] Buy flour"), ("```\ncode\n```\nAfter it", "After it"),
        ("> quoted", "quoted"), ("1. First", "First"), ("   ", ""), (String(repeating: "a", count: 95), String(repeating: "a", count: 89) + "…"),
    ])
    func quotesABubblesFirstLine(_ text: String, _ quote: String) {
        #expect(Reply.quote(of: text) == quote)
    }

    @Test(arguments: [
        ("> A\n\nB", "A", "B"), ("> A\n\nB\n\nC", "A", "B\n\nC"), ("> A", "A", ""),
    ])
    func takesASentReplyApart(_ text: String, _ quote: String, _ words: String) throws {
        let parts = try #require(Reply.apart(text))
        #expect(parts.quote == quote && parts.words == words)
    }

    @Test(arguments: ["No quote", "> A\nB", "> A\n\n> B", "> A\n\n  "])
    func leavesOtherQuotesAsTheyAre(_ text: String) {
        #expect(Reply.apart(text) == nil)
    }

    // MARK: Drafts

    @Test func draftsStayWithTheirBotAcrossLaunches() async throws {
        let first = launch()
        let photo = Photo(jpeg: Data([1, 2, 3]))
        let draft = Draft(text: "Bake", photos: [photo], reply: Reply(to: ChatReplyTo(messageId: "m1", part: 0), quote: "Two trays"))
        first.write(draft, to: bakery)
        first.write(Draft(text: "Roses"), to: florist)
        first.settle()
        let again = launch()
        #expect(again.drafts == [bakery: draft, florist: Draft(text: "Roses")])
        #expect(again.drafts[bakery]?.photos.first?.data == photo.data)
        again.write(Draft(), to: bakery)
        again.settle()
        #expect(launch().drafts == [florist: Draft(text: "Roses")])
    }

    @Test func sendingClearsTheDraftAndEmptyOnesDontGo() async throws {
        let workspace = launch()
        workspace.write(Draft(text: "Bake four"), to: bakery)
        hub.answer("chat_send", sent(1, "id-1", "Bake four"))
        workspace.send(Draft(text: "Bake four"), to: bakery)
        #expect(workspace.drafts[bakery] == nil)
        workspace.send(Draft(text: " \n", reply: Reply(to: ChatReplyTo(messageId: "m1", part: 0), quote: "A")), to: bakery)
        try await until("it went") { workspace.chats[bakery]?.outgoing.isEmpty == true }
        #expect(hub.calls("chat_send").count == 1)
    }

    // MARK: Sending

    @Test func whatIsWrittenOfflineGoesOnceInOrderWhenTheWorkspaceIsBack() async throws {
        let first = launch()
        hub.fail("chat_send", offline)
        hub.fail("chat_send", offline)
        #expect(await first.send("One", to: bakery)?.contains("Not connected") == true)
        _ = await first.send("Two", to: bakery)
        #expect(first.chats[bakery]?.outgoing.map(\.waiting) == [true, true])
        #expect(first.chats[bakery]?.outgoing.allSatisfy { $0.failure == nil } == true)
        first.settle()

        // The app was ended meanwhile: they are there, and go under the ids they had.
        let again = launch(ids: "new")
        #expect(again.chats[bakery]?.outgoing.map(\.text) == ["One", "Two"])
        for _ in 0..<4 { hub.answer("chat_history", page([])) }
        hub.answer("chat_send", sent(1, "id-1", "One"))
        hub.answer("chat_send", sent(2, "id-2", "Two"))
        again.apply(snapshot(lastSeqs: [bakery: 0]))
        try await until("both went") { again.chats[bakery]?.outgoing.isEmpty == true }
        #expect(hub.calls("chat_send").map { $0["clientRequestId"]?.string } == ["id-1", "id-2", "id-1", "id-2"])
        #expect(texts(again) == ["One", "Two"])
        again.settle()
        #expect(launch().chats[bakery]?.outgoing.isEmpty ?? true)
    }

    /// It keeps its place, before what came since, when the app starts again.
    @Test func whatDidNotGoKnowsWhatItCameAfter() async throws {
        let first = launch()
        hub.answer("chat_history", page([message(1), message(2)]))
        hub.answer("chat_history", page([]))
        await first.open(bakery)
        hub.fail("chat_send", HubError(code: "disk_full", message: "The disk is full."))
        #expect(await first.send("One", to: bakery) == "The disk is full.")
        #expect(first.chats[bakery]?.outgoing.first?.failedAfter == 2)
        first.settle()
        #expect(launch().chats[bakery]?.outgoing.first?.failedAfter == 2)
    }

    /// The version before this kept no place for it: it gets one as the app starts, and keeps it.
    @Test func whatDidNotGoBeforeAnUpdateGetsItsPlace() async throws {
        let first = launch()
        hub.answer("chat_history", page([message(1), message(2)]))
        hub.answer("chat_history", page([]))
        await first.open(bakery)
        hub.fail("chat_send", HubError(code: "disk_full", message: "The disk is full."))
        await first.send("One", to: bakery)
        first.settle()
        let kept = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.first { $0.lastPathComponent == "written.json" })
        let paper = try String(contentsOf: kept, encoding: .utf8)
        let before = paper.replacing(/"failedAfter":2,?/, with: "")
        #expect(before != paper)
        try before.write(to: kept, atomically: true, encoding: .utf8)

        let updated = launch()
        #expect(updated.chats[bakery]?.outgoing.first?.failure == "The disk is full.")
        #expect(updated.chats[bakery]?.outgoing.first?.failedAfter == 2)
        updated.settle()
        #expect(try String(contentsOf: kept, encoding: .utf8).contains(#""failedAfter":2"#))
    }

    private func question(_ seq: Int) -> String {
        message(seq, "lead", "Which oven?", more: #","parts":[{"start":0,"end":11,"block":{"v":1,"kind":"ask","question":"Which oven?","options":["Left","Right"]}}]"#)
    }

    @Test(arguments: [true, false]) func whatWasSaidOfflineAnswersNoQuestionThatCameMeanwhile(open: Bool) async throws {
        let first = launch()
        hub.answer("chat_history", page([message(1)]))
        hub.answer("chat_history", page([]))
        await first.open(bakery)
        hub.fail("chat_send", offline)
        #expect(await first.send("Turn it off", to: bakery)?.contains("Not connected") == true)
        first.settle()
        // Its chat may be open or not when the link comes back, and the app started again.
        let workspace = open ? first : launch(ids: "new")
        for _ in 0..<(open ? 2 : 1) {
            hub.answer("chat_history", page([message(1), question(2)]))
            hub.answer("chat_history", page([question(2)]))
        }
        workspace.apply(snapshot(lastSeqs: [bakery: 1]))
        try await until("it is held") { workspace.chats[bakery]?.outgoing.first?.failure != nil }
        #expect(workspace.openAsks(bakery).map(\.messageId) == ["m2"])
        #expect(hub.calls("chat_send").count == 1, "no one said yes to answering it")
        // The person's own tap sends it.
        hub.answer("chat_send", sent(3, "id-1", "Turn it off"))
        await workspace.retry("id-1", to: bakery)
        #expect(hub.calls("chat_send").count == 2)
        #expect(workspace.chats[bakery]?.outgoing.isEmpty == true && workspace.openAsks(bakery).isEmpty)
    }

    /// Sent again from the glasses with the link still down: the pinch was a yes to what was asked by then.
    @Test func whatIsRetriedOfflineFromTheGlassesAnswersNoQuestionThatCameMeanwhile() async throws {
        let workspace = launch()
        hub.answer("chat_history", page([message(1)]))
        hub.answer("chat_history", page([]))
        await workspace.open(bakery)
        hub.fail("chat_send", HubError(code: "failed", message: "The disk is full."))
        _ = await workspace.send("Turn it off", to: bakery)
        hub.fail("chat_send", offline)
        await workspace.retry("id-1", to: bakery, agreed: [])
        #expect(workspace.chats[bakery]?.outgoing.first?.waiting == true)
        for _ in 0..<2 {
            hub.answer("chat_history", page([message(1), question(2)]))
            hub.answer("chat_history", page([question(2)]))
        }
        workspace.apply(snapshot(lastSeqs: [bakery: 1]))
        try await until("it is held") { workspace.chats[bakery]?.outgoing.first?.failure != nil }
        #expect(hub.calls("chat_send").count == 2, "no one said yes to answering it")
    }

    /// Words said offline aren't sent by themselves beside a sign-in or a code asked for since: they may be meant for it.
    @Test func whatWasSaidOfflineGoesPastNoRequestThatCameMeanwhile() async throws {
        let workspace = launch()
        hub.answer("chat_history", page([message(1)]))
        hub.answer("chat_history", page([]))
        await workspace.open(bakery)
        hub.fail("chat_send", offline)
        _ = await workspace.send("Try the other one", to: bakery)
        let code = message(2, "lead", "", more: #","item":{"kind":"secret_request","requestId":"r1","state":"open","name":"beans","text":"To order beans."}"#)
        for _ in 0..<2 {
            hub.answer("chat_history", page([message(1), code]))
            hub.answer("chat_history", page([code]))
        }
        workspace.apply(snapshot(lastSeqs: [bakery: 1]))
        try await until("it is held") { workspace.chats[bakery]?.outgoing.first?.failure != nil }
        #expect(workspace.chats[bakery]?.outgoing.first?.failure == "A request for the fleetd app came in first. Retry sends this as a message.")
        #expect(hub.calls("chat_send").count == 1)
        // The person says yes to it, and the workspace is there.
        hub.answer("chat_send", sent(3, "id-1", "Try the other one"))
        await workspace.retry("id-1", to: bakery, agreed: [])
        #expect(hub.calls("chat_send").count == 2 && workspace.chats[bakery]?.outgoing.isEmpty == true)
    }

    /// A question ending in code, and one only the workspace counts as such.
    @Test(arguments: ["Should the prompt say `Continue?`", "Tell me which oven to use."])
    func whatWasSaidOfflineAnswersNoneInWordsEither(question: String) async throws {
        let workspace = launch()
        hub.answer("chat_history", page([message(1)]))
        hub.answer("chat_history", page([]))
        await workspace.open(bakery)
        hub.fail("chat_send", offline)
        _ = await workspace.send("Turn it off", to: bakery)
        for _ in 0..<2 {
            hub.answer("chat_history", page([message(1), message(2, "lead", question)]))
            hub.answer("chat_history", page([message(2, "lead", question)]))
        }
        workspace.apply(snapshot(lastSeqs: [bakery: 1]))
        try await until("it is held") { workspace.chats[bakery]?.outgoing.first?.failure != nil }
        #expect(hub.calls("chat_send").count == 1, "no one said yes to answering it")
    }

    @Test func whatWasSaidOfflineGoesWhenNothingNewIsAsked() async throws {
        let workspace = launch()
        hub.answer("chat_history", page([question(1)]))
        hub.answer("chat_history", page([question(1)]))
        await workspace.open(bakery)
        // Said yes to: this answers the question that is there.
        hub.fail("chat_send", offline)
        _ = await workspace.send("The left one", to: bakery)
        for _ in 0..<2 {
            hub.answer("chat_history", page([question(1), message(2)]))
            hub.answer("chat_history", page([question(1)]))
        }
        hub.answer("chat_send", sent(3, "id-1", "The left one"))
        workspace.apply(snapshot(lastSeqs: [bakery: 2], needing: [bakery]))
        try await until("it went") { workspace.chats[bakery]?.outgoing.isEmpty == true }
        #expect(texts(workspace).last == "The left one")
    }

    @Test func aMessageCutOffAndEchoedIsThereOnce() async throws {
        let workspace = launch()
        hub.fail("chat_send", HubError(code: "disconnected", message: "The connection dropped."))
        _ = await workspace.send("One", to: bakery)
        // The workspace had it: its event says so, and nothing is sent again.
        workspace.apply(arrives(message(1, "human", "One", more: #","clientRequestId":"key_1:id-1""#)))
        #expect(workspace.chats[bakery]?.outgoing.isEmpty == true && texts(workspace) == ["One"])
        workspace.apply(snapshot(lastSeqs: [bakery: 1]))
        try await Task.sleep(for: .milliseconds(30))
        #expect(hub.calls("chat_send").count == 1)
    }

    @Test func aSendNeverAnsweredIsAskedAgainOnTheNextConnection() async throws {
        let workspace = launch()
        hub.fail("chat_send", HubError(code: "timeout", message: "The workspace didn't answer."))
        #expect(await workspace.send("One", to: bakery) == "The workspace didn't answer.")
        for _ in 0..<2 { hub.answer("chat_history", page([])) }
        hub.answer("chat_send", sent(1, "id-1", "One"))
        workspace.apply(snapshot(lastSeqs: [bakery: 0]))
        try await until("it went") { workspace.chats[bakery]?.outgoing.isEmpty == true }
        #expect(texts(workspace) == ["One"])
    }

    @Test func aRefusedMessageStaysAcrossLaunchesUntilRetriedOrDeleted() async throws {
        let first = launch()
        hub.fail("chat_send", HubError(code: "failed", message: "The disk is full."))
        hub.fail("chat_send", HubError(code: "failed", message: "The disk is full."))
        _ = await first.send("One", to: bakery)
        _ = await first.send("Two", to: bakery)
        first.settle()
        let again = launch()
        #expect(again.chats[bakery]?.outgoing.map(\.failure) == ["The disk is full.", "The disk is full."])
        again.apply(snapshot(lastSeqs: [bakery: 0]))
        try await Task.sleep(for: .milliseconds(30))
        #expect(hub.calls("chat_send").count == 2, "a refusal isn't repeated by itself")
        hub.answer("chat_send", sent(1, "id-1", "One"))
        await again.retry("id-1", to: bakery)
        again.discard("id-2", from: bakery)
        again.settle()
        #expect(launch().chats[bakery]?.outgoing.isEmpty ?? true)
    }

    @Test func retryingTwiceSendsOnce() async throws {
        let workspace = launch()
        hub.fail("chat_send", HubError(code: "failed", message: "The disk is full."))
        _ = await workspace.send("One", to: bakery)
        hub.answer("chat_send", sent(1, "id-1", "One"))
        async let a: Void = workspace.retry("id-1", to: bakery)
        async let b: Void = workspace.retry("id-1", to: bakery)
        _ = await (a, b)
        #expect(hub.calls("chat_send").count == 2)
        #expect(workspace.chats[bakery]?.outgoing.isEmpty == true)
    }

    @Test func severalPhotosGoWithOneMessageAndTheTakenOnesArentUploadedAgain() async throws {
        let workspace = launch()
        let photos = (1...3).map { Photo(jpeg: Data([UInt8($0)])) }
        hub.answer("attachment_put", #"{"attachmentId":"a1","bytes":1}"#)
        hub.fail("attachment_put", HubError(code: "disconnected", message: "The connection dropped."))
        workspace.send(Draft(photos: photos), to: bakery)
        try await until("the link dropped") { workspace.chats[bakery]?.outgoing.first?.waiting == true }
        hub.answer("attachment_put", #"{"attachmentId":"a2","bytes":1}"#)
        hub.answer("attachment_put", #"{"attachmentId":"a3","bytes":1}"#)
        hub.answer("chat_send", sent(1, "id-1", ""))
        workspace.apply(snapshot(lastSeqs: [bakery: 0]))
        try await until("it went") { workspace.chats[bakery]?.outgoing.isEmpty == true }
        #expect(hub.calls("chat_send").first?["attachments"] == .array([.string("a1"), .string("a2"), .string("a3")]))
    }
}
