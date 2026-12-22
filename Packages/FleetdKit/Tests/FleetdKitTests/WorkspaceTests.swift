import Foundation
import Testing
@testable import FleetdKit

/// The hub's calls, answered by the test: each call is recorded with its input as sent.
final class FakeHub: HubCalling, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [(tool: String, input: JSONValue)] = []
    private var answers: [String: [Result<JSONValue, HubError>]] = [:]
    private var during: [String: [(@Sendable () async -> Void)?]] = [:]
    private(set) var watching: [ProjectRef?] = []
    private(set) var resyncs = 0

    /// The next call of `tool` answers this (JSON text, or an error).
    /// `meanwhile` runs while that call is on its way, before it answers: what arrives live in between.
    func answer(_ tool: String, _ json: String, meanwhile: (@Sendable () async -> Void)? = nil) {
        let value = try! JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        lock.withLock {
            answers[tool, default: []].append(.success(value))
            during[tool, default: []].append(meanwhile)
        }
    }

    func answer(_ tool: String, data: Data) {
        let value = try! JSONDecoder().decode(JSONValue.self, from: data)
        lock.withLock { answers[tool, default: []].append(.success(value)) }
    }

    func fail(_ tool: String, _ error: HubError) {
        lock.withLock {
            answers[tool, default: []].append(.failure(error))
            during[tool, default: []].append(nil)
        }
    }

    func calls(_ tool: String) -> [JSONValue] {
        lock.withLock { recorded.filter { $0.tool == tool }.map(\.input) }
    }

    func call(_ tool: String, _ input: JSONValue, timeout: Duration) async -> Result<JSONValue, HubError> {
        let meanwhile: (@Sendable () async -> Void)? = lock.withLock {
            guard var queue = during[tool], !queue.isEmpty else { return nil }
            let next = queue.removeFirst()
            during[tool] = queue
            return next
        }
        await meanwhile?()
        return lock.withLock {
            recorded.append((tool, input))
            guard var queue = answers[tool], !queue.isEmpty else {
                return .failure(HubError(code: "unexpected", message: "The test didn't expect \(tool)."))
            }
            let next = queue.removeFirst()
            answers[tool] = queue
            return next
        }
    }

    func watchChat(_ project: ProjectRef?) async { lock.withLock { watching.append(project) } }
    func resync() async { lock.withLock { resyncs += 1 } }
}

private let inventory = ProjectRef(machineId: "devbox", projectId: "inventory")
private let paired = PairedWorkspace(hub: "http://devbox:4790", key: "fld_example_key", hubName: "Acme")

/// A JSON object as text, for inputs compared field by field.
private func json(_ text: String) -> JSONValue {
    try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
}

@MainActor
private func ids() -> () -> String {
    var n = 0
    return { n += 1; return "id-\(n)" }
}

@MainActor @Suite struct WorkspaceTests {
    let hub = FakeHub()
    let workspace: Workspace

    init() throws {
        workspace = Workspace(paired: paired, hub: hub, newId: ids())
        workspace.apply(.snapshot(try JSONDecoder().decode(FleetSnapshot.self, from: fixture("snapshot"))))
    }

    /// Opens inventory's chat on the fixture page.
    func openInventory() async throws {
        hub.answer("chat_history", data: try fixture("chat_history"))
        await workspace.open(inventory)
    }

    @Test func listsTheBotsNewestFirstWithoutTheArchived() {
        #expect(workspace.loaded)
        #expect(workspace.bots.map(\.title) == ["Inventory", "Docs", "Payments"])
        #expect(workspace.bots.map(\.activity) == [.needsYou, .working, .idle])
        #expect(workspace.bots[0].statusLine == "Waiting on your approval to deploy")
        #expect(workspace.bots[2].color == "a-newer-colour")
    }

    @Test func updatesABotsStateFromTheEventStream() {
        let docs = ProjectRef(machineId: "devbox", projectId: "docs")
        workspace.apply(.event(event(seq: 50, type: "chat.waiting", data: #"{"projectRef":{"machineId":"devbox","projectId":"docs"},"lastSeq":9,"lastMessageAt":"2026-10-29T08:00:00Z","leadWorking":false,"needsYou":true}"#)))
        #expect(workspace.bot(docs)?.activity == .needsYou)
        // Its new message moved it to the top.
        #expect(workspace.bots.first?.ref == docs)
    }

    @Test func opensAChatAndWatchesIt() async throws {
        try await openInventory()
        #expect(hub.watching == [inventory])
        // The newest page, then what waits on a person however far back.
        #expect(hub.calls("chat_history") == [
            json(#"{"projectRef":{"machineId":"devbox","projectId":"inventory"},"limit":60}"#),
            json(#"{"projectRef":{"machineId":"devbox","projectId":"inventory"},"limit":50,"waiting":true}"#),
        ])
        let log = try #require(workspace.chats[inventory])
        #expect(!log.loading)
        #expect(log.messages.count == 7)
    }

    @Test func findsTheOpenAsksOldestFirst() async throws {
        try await openInventory()
        let asks = workspace.openAsks(inventory)
        #expect(asks.map(\.id) == ["m2#1", "m5#0", "m6#0"])
        #expect(asks[0].options == ["Lean", "Full", "Full, run 3 at a time"])
        #expect(asks[1].options == ["Approve", "Deny"])
        guard case .approval(let approval) = asks[2].kind else { Issue.record("no approval"); return }
        #expect(approval.requestId == "Q7")
    }

    @Test func answersAQuestionAsAReplyToItsBubble() async throws {
        try await openInventory()
        let ask = try #require(workspace.openAsks(inventory).first)
        hub.answer("chat_send", #"{"message":{"messageId":"m8","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":8,"author":"human","state":"final","text":"Lean","createdAt":"2026-10-28T12:10:00Z","clientRequestId":"id-1","replyTo":{"messageId":"m2","part":1},"person":{"personId":"p1","name":"Sam"}}}"#)
        try await workspace.answer(ask, with: "Lean")
        #expect(hub.calls("chat_send") == [json(#"{"projectRef":{"machineId":"devbox","projectId":"inventory"},"text":"Lean","clientRequestId":"id-1","replyTo":{"messageId":"m2","part":1},"tz":"\#(TimeZone.current.identifier)"}"#)])
        // Answered: the card closes, the others stay.
        #expect(workspace.openAsks(inventory).map(\.id) == ["m5#0", "m6#0"])
    }

    @Test func tellsATeammatesAskFromOnesOwn() async throws {
        hub.answer("hub_info", #"{"me":{"personId":"p1","name":"Sam","role":"admin"},"protocol":1}"#)
        await workspace.readMe()
        try await openInventory()
        let asks = workspace.openAsks(inventory)
        // The deploy question is Kim's: it stays open, but not for Sam to answer.
        #expect(asks.map(\.id) == ["m2#1", "m5#0", "m6#0"])
        #expect(asks.map { $0.isFor(workspace.me) } == [true, false, true])
        #expect(asks[1].for?.name == "Kim")
        await #expect(throws: HubError(code: "not_yours", message: "This one is for Kim to answer.")) {
            try await workspace.answer(asks[1], with: "Approve")
        }
        #expect(hub.calls("chat_send").isEmpty)
    }

    @Test func anAskForSomeoneIsNoOnesUntilWhoYouAreIsKnown() async throws {
        // hub_info hasn't answered: only the asks that name no one can be answered.
        try await openInventory()
        #expect(workspace.openAsks(inventory).map { $0.isFor(workspace.me) } == [true, false, true])
    }

    @Test func readsWaitingPagesBackUntilTheHubHasNoMore() async throws {
        let teammates = (40..<90).map { seq in #"{"messageId":"w\#(seq)","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":\#(seq),"author":"lead","state":"final","text":"?","createdAt":"2026-10-28T12:00:00Z","parts":[{"start":0,"end":1,"block":{"v":1,"kind":"ask","question":"Ship it?"}}],"for":{"personId":"p2","name":"Kim"}}"# }
        let mine = #"{"messageId":"m6","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":7,"author":"lead","state":"final","text":"","createdAt":"2026-10-28T12:00:00Z","item":{"kind":"command_approval","requestId":"Q7","machineId":"devbox","state":"open","gated":{"argv":["./deploy.sh"],"class":"prod_write","reason":"Deploy","timeoutSec":600}}}"#
        let state = #""state":{"projectRef":{"machineId":"devbox","projectId":"inventory"},"lastSeq":200,"leadWorking":false,"needsYou":true}"#
        hub.answer("hub_info", #"{"me":{"personId":"p1","name":"Sam"}}"#)
        await workspace.readMe()
        hub.answer("chat_history", #"{"messages":[],"moreBefore":true,\#(state)}"#)
        hub.answer("chat_history", #"{"messages":[\#(teammates.joined(separator: ","))],"moreBefore":true,\#(state)}"#)
        hub.answer("chat_history", #"{"messages":[\#(mine)],"moreBefore":false,\#(state)}"#)
        await workspace.open(inventory)
        #expect(hub.calls("chat_history").last?["before"] == .number(40))
        #expect(workspace.openAsks(inventory).filter { $0.isFor(workspace.me) }.map(\.id) == ["m6#0"])
    }

    @Test func keepsWhatArrivedLiveWhileTheWaitingPageLoaded() async throws {
        let streaming = #"{"messageId":"m9","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":9,"author":"lead","state":"streaming","text":"Work","createdAt":"2026-10-28T12:20:00Z"}"#
        let final = #"{"messageId":"m9","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":9,"author":"lead","state":"final","text":"Working on it now.","createdAt":"2026-10-28T12:20:00Z"}"#
        let state = #""state":{"projectRef":{"machineId":"devbox","projectId":"inventory"},"lastSeq":9,"leadWorking":true,"needsYou":false}"#
        let workspace = workspace
        let finished = HubEvent.test(seq: 70, type: "chat.message", data: #"{"projectRef":{"machineId":"devbox","projectId":"inventory"},"messageId":"m9","seq":9,"author":"lead","state":"final","message":\#(final)}"#)
        hub.answer("chat_history", #"{"messages":[\#(streaming)],"moreBefore":false,\#(state)}"#)
        // The reply finishes while the waiting page is on its way.
        hub.answer("chat_history", #"{"messages":[],"moreBefore":false,\#(state)}"#, meanwhile: { await MainActor.run { workspace.apply(.event(finished)) } })
        await workspace.open(inventory)
        #expect(workspace.chats[inventory]?.messages.last?.text == "Working on it now.")
        #expect(workspace.chats[inventory]?.messages.last?.isFinal == true)
    }

    @Test func aBotWaitingOnlyOnATeammateDoesntWaitOnYou() async throws {
        hub.answer("hub_info", #"{"me":{"personId":"p1","name":"Sam"}}"#)
        await workspace.readMe()
        let docs = ProjectRef(machineId: "devbox", projectId: "docs")
        workspace.apply(.event(event(seq: 50, type: "chat.waiting", data: #"{"projectRef":{"machineId":"devbox","projectId":"docs"},"lastSeq":9,"leadWorking":false,"needsYou":true,"needsYouFor":["p2"]}"#)))
        #expect(workspace.bot(docs)?.activity == .idle)
        workspace.apply(.event(event(seq: 51, type: "chat.waiting", data: #"{"projectRef":{"machineId":"devbox","projectId":"docs"},"lastSeq":10,"leadWorking":false,"needsYou":true,"needsYouFor":["p2","p1"]}"#)))
        #expect(workspace.bot(docs)?.activity == .needsYou)
    }

    @Test func findsAnApprovalOlderThanTheNewestPage() async throws {
        // The newest page holds only the person's latest message; the approval is far back.
        hub.answer("chat_history", #"{"messages":[{"messageId":"m90","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":90,"author":"human","state":"final","text":"Anything else?","createdAt":"2026-10-28T13:00:00Z"}],"moreBefore":true,"state":{"projectRef":{"machineId":"devbox","projectId":"inventory"},"lastSeq":90,"leadWorking":false,"needsYou":true,"openItems":[{"kind":"command_approval","messageId":"m6"}]}}"#)
        hub.answer("chat_history", #"{"messages":[{"messageId":"m6","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":7,"author":"lead","state":"final","text":"","createdAt":"2026-10-28T12:00:00Z","item":{"kind":"command_approval","requestId":"Q7","machineId":"devbox","state":"open","gated":{"argv":["./deploy.sh","--prod"],"class":"prod_write","reason":"Deploy the stock changes","timeoutSec":600}}}],"moreBefore":false,"state":{"projectRef":{"machineId":"devbox","projectId":"inventory"},"lastSeq":90,"leadWorking":false,"needsYou":true}}"#)
        await workspace.open(inventory)
        #expect(workspace.openAsks(inventory).map(\.id) == ["m6#0"])
        // Answered elsewhere: its new state arrives live and closes it.
        let closed = #"{"messageId":"m6","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":7,"author":"lead","state":"final","text":"","createdAt":"2026-10-28T12:00:00Z","item":{"kind":"command_approval","requestId":"Q7","machineId":"devbox","state":"denied"}}"#
        workspace.apply(.event(event(seq: 70, type: "chat.message", data: #"{"projectRef":{"machineId":"devbox","projectId":"inventory"},"messageId":"m6","seq":7,"author":"lead","state":"final","message":\#(closed)}"#)))
        #expect(workspace.openAsks(inventory).isEmpty)
    }

    /// The hub leaves a finished code request or import out of its pages: one this phone still holds goes once what
    /// waits is read, and one that comes during the read stays.
    @Test(arguments: [
        #""item":{"kind":"secret_request","state":"open","secureInput":{"signIn":{"fields":["otp"]}}}"#,
        #""vaultImport":{"state":"open","items":[]}"#,
    ]) func aCodeFinishedWhileOfflineIsGone(asked: String) async throws {
        func request(_ seq: Int) -> String {
            #"{"messageId":"m\#(seq)","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":\#(seq),"author":"lead","state":"final","text":"","createdAt":"2026-10-28T12:00:00Z",\#(asked)}"#
        }
        func page(_ messages: String) -> String {
            #"{"messages":[\#(messages)],"moreBefore":false,"state":{"projectRef":{"machineId":"devbox","projectId":"inventory"},"lastSeq":1,"leadWorking":false,"needsYou":false}}"#
        }
        let workspace = workspace
        for _ in 0..<2 { hub.answer("chat_history", page(request(1))) }
        await workspace.open(inventory)
        #expect(workspace.chats[inventory]?.handoffs.map(\.messageId) == ["m1"])
        await workspace.close(inventory)

        let new = HubEvent.test(seq: 70, type: "chat.message", data: #"{"projectRef":{"machineId":"devbox","projectId":"inventory"},"messageId":"m2","seq":2,"author":"lead","state":"final","message":\#(request(2))}"#)
        hub.answer("chat_history", page(""))
        hub.answer("chat_history", page(""), meanwhile: { await MainActor.run { workspace.apply(.event(new)) } })
        await workspace.open(inventory)
        #expect(workspace.chats[inventory]?.handoffs.map(\.messageId) == ["m2"])
    }

    @Test func theHubsCopyOfASendSettlesItEvenAfterItFailed() async throws {
        try await openInventory()
        // The link dropped after the hub took it: the call failed here.
        hub.fail("chat_send", HubError(code: "disconnected", message: "The connection to the workspace dropped."))
        await workspace.send("Status?", to: inventory)
        #expect(workspace.chats[inventory]?.outgoing.count == 1)
        // Back: the hub's copy carries the id under this device's key.
        let echo = #"{"messageId":"m8","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":8,"author":"human","state":"final","text":"Status?","createdAt":"2026-10-28T12:10:00Z","clientRequestId":"key_abc:id-1"}"#
        hub.answer("chat_history", #"{"messages":[\#(echo)],"moreBefore":true,"state":{"projectRef":{"machineId":"devbox","projectId":"inventory"},"lastSeq":8,"leadWorking":true,"needsYou":false}}"#)
        await workspace.open(inventory)
        let log = try #require(workspace.chats[inventory])
        #expect(log.outgoing.isEmpty)
        #expect(log.messages.filter { $0.text == "Status?" }.count == 1)
    }

    @Test func readsABotsOpenAsksFreshWithoutOpeningItsChat() async throws {
        // Only the approval still waits: the question that came with it was answered elsewhere meanwhile.
        hub.answer("chat_history", #"{"messages":[{"messageId":"m6","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":7,"author":"lead","state":"final","text":"","createdAt":"2026-10-28T12:00:00Z","item":{"kind":"command_approval","requestId":"Q7","machineId":"devbox","state":"open","gated":{"argv":["./deploy.sh","--prod"],"class":"prod_write","reason":"Deploy the stock changes","timeoutSec":600}}}],"moreBefore":false,"state":{"projectRef":{"machineId":"devbox","projectId":"inventory"},"lastSeq":90,"leadWorking":false,"needsYou":true}}"#)
        let asks = OpenAsks.find(in: try #require(await workspace.readWaiting(inventory)))
        #expect(asks.map(\.id) == ["m6#0"])
        #expect(hub.calls("chat_history").first?["waiting"] == .bool(true))
        // The chat stays as it was: not opened, not watched.
        #expect(workspace.chats[inventory] == nil)
        #expect(hub.watching.isEmpty)
    }

    /// What waits on the person comes only from what is known now: never from a read the chat has moved past, and
    /// never "nothing" from what couldn't be read.
    @Test func whatWaitsOnMeIsOnlyWhatIsKnownNow() async throws {
        try await openInventory()
        let me = "p1"
        let page = try #require(workspace.chats[inventory])  // Its waiting read failed: the page alone.
        var whole = page
        whole.waitingRead = true
        var loading = page
        loading.loading = true
        // Kim's ask (m5) isn't this person's.
        let all = whole.openAsks
        let asks = all.filter { $0.isFor(me) }
        #expect(asks.map(\.id) == ["m2#1", "m6#0"])
        let now = try #require(workspace.bot(inventory)?.chat)
        let before = ProjectChatState(projectRef: inventory, lastSeq: now.lastSeq - 1, needsYou: true)

        struct Row {
            let name: String
            let watched: ProjectRef?
            let chats: [ProjectRef: ChatLog]
            let read: WaitingOnMe.Read?
            let asks: [String]
            let checking: Bool
            /// The bot's message revision now: a read is made at 0.
            var revision = 0
        }
        let rows = [
            Row(name: "an unopened bot's asks, read at its state, wait", watched: nil, chats: [:], read: .init(state: now, asks: all), asks: ["m2#1", "m6#0"], checking: false),
            Row(name: "every ask waits, oldest first, not only the newest", watched: nil, chats: [:], read: .init(state: now, asks: [asks[1], asks[0]]), asks: ["m2#1", "m6#0"], checking: false),
            Row(name: "a read from before the chat changed tells nothing", watched: nil, chats: [:], read: .init(state: before, asks: asks), asks: [], checking: true),
            Row(name: "a failed read is unknown, not closed", watched: nil, chats: [:], read: .init(state: now, asks: nil), asks: [], checking: true),
            Row(name: "no read yet is unknown", watched: nil, chats: [:], read: nil, asks: [], checking: true),
            Row(name: "the chat on screen still loading is unknown", watched: inventory, chats: [inventory: loading], read: nil, asks: [], checking: true),
            Row(name: "the page alone, without what waits behind it, is unknown", watched: inventory, chats: [inventory: page], read: nil, asks: [], checking: true),
            Row(name: "until it loads, a read at its state stands", watched: inventory, chats: [inventory: loading], read: .init(state: now, asks: [asks[1]]), asks: ["m6#0"], checking: false),
            Row(name: "the chat on screen, read whole, is the truth", watched: inventory, chats: [inventory: whole], read: .init(state: now, asks: []), asks: ["m2#1", "m6#0"], checking: false),
            Row(name: "a loaded chat not on screen isn't kept live", watched: nil, chats: [inventory: whole], read: .init(state: now, asks: [asks[0]]), asks: ["m2#1"], checking: false),
            Row(name: "a read from before a message changed tells nothing, though the chat state didn't move", watched: nil, chats: [:], read: .init(state: now, asks: asks), asks: [], checking: true, revision: 1),
            Row(name: "an answer on the page outdates the read while what waits behind it is unread", watched: inventory, chats: [inventory: page], read: .init(state: now, asks: asks), asks: [], checking: true, revision: 1),
        ]
        for row in rows {
            let reads = row.read.map { [inventory: $0] } ?? [:]
            let waiting = WaitingOnMe.derive(bots: workspace.bots, chats: row.chats, reads: reads, revisions: [inventory: row.revision], me: me, watched: row.watched)
            #expect(waiting.asks.map(\.id) == row.asks, "\(row.name)")
            #expect(waiting.checking == (row.checking ? [inventory] : []), "\(row.name)")
            #expect(waiting.more == max(0, row.asks.count - 1), "\(row.name)")
        }
    }

    /// A question without buttons waits until it is answered: by a reply to it, or anything the person it is for writes.
    @Test func aQuestionInWordsWaitsUntilItIsAnswered() throws {
        func message(_ id: String, _ seq: Int, _ fields: String) throws -> ChatMessage {
            try JSONDecoder().decode(ChatMessage.self, from: Data(#"{"messageId":"\#(id)","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":\#(seq),"createdAt":"2026-10-28T12:00:00Z","state":"final",\#(fields)}"#.utf8))
        }
        let marked = try message("q1", 1, #""author":"lead","text":"Say which shelf.","parts":[{"start":0,"end":16,"reply":"ask"}]"#)
        let plain = try message("q2", 2, #""author":"lead","text":"Counted. Ship it?""#)
        let kims = try message("q3", 3, #""author":"lead","text":"And you?","for":{"personId":"p2","name":"Kim"}"#)
        let told = [
            try message("t1", 4, #""author":"lead","text":"See https://example.com/?page=2 for more.""#),
            try message("t2", 5, #""author":"lead","text":"Why? It was slow.","parts":[{"start":0,"end":17,"reply":"info"}]"#),
        ]
        let asked = [marked, plain, kims] + told
        #expect(OpenAsks.inWords(asked).map(\.messageId) == ["q1", "q2", "q3"])
        let reply = try message("h1", 6, #""author":"human","text":"The top one","replyTo":{"messageId":"q1","part":0},"person":{"personId":"p1","name":"Ana"}"#)
        #expect(OpenAsks.inWords(asked + [reply]).map(\.messageId) == ["q2", "q3"])
        let words = try message("h2", 7, #""author":"human","text":"Yes","person":{"personId":"p1","name":"Ana"}"#)
        #expect(OpenAsks.inWords(asked + [words]).map(\.messageId) == ["q3"])

        // Kim's isn't this person's, and nothing waits once the hub says so.
        let bots = workspace.bots
        let state = try #require(workspace.bot(inventory)?.chat)
        let read = WaitingOnMe.Read(state: state, revision: 0, messages: asked)
        #expect(WaitingOnMe.derive(bots: bots, chats: [:], reads: [inventory: read], me: workspace.me, watched: nil).inWords.map(\.messageId) == ["q1", "q2"])
        var log = ChatLog()
        (log.loading, log.waitingRead, log.messages) = (false, true, asked)
        #expect(WaitingOnMe.derive(bots: bots, chats: [inventory: log], reads: [:], me: workspace.me, watched: inventory).inWords.map(\.messageId) == ["q1", "q2"])
        // Until who this person is is known, one addressed to someone may be theirs, in words or with options.
        for chats in [[:], [inventory: log]] {
            let unknown = WaitingOnMe.derive(bots: bots, chats: chats, reads: [inventory: read], me: nil, watched: inventory)
            #expect(unknown.inWords.map(\.messageId) == ["q1", "q2"] && unknown.checking == [inventory])
        }
        let card = OpenAsk(project: inventory, messageId: "q4", part: 0, question: "Ship it?", kind: .question(options: ["Yes"]), for: PersonRef(personId: "p2", name: "Kim"))
        let cards = [inventory: WaitingOnMe.Read(state: state, asks: [card])]
        #expect(WaitingOnMe.derive(bots: bots, chats: [:], reads: cards, me: nil, watched: nil).checking == [inventory])
        #expect(WaitingOnMe.derive(bots: bots, chats: [:], reads: cards, me: "p1", watched: nil).checking.isEmpty)
        var quiet = try #require(workspace.bot(inventory))
        quiet.chat = ProjectChatState(projectRef: inventory, lastSeq: 7, needsYou: false)
        #expect(WaitingOnMe.derive(bots: [quiet], chats: [inventory: log], reads: [:], me: workspace.me, watched: inventory).inWords.isEmpty)
    }

    /// What only the fleetd app takes is known from the chat's page, from what waits behind it, and from a read of a bot
    /// whose chat isn't loaded. The chat's own copy wins.
    @Test func openRequestsAreKnownHoweverTheyWereRead() throws {
        func request(_ id: String, _ state: String = "open") throws -> ChatMessage {
            try JSONDecoder().decode(ChatMessage.self, from: Data(#"{"messageId":"\#(id)","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":1,"author":"lead","state":"final","text":"","createdAt":"2026-10-28T12:00:00Z","item":{"kind":"secret_request","state":"\#(state)"}}"#.utf8))
        }
        let state = try #require(workspace.bot(inventory)?.chat)
        let read = WaitingOnMe.Read(state: state, revision: 0, messages: [try request("r1")])
        func known(_ chats: [ProjectRef: ChatLog], revision: Int = 0) -> [String] {
            WaitingOnMe.derive(bots: workspace.bots, chats: chats, reads: [inventory: read], revisions: [inventory: revision], me: workspace.me, watched: nil).requests.map(\.id)
        }
        #expect(known([:]) == ["r1"])
        // Something was written there since: it may still be open, whatever the chat state says, until read again.
        #expect(known([:], revision: 1) == ["r1"])
        var log = ChatLog()
        log.waiting = [try request("r2")]
        log.messages = [try request("r3")]
        #expect(known([inventory: log]) == ["r1", "r2", "r3"])
        log.messages = [try request("r1", "withdrawn"), try request("r2", "withdrawn")]
        #expect(known([inventory: log]).isEmpty)
        // Gone from the chat, which was read since: an older read doesn't bring it back.
        (log.messages, log.waiting, log.waitingRead) = ([], [], true)
        #expect(known([inventory: log], revision: 1).isEmpty)
    }

    /// One the chat state lists counts, though its message was never read: a teammate's too, without its title. An
    /// approval or a held memory line isn't one, and the chat's own copy tells when it closed.
    @Test func aRequestOnlyTheChatStateListsIsKnown() throws {
        func item(_ kind: String, _ id: String) -> ChatOpenItem { ChatOpenItem(kind: kind, messageId: id) }
        func message(_ state: String) throws -> ChatMessage {
            try JSONDecoder().decode(ChatMessage.self, from: Data(#"{"messageId":"r1","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":1,"author":"lead","state":"final","text":"","createdAt":"2026-10-28T12:00:00Z","item":{"kind":"secret_request","state":"\#(state)"}}"#.utf8))
        }
        var bot = try #require(workspace.bot(inventory))
        bot.chat = ProjectChatState(projectRef: inventory, lastSeq: 7, needsYou: true, openItems: [item("command_approval", "a1"), item("secret_request", "r1"), item("memory_hold", "h1"), item("newer_kind", "r2")], needsYouFor: ["p2"])
        func known(_ messages: [ChatMessage]) -> [WaitingOnMe.Request] {
            var log = ChatLog()
            log.messages = messages
            return WaitingOnMe.derive(bots: [bot], chats: messages.isEmpty ? [:] : [inventory: log], reads: [:], me: "p1", watched: nil).requests
        }
        #expect(known([]) == [.init(id: "r1", project: inventory, title: nil), .init(id: "r2", project: inventory, title: nil)])
        #expect(known([try message("open")]) == [.init(id: "r1", project: inventory, title: "Secret needed"), .init(id: "r2", project: inventory, title: nil)])
        #expect(known([try message("withdrawn")]).map(\.id) == ["r2"])
    }

    /// Any change to a bot's messages counts, open chat or not: a dismissal needn't move its chat state.
    @Test func everyMessageChangeMovesTheBotsRevision() async throws {
        #expect(workspace.revisions[inventory] == nil)
        let dismissed = #"{"messageId":"m2","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":2,"author":"lead","state":"final","text":"?","createdAt":"2026-10-28T10:00:00Z"}"#
        workspace.apply(.event(event(seq: 70, type: "chat.message", data: #"{"projectRef":{"machineId":"devbox","projectId":"inventory"},"messageId":"m2","seq":2,"author":"lead","state":"final","message":\#(dismissed)}"#)))
        // Too big for the event: still a change.
        workspace.apply(.event(event(seq: 71, type: "chat.message", data: #"{"projectRef":{"machineId":"devbox","projectId":"inventory"},"messageId":"m3","seq":3,"author":"human","state":"final"}"#)))
        #expect(workspace.revisions[inventory] == 2)
    }

    @Test func aSendReportsItsOwnOutcomeNotAnOlderFailure() async throws {
        try await openInventory()
        hub.fail("chat_send", HubError(code: "failed", message: "The disk is full."))
        #expect(await workspace.send("Status?", to: inventory) == "The disk is full.")
        hub.answer("chat_send", #"{"message":{"messageId":"m9","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":9,"author":"human","state":"final","text":"Hello","createdAt":"2026-10-28T12:11:00Z"}}"#)
        // The older failure stays to retry, and isn't this send's outcome.
        #expect(await workspace.send("Hello", to: inventory) == nil)
        #expect(workspace.chats[inventory]?.outgoing.map(\.text) == ["Status?"])
    }

    @Test func aLiveEchoSettlesASendBeforeItsResult() async throws {
        try await openInventory()
        hub.fail("chat_send", HubError(code: "disconnected", message: "The connection to the workspace dropped."))
        await workspace.send("Status?", to: inventory)
        let echo = #"{"messageId":"m8","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":8,"author":"human","state":"final","text":"Status?","createdAt":"2026-10-28T12:10:00Z","clientRequestId":"key_abc:id-1"}"#
        workspace.apply(.event(event(seq: 63, type: "chat.message", data: #"{"projectRef":{"machineId":"devbox","projectId":"inventory"},"messageId":"m8","seq":8,"author":"human","state":"final","message":\#(echo)}"#)))
        #expect(workspace.chats[inventory]?.outgoing.isEmpty == true)
    }

    @Test func theLeadsReplyEndsWhyItWaited() async throws {
        try await openInventory()
        hub.answer("chat_send", #"{"message":{"messageId":"m8","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":8,"author":"human","state":"final","text":"Status?","createdAt":"2026-10-28T12:10:00Z","clientRequestId":"key_abc:id-1"},"leadWaiting":"The lead's machine is offline."}"#)
        await workspace.send("Status?", to: inventory)
        #expect(workspace.chats[inventory]?.leadWaiting == "The lead's machine is offline.")
        let reply = #"{"messageId":"m9","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":9,"author":"lead","state":"final","text":"lab-ok","createdAt":"2026-10-28T12:21:00Z"}"#
        workspace.apply(.event(event(seq: 64, type: "chat.message", data: #"{"projectRef":{"machineId":"devbox","projectId":"inventory"},"messageId":"m9","seq":9,"author":"lead","state":"final","message":\#(reply)}"#)))
        #expect(workspace.chats[inventory]?.leadWaiting == nil)
    }

    @Test func aMessageWaitingOnAComputerSaysWhich() {
        var log = ChatLog()
        log.messages = [ChatMessage(messageId: "m1", projectRef: inventory, seq: 1, author: "human", text: "Hi", createdAt: "2026-10-28T12:10:00Z", waitingOn: "devbox")]
        #expect(log.leadWaiting == "Waiting for devbox to come back online.")
    }

    @Test func aMessageNotReplyingClosesOnlyTheAsksItsWriterOwns() {
        let ask = #"{"messageId":"a1","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":1,"author":"lead","state":"final","text":"?","createdAt":"2026-10-28T10:00:00Z","parts":[{"start":0,"end":1,"block":{"v":1,"kind":"ask","question":"Ship it?"}}],"for":{"personId":"p2","name":"Kim"}}"#
        let open = #"{"messageId":"a2","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":2,"author":"lead","state":"final","text":"?","createdAt":"2026-10-28T10:00:00Z","parts":[{"start":0,"end":1,"block":{"v":1,"kind":"ask","question":"Lunch?","options":["Yes","No"]}}]}"#
        let other = #"{"messageId":"h1","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":3,"author":"human","state":"final","text":"Something else","createdAt":"2026-10-28T10:01:00Z","person":{"personId":"p1","name":"Sam"}}"#
        let messages = [ask, open, other].map { try! JSONDecoder().decode(ChatMessage.self, from: Data($0.utf8)) }
        #expect(OpenAsks.find(in: messages).map(\.messageId) == ["a1"])
    }

    @Test func approvesAndDeniesWithTheRequestId() async throws {
        try await openInventory()
        let approval = try #require(workspace.openAsks(inventory).last)
        hub.answer("approval_answer", #"{"request":{}}"#)
        hub.answer("approval_answer", #"{"request":{}}"#)
        try await workspace.answer(approval, with: "Approve")
        try await workspace.answer(approval, with: "Deny")
        #expect(hub.calls("approval_answer") == [json(#"{"requestId":"Q7","decision":"approve"}"#), json(#"{"requestId":"Q7","decision":"deny"}"#)])
    }

    @Test func passesOnTheHubsRefusalOfAnAnswer() async throws {
        try await openInventory()
        let approval = try #require(workspace.openAsks(inventory).last)
        hub.fail("approval_answer", HubError(code: "already_answered", message: "Kim already approved it."))
        await #expect(throws: HubError(code: "already_answered", message: "Kim already approved it.")) {
            try await workspace.answer(approval, with: "Approve")
        }
    }

    @Test func showsASentMessageAtOnceAndKeepsAFailureToRetry() async throws {
        try await openInventory()
        hub.fail("chat_send", HubError(code: "failed", message: "The disk is full."))
        await workspace.send("Status?", to: inventory)
        #expect(workspace.chats[inventory]?.outgoing.map(\.text) == ["Status?"])
        #expect(workspace.chats[inventory]?.outgoing.first?.failure == "The disk is full.")
        hub.answer("chat_send", #"{"message":{"messageId":"m8","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":8,"author":"human","state":"final","text":"Status?","createdAt":"2026-10-28T12:10:00Z","clientRequestId":"id-1"},"leadWaiting":"The lead's machine is offline."}"#)
        await workspace.retry("id-1", to: inventory)
        let log = try #require(workspace.chats[inventory])
        #expect(log.outgoing.isEmpty)
        #expect(log.messages.last?.messageId == "m8")
        #expect(log.leadWaiting == "The lead's machine is offline.")
        // The same request id both times: the hub keeps one copy.
        #expect(hub.calls("chat_send").map { $0["clientRequestId"] } == [.string("id-1"), .string("id-1")])
    }

    @Test func uploadsAPhotoInPiecesThenSendsIt() async throws {
        try await openInventory()
        let bytes = Data((0..<(attachmentPartBytes * 2 + 1000)).map { UInt8($0 % 251) })
        hub.answer("attachment_part", #"{"uploadId":"u1","bytes":524288}"#)
        hub.answer("attachment_part", #"{"uploadId":"u1","bytes":1048576}"#)
        hub.answer("attachment_put", #"{"attachmentId":"att9","bytes":1049576,"sha256":"00"}"#)
        hub.answer("chat_send", #"{"message":{"messageId":"m8","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":8,"author":"human","state":"final","text":"","createdAt":"2026-10-28T12:10:00Z","clientRequestId":"id-1","attachments":[{"attachmentId":"att9","name":"Photo.jpg","mime":"image/jpeg","bytes":1049576}]}}"#)
        await workspace.send("", photo: Photo(jpeg: bytes), to: inventory)
        let parts = hub.calls("attachment_part")
        #expect(parts.count == 2)
        #expect(parts[0]["uploadId"] == nil && parts[0]["offset"] == nil)
        #expect(parts[1]["uploadId"] == .string("u1") && parts[1]["offset"] == .number(Double(attachmentPartBytes)))
        let put = try #require(hub.calls("attachment_put").first)
        #expect(put["uploadId"] == .string("u1"))
        #expect(put["mime"] == .string("image/jpeg"))
        // Every byte went, in order.
        let sent = (parts + [put]).compactMap { $0["dataB64"]?.string.flatMap { Data(base64Encoded: $0) } }.reduce(Data(), +)
        #expect(sent == bytes)
        #expect(hub.calls("chat_send").first?["attachments"] == .array([.string("att9")]))
        #expect(workspace.chats[inventory]?.outgoing.isEmpty == true)
    }

    @Test func appendsStreamedWordsCountingUTF16() async throws {
        try await openInventory()
        let streaming = #"{"messageId":"m9","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":9,"author":"lead","state":"streaming","text":"On it 🚀","createdAt":"2026-10-28T12:20:00Z"}"#
        workspace.apply(.event(event(seq: 60, type: "chat.message", data: #"{"projectRef":{"machineId":"devbox","projectId":"inventory"},"messageId":"m9","seq":9,"author":"lead","state":"streaming","message":\#(streaming)}"#)))
        // "On it 🚀" is 8 UTF-16 units, though 7 characters.
        workspace.apply(.chatDelta(ChatDelta(projectRef: inventory, messageId: "m9", offset: 8, append: " now.", seq: 9)))
        // A frame already applied is skipped.
        workspace.apply(.chatDelta(ChatDelta(projectRef: inventory, messageId: "m9", offset: 3, append: "it", seq: 9)))
        #expect(workspace.chats[inventory]?.messages.last?.text == "On it 🚀 now.")
    }

    @Test func announcesEachLiveLeadReplyOnce() async throws {
        try await openInventory()
        var heard: [String] = []
        workspace.onLeadMessage = { bot, message in heard.append("\(bot.title): \(message.text)") }
        let reply = #"{"messageId":"m10","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":10,"author":"lead","state":"final","text":"lab-ok","createdAt":"2026-10-28T12:21:00Z"}"#
        let data = #"{"projectRef":{"machineId":"devbox","projectId":"inventory"},"messageId":"m10","seq":10,"author":"lead","state":"final","message":\#(reply)}"#
        workspace.apply(.event(event(seq: 61, type: "chat.message", data: data)))
        workspace.apply(.event(event(seq: 62, type: "chat.message", data: data)))
        #expect(heard == ["Inventory: lab-ok"])
        #expect(workspace.chats[inventory]?.messages.last?.text == "lab-ok")
    }

    @Test func neverAnnouncesWhatWasReadFromHistory() async throws {
        var heard = 0
        workspace.onLeadMessage = { _, _ in heard += 1 }
        try await openInventory()
        #expect(heard == 0)
    }

    private func event(seq: Int, type: String, data: String) -> HubEvent {
        HubEvent.test(seq: seq, type: type, data: data)
    }
}

extension HubEvent {
    static func test(seq: Int, type: String, data: String) -> HubEvent {
        let json = #"{"seq":\#(seq),"type":"\#(type)","at":"2026-10-28T12:00:00Z","data":\#(data)}"#
        return try! JSONDecoder().decode(HubEvent.self, from: Data(json.utf8))
    }
}
