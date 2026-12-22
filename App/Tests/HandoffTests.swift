import FleetdKit
import Foundation
import SwiftUI
import Testing
@testable import FleetdGlasses

/// A sign-in, a code or an import only the fleetd app may take: shown with where to finish it, on the glasses too, and
/// nothing said to them answers it: it goes as a message, only after a yes that is told so. With no request known, a
/// message with numbers in it, a code maybe, still waits for a yes, and other words go at once.
@MainActor @Suite struct HandoffTests {
    private let inventory = ProjectRef(machineId: "devbox", projectId: "inventory")

    nonisolated private static let asks = [
        (#""text":"","item":{"kind":"secret_request","requestId":"r1","state":"open","text":"","name":"beans","secureInput":{"label":"Code","why":"To order beans. Which code did you get?","site":{"name":"Bean Supply","domain":"beans.example"},"signIn":{"fields":["otp"]}}}"#, "Code for Bean Supply. Finish it in the fleetd app."),
        (#""text":"Import Bean Supply from 1Password?","vaultImport":{"proposalId":"v1","scope":"bot","state":"open","why":"To order beans.","items":[{"kind":"login","title":"Bean Supply","ref":"x","site":"beans.example"}]}"#, "Import from 1Password. Finish it in the fleetd app."),
    ]

    private func message(_ fields: String) -> String {
        #"{"messageId":"m1","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":1,"author":"lead","state":"final","createdAt":"2026-10-28T12:00:00Z",\#(fields)}"#
    }

    private struct Talk {
        let hub: FakeHub
        let workspace: Workspace
        let glasses: FakeGlasses
        let voice: FakeVoice
        /// The loop doesn't keep it.
        let model: AppModel
        let handsFree: HandsFree

        var sent: [JSONValue?] {
            hub.calls("chat_send").map { call in
                guard case .object(let input) = call else { return nil }
                return input["text"]
            }
        }

        /// Until what was said is held or sent.
        @MainActor func settled() async throws {
            for _ in 0..<200 where handsFree.pending == nil && sent.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        }

        @MainActor func close() { handsFree.close() }
    }

    /// The chat with the request, and the person's voice. `behind`: the request is older than the page, so only what
    /// waits holds it.
    private func start(_ fields: String, said: String, behind: Bool = false, waits: Bool = false) async throws -> Talk {
        let hub = FakeHub()
        let workspace = Workspace(paired: PairedWorkspace(hub: "http://devbox:4790", key: "fld_example_key", hubName: "Acme"), hub: hub)
        workspace.apply(.snapshot(try JSONDecoder().decode(FleetSnapshot.self, from: fixture("snapshot"))))
        func page(_ messages: String, more: Bool = false) -> Data {
            Data(#"{"messages":[\#(messages)],"moreBefore":\#(more),"state":{"projectRef":{"machineId":"devbox","projectId":"inventory"},"lastSeq":90,"leadWorking":false,"needsYou":false}}"#.utf8)
        }
        let newer = #"{"messageId":"m90","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":90,"author":"human","state":"final","createdAt":"2026-10-28T12:30:00Z","text":"Thanks"}"#
        hub.answer("chat_history", page(behind ? newer : message(fields), more: behind))
        hub.answer("chat_history", page(message(fields)))
        await workspace.open(inventory)
        #expect(workspace.chats[inventory]?.messages.map(\.messageId) == [behind ? "m90" : "m1"])
        #expect(workspace.chats[inventory]?.waiting.map(\.messageId) == ["m1"])

        let glasses = FakeGlasses()
        let voice = FakeVoice(said: said, waits: waits)
        let model = AppModel(store: MemoryCredentialStore(), glasses: glasses, voice: voice)
        model.path = [inventory]
        return Talk(hub: hub, workspace: workspace, glasses: glasses, voice: voice, model: model, handsFree: HandsFree(model: model, workspace: workspace))
    }

    /// The sign-in's browser ends, say: the request is withdrawn.
    private func withdraw(_ fields: String, in workspace: Workspace) throws {
        let closed = message(fields.replacingOccurrences(of: #""state":"open""#, with: #""state":"withdrawn""#))
        let event = #"{"seq":42,"type":"chat.message","at":"2026-10-28T12:01:00Z","data":{"projectRef":{"machineId":"devbox","projectId":"inventory"},"messageId":"m1","seq":1,"author":"lead","state":"final","message":\#(closed)}}"#
        workspace.apply(.event(try JSONDecoder().decode(HubEvent.self, from: Data(event.utf8))))
        #expect(workspace.chats[inventory]?.handoffs.isEmpty == true)
    }

    @Test(arguments: asks) func theGlassesSayWhereToFinishIt(fields: String, first: String) async throws {
        let talk = try await start(fields, said: "")
        defer { talk.close() }
        talk.handsFree.announce(try #require(talk.workspace.chats[inventory]?.messages.first), from: try #require(talk.workspace.bot(inventory)))
        #expect(talk.glasses.shown?.said.first == first)
    }

    nonisolated private static let told = "This doesn't answer “Code for Bean Supply”. Finish it in the fleetd app."

    /// Said to Inventory, and what is held: codes in every spelling, and messages with numbers in them, however long.
    nonisolated private static let numbers = [
        "ABCD one two", "ABCD 12", "A B C D one two", "ABC one two", "ABC one two three", "D0CS", "DOC5", "ABCDE 12345", "ABCD-one-two",
        "123456", "482-913.", "abc 123", "The code is 123456", "The code is four eight two nine one three", "The code is 4 8 2 9 1 3", "Run 3",
        "One million", "Set the budget to two billion", "Two hundred and five", "Use this code to finish signing in now 123456",
        "Move the beans on shelf 12 next to the lamps by the door",
    ]

    /// Numbers wait for a yes, whether or not a request is known, then go once as they were shown and said. A no drops them.
    @Test(arguments: numbers, [true, false]) func numbersWaitForAYes(said: String, open: Bool) async throws {
        // A command leaves its words with a capital.
        let words = said.prefix(1).uppercased() + said.dropFirst()
        for yes in [true, false] {
            let talk = try await start(open ? Self.asks[0].0 : #""text":"All counted.""#, said: "Tell inventory " + said)
            defer { talk.close() }
            talk.handsFree.talk()
            try await talk.settled()
            #expect(talk.sent.isEmpty)
            let detail = "“\(words)”" + (open ? "\n" + Self.told : "")
            #expect(talk.handsFree.pending?.detail == detail)
            #expect(talk.voice.spoken.last?.contains(detail) == true)
            await talk.handsFree.heard(yes ? "Yes" : "No")
            #expect(talk.handsFree.pending == nil)
            #expect(talk.sent == (yes ? [.string(words)] : []))
            await talk.handsFree.confirm()
            #expect(talk.sent.count == (yes ? 1 : 0))
        }
    }

    /// The bot's name said without a command stays in the words, and changes nothing.
    @Test func numbersWaitWithTheBotsNameInFront() async throws {
        let said = "Inventory, use this code to finish signing in now 123456"
        let talk = try await start(#""text":"All counted.""#, said: said)
        defer { talk.close() }
        talk.handsFree.talk()
        try await talk.settled()
        #expect(talk.sent.isEmpty)
        #expect(talk.handsFree.pending?.detail == "“\(said)”")
        await talk.handsFree.heard("Yes")
        #expect(talk.sent == [.string(said)])
    }

    /// Nothing waits: other words go at once.
    @Test(arguments: ["Check the shipment", "One more try"]) func otherWordsGoAtOnce(said: String) async throws {
        let talk = try await start(#""text":"All counted.""#, said: "Tell inventory " + said)
        defer { talk.close() }
        talk.handsFree.talk()
        try await talk.settled()
        #expect(talk.handsFree.pending == nil)
        #expect(talk.sent == [.string(said)])
    }

    /// Anything said meanwhile waits for a yes, then goes once, as a plain message that answers nothing. However far back
    /// the request is, and the same when it closes before they finish, or before they say yes.
    @Test(arguments: [nil, "talking", "asked"], ["Check the shipment", "123456"]) func wordsWaitForAYes(closes: String?, said: String) async throws {
        for ((fields, first), yes) in Self.asks.flatMap({ [($0, true), ($0, false)] }) {
            let talk = try await start(fields, said: "Tell inventory " + said, behind: true, waits: true)
            defer { talk.close() }
            talk.handsFree.talk()
            for _ in 0..<200 where !talk.voice.isListening { try await Task.sleep(for: .milliseconds(10)) }
            if closes == "talking" { try withdraw(fields, in: talk.workspace) }
            talk.handsFree.talk()
            try await talk.settled()
            let title = first.replacingOccurrences(of: ". Finish it in the fleetd app.", with: "")
            #expect(talk.handsFree.pending?.detail == "“\(said)”\nThis doesn't answer “\(title)”" + (closes == "talking" ? ", which just closed." : ". Finish it in the fleetd app."))
            #expect(talk.sent.isEmpty)

            if closes == "asked" { try withdraw(fields, in: talk.workspace) }
            if yes { await talk.handsFree.confirm() } else { talk.handsFree.cancelPending() }
            #expect(talk.handsFree.pending == nil)
            #expect(talk.sent == (yes ? [.string(said)] : []))
            if yes, case .object(let input) = try #require(talk.hub.calls("chat_send").first) { #expect(input["replyTo"] == nil) }
            await talk.handsFree.confirm()
            #expect(talk.sent.count == (yes ? 1 : 0))
        }
    }

    private let docs = ProjectRef(machineId: "devbox", projectId: "docs")

    /// What waits at Docs, as the hub has it now: `nil` can't be read.
    private final class Waits: @unchecked Sendable {
        private let lock = NSLock()
        private var held: [Any]?
        init(_ held: [Any]?) { self.held = held }
        var messages: [Any]? {
            get { lock.withLock { held } }
            set { lock.withLock { held = newValue } }
        }
    }

    nonisolated private static func isDocs(_ input: JSONValue) -> Bool {
        guard case .object(let input) = input, case .object(let ref)? = input["projectRef"] else { return false }
        return ref["projectId"] == .string("docs")
    }

    /// The code waits at Docs, whose chat was never opened.
    private func startAtDocs(said: String, photo: Data? = nil, waits: Waits) throws -> Talk {
        let hub = FakeHub { tool, input in
            if tool == "attachment_put" { return ["attachmentId": "example", "bytes": 3] as [String: Any] }
            guard tool == "chat_history", Self.isDocs(input) else { return nil }
            let state: [String: Any] = ["projectRef": ["machineId": "devbox", "projectId": "docs"], "lastSeq": 4, "leadWorking": false, "needsYou": false]
            return waits.messages.map { ["messages": $0, "moreBefore": false, "state": state] as [String: Any] }
        }
        let workspace = Workspace(paired: PairedWorkspace(hub: "http://devbox:4790", key: "fld_example_key", hubName: "Acme"), hub: hub)
        workspace.apply(.snapshot(try JSONDecoder().decode(FleetSnapshot.self, from: fixture("snapshot"))))
        workspace.apply(.phase(.live))
        let glasses = FakeGlasses(photo: photo)
        let voice = FakeVoice(said: said, waits: photo == nil)
        let model = AppModel(store: MemoryCredentialStore(), glasses: glasses, voice: voice)
        let handsFree = HandsFree(model: model, workspace: workspace)
        // As the app does.
        workspace.onLeadMessage = { [weak handsFree] bot, message in handsFree?.announce(message, from: bot) }
        return Talk(hub: hub, workspace: workspace, glasses: glasses, voice: voice, model: model, handsFree: handsFree)
    }

    private var atDocs: [Any] {
        get throws { [try JSONSerialization.jsonObject(with: Data(message(Self.asks[0].0).replacingOccurrences(of: #""projectId":"inventory""#, with: #""projectId":"docs""#).utf8))] }
    }

    /// A request read in a chat never opened counts, though someone wrote there since, it can't be read again, or the
    /// phone was offline. It no longer does once it is known to be closed, or was never known.
    @Test(arguments: ["written", "unreadable", "offline", "closed", "unknown"], ["123456", "Check the shipment"])
    func aRequestInAChatNotOpenedCounts(how: String, said: String) async throws {
        let waits = Waits(try atDocs)
        let talk = try startAtDocs(said: "Tell docs " + said, waits: waits)
        defer { talk.close() }
        func event(_ type: String, _ data: String) throws {
            talk.workspace.apply(.event(try JSONDecoder().decode(HubEvent.self, from: Data(#"{"seq":42,"type":"\#(type)","at":"2026-10-28T12:01:00Z","data":\#(data)}"#.utf8))))
        }
        func marked(_ needsYou: Bool, seq: Int) throws {
            try event("chat.waiting", #"{"projectRef":{"machineId":"devbox","projectId":"docs"},"lastSeq":\#(seq),"leadWorking":false,"needsYou":\#(needsYou)}"#)
        }
        /// Until Docs has been read `times` times, and what was read is kept.
        func read(_ times: Int) async throws {
            for _ in 0..<200 where talk.hub.calls("chat_history").count(where: Self.isDocs) < times { try await Task.sleep(for: .milliseconds(10)) }
            #expect(talk.hub.calls("chat_history").count(where: Self.isDocs) >= times)
            try await Task.sleep(for: .milliseconds(50))
        }
        if how != "unknown" {
            try marked(true, seq: 3)
            try await read(1)
            if how == "unreadable" { waits.messages = nil }
            if how == "closed" { waits.messages = [] }
            if how == "offline" {
                talk.workspace.apply(.phase(.connecting))
                try await Task.sleep(for: .milliseconds(50))
                waits.messages = nil
                talk.workspace.apply(.phase(.live))
            } else {
                try event("chat.message", #"{"projectRef":{"machineId":"devbox","projectId":"docs"},"messageId":"m4","seq":4,"author":"human","state":"final"}"#)
            }
            try marked(false, seq: 4)
            try await read(2)
        }
        talk.handsFree.talk()
        for _ in 0..<200 where !talk.voice.isListening { try await Task.sleep(for: .milliseconds(10)) }
        talk.handsFree.talk()
        try await talk.settled()
        let known = !["closed", "unknown"].contains(how)
        guard known || said == "123456" else {
            #expect(talk.sent == [.string(said)])
            return
        }
        #expect(talk.sent.isEmpty)
        #expect(talk.handsFree.pending?.detail == "“\(said)”" + (known ? "\n" + Self.told : ""))
        await talk.handsFree.confirm()
        #expect(talk.sent == [.string(said)])
    }

    /// What the workspace tells of a bot, live.
    private func event(_ type: String, _ data: String, in talk: Talk) throws {
        talk.workspace.apply(.event(try JSONDecoder().decode(HubEvent.self, from: Data(#"{"seq":42,"type":"\#(type)","at":"2026-10-28T12:01:00Z","data":\#(data)}"#.utf8))))
    }

    /// Docs' chat state lists a code asked of a teammate: this person, p1, isn't waited on.
    private func listAtDocs(_ talk: Talk, needsYouFor: String = #","needsYouFor":["p2"]"#, items: String = #"[{"kind":"secret_request","messageId":"m1","for":"p2"}]"#) throws {
        try event("chat.waiting", #"{"projectRef":{"machineId":"devbox","projectId":"docs"},"lastSeq":4,"leadWorking":false,"needsYou":true\#(needsYouFor),"openItems":\#(items)}"#, in: talk)
    }

    private func isPerson1(_ talk: Talk) async throws {
        for _ in 0..<5 { talk.hub.answer("hub_info", Data(#"{"me":{"personId":"p1","name":"Sam"}}"#.utf8)) }
        await talk.workspace.readMe()
        try #require(talk.workspace.bot(docs)?.me == "p1")
    }

    nonisolated private static let unnamed = "This doesn't answer a waiting sign-in or code. Finish it in the fleetd app."

    /// Every way the app has to know that a request is open at a bot. Each holds ordinary words, which go once on a yes.
    enum Source: String, CaseIterable {
        /// In the chat's loaded messages.
        case loaded
        /// Older than those: in what waits behind them.
        case behind
        /// In a chat never opened: read because the workspace says the bot waits on this person.
        case read
        /// Only listed in the bot's chat state, for a teammate: live, and as the workspace sends it on connecting.
        case listed, connected
        /// Told live, in a chat never opened and in the open one.
        case told, toldInOpenChat
        /// The bot is known to wait, but for what isn't: the read failed.
        case unreadable
        /// The same, with the request listed.
        case unreadableListed
        /// Open as they began to talk, closed since.
        case began
    }

    @Test(arguments: Source.allCases, [0, 1]) func everyWayToKnowOfARequestHoldsWords(source: Source, kind: Int) async throws {
        let (fields, first) = Self.asks[kind]
        // The chat state lists sign-ins and codes; an import it only marks as waiting.
        if kind == 1, [.listed, .connected, .unreadableListed].contains(source) { return }
        let named = "This doesn't answer “\(first.replacingOccurrences(of: ". Finish it in the fleetd app.", with: "”. Finish it in the fleetd app."))"
        let mayAnswer = "It may have a question waiting: this would answer it."
        func messageAtDocs(seq: Int = 1) -> String { message(fields).replacingOccurrences(of: #""projectId":"inventory""#, with: #""projectId":"docs""#).replacingOccurrences(of: #""seq":1,"#, with: #""seq":\#(seq),"#) }
        let words = "Check the shipment"
        let talk: Talk
        var lines = [named]
        switch source {
        case .loaded, .behind, .began:
            talk = try await start(fields, said: "Tell inventory " + words, behind: source == .behind, waits: true)
        default:
            let failed = [.unreadable, .unreadableListed].contains(source)
            // What was told or listed isn't in a read, so nothing but its own way tells of it.
            let waits = Waits(failed ? nil : source == .read ? [try JSONSerialization.jsonObject(with: Data(messageAtDocs().utf8))] : [])
            talk = try startAtDocs(said: "Tell Docs " + words, waits: waits)
            try await isPerson1(talk)
            switch source {
            case .read:
                try listAtDocs(talk, needsYouFor: "", items: "[]")
                for _ in 0..<200 where talk.hub.calls("chat_history").count(where: Self.isDocs) < 1 { try await Task.sleep(for: .milliseconds(10)) }
                try await Task.sleep(for: .milliseconds(50))
            case .listed:
                try listAtDocs(talk)
                lines = [Self.unnamed]
            case .connected:
                var snapshot = try #require(try JSONSerialization.jsonObject(with: fixture("snapshot")) as? [String: Any])
                let chats = try #require(snapshot["chats"] as? [[String: Any]])
                let state: [String: Any] = ["projectRef": ["machineId": "devbox", "projectId": "docs"], "lastSeq": 4, "leadWorking": false, "needsYou": true, "needsYouFor": ["p2"], "openItems": [["kind": "secret_request", "messageId": "m1", "for": "p2"]]]
                snapshot["chats"] = chats.filter { ($0["projectRef"] as? [String: Any])?["projectId"] as? String != "docs" } + [state]
                talk.workspace.apply(.snapshot(try JSONDecoder().decode(FleetSnapshot.self, from: JSONSerialization.data(withJSONObject: snapshot))))
                lines = [Self.unnamed]
            case .told, .toldInOpenChat:
                if source == .toldInOpenChat {
                    await talk.workspace.open(docs)
                    #expect(talk.workspace.chats[docs]?.handoffs.isEmpty == true)
                }
                waits.messages = nil
                try event("chat.message", #"{"projectRef":{"machineId":"devbox","projectId":"docs"},"messageId":"m1","seq":5,"author":"lead","state":"final","message":\#(messageAtDocs(seq: 5))}"#, in: talk)
            case .unreadable:
                try listAtDocs(talk, needsYouFor: "", items: "[]")
                lines = [mayAnswer]
            case .unreadableListed:
                try listAtDocs(talk, needsYouFor: "")
                lines = [mayAnswer, Self.unnamed]
            case .loaded, .behind, .began: break
            }
        }
        defer { talk.close() }
        talk.handsFree.talk()
        for _ in 0..<200 where !talk.voice.isListening { try await Task.sleep(for: .milliseconds(10)) }
        if source == .began {
            try withdraw(fields, in: talk.workspace)
            lines = [named.replacingOccurrences(of: ". Finish it in the fleetd app.", with: ", which just closed.")]
        }
        talk.handsFree.talk()
        try await talk.settled()
        #expect(talk.sent.isEmpty)
        let detail = (["“\(words)”"] + lines).joined(separator: "\n")
        #expect(talk.handsFree.pending?.detail == detail)
        #expect(talk.voice.spoken.last?.contains(detail) == true)
        await talk.handsFree.heard("Yes")
        #expect(talk.handsFree.pending == nil)
        #expect(talk.sent == [.string(words)])
        await talk.handsFree.confirm()
        #expect(talk.sent.count == 1)
    }

    /// An approval or a held memory line listed for a teammate is no request: words go at once.
    @Test func otherThingsListedHoldNothing() async throws {
        let talk = try startAtDocs(said: "Tell Docs check the shipment", waits: Waits([]))
        defer { talk.close() }
        try await isPerson1(talk)
        try listAtDocs(talk, items: #"[{"kind":"command_approval","messageId":"m1"},{"kind":"memory_hold","messageId":"m2"}]"#)
        talk.handsFree.talk()
        for _ in 0..<200 where !talk.voice.isListening { try await Task.sleep(for: .milliseconds(10)) }
        talk.handsFree.talk()
        try await talk.settled()
        #expect(talk.sent == [.string("Check the shipment")])
    }

    /// A teammate's code listed while a card is up, a message's or a photo's: the first yes asks again, the second sends.
    /// Known from the start, a photo's first card says it.
    @Test(arguments: [false, true]) func aListedRequestIsAskedAbout(photo: Bool) async throws {
        let talk = try startAtDocs(said: photo ? "Tell Docs take a photo caption 123456" : "Tell Docs 123456", photo: photo ? Data([1, 2, 3]) : nil, waits: Waits([]))
        defer { talk.close() }
        try await isPerson1(talk)
        talk.handsFree.talk()
        if !photo {
            for _ in 0..<200 where !talk.voice.isListening { try await Task.sleep(for: .milliseconds(10)) }
            talk.handsFree.talk()
        }
        try await talk.settled()
        let words = photo ? "123456" : "“123456”"
        #expect(talk.handsFree.pending?.detail == words)
        try listAtDocs(talk)
        await talk.handsFree.confirm()
        #expect(talk.sent.isEmpty)
        #expect(talk.handsFree.pending?.detail == words + "\n" + Self.unnamed)
        await talk.handsFree.confirm()
        #expect(talk.sent == [.string("123456")])
        guard photo else { return }
        // Its conversation is open now, and read: the workspace goes on listing the code.
        for _ in 0..<200 where talk.workspace.chats[docs]?.waitingRead != true { try await Task.sleep(for: .milliseconds(10)) }
        try listAtDocs(talk)
        await talk.handsFree.heard("Tell Docs take a photo caption shelf")
        #expect(talk.handsFree.pending?.detail == "Shelf\n" + Self.unnamed)
        await talk.handsFree.heard("No")
        #expect(talk.sent.count == 1)
    }

    /// A request found while the photo waits: the first yes sends nothing and asks again, saying so; the second sends.
    @Test func aPhotosCaptionIsAskedAboutAgain() async throws {
        let talk = try startAtDocs(said: "Tell Docs take a photo caption 123456", photo: Data([1, 2, 3]), waits: Waits(try atDocs))
        defer { talk.close() }
        talk.handsFree.talk()
        try await talk.settled()
        #expect(talk.handsFree.pending?.detail == "123456")
        #expect(talk.voice.spoken.last?.contains("123456") == true)
        talk.model.go(to: docs)
        await talk.workspace.open(docs)
        #expect(talk.workspace.chats[docs]?.handoffs.count == 1)

        await talk.handsFree.confirm()
        #expect(talk.sent.isEmpty)
        #expect(talk.handsFree.pending?.detail == "123456\n" + Self.told)
        #expect(talk.handsFree.pending?.image == Data([1, 2, 3]))
        #expect(talk.voice.spoken.last?.contains(Self.told) == true)
        await talk.handsFree.confirm()
        #expect(talk.sent == [.string("123456")])

        // Known from the start: said on the first card.
        await talk.handsFree.heard("Take a photo caption 123456")
        #expect(talk.handsFree.pending?.detail == "123456\n" + Self.told)
        await talk.handsFree.heard("No")
        #expect(talk.sent.count == 1)
    }

    /// A request come while words wait for a yes: they are asked about it before anything goes.
    @Test(arguments: ["Run one", "123456"]) func aRequestComeSinceIsAskedAbout(said: String) async throws {
        let question = #""text":"Which shelf?","parts":[{"start":0,"end":12,"block":{"v":1,"kind":"ask","question":"Which shelf?","options":["Left","Right"]}}]"#
        let talk = try await start(question, said: said)
        defer { talk.close() }
        talk.handsFree.talk()
        try await talk.settled()
        #expect(talk.handsFree.pending?.detail == "“\(said)”\nThis answers its question.")
        let request = message(Self.asks[0].0).replacingOccurrences(of: #""messageId":"m1""#, with: #""messageId":"m91""#).replacingOccurrences(of: #""seq":1,"#, with: #""seq":91,"#)
        let event = #"{"seq":42,"type":"chat.message","at":"2026-10-28T12:31:00Z","data":{"projectRef":{"machineId":"devbox","projectId":"inventory"},"messageId":"m91","seq":91,"author":"lead","state":"final","message":\#(request)}}"#
        talk.workspace.apply(.event(try JSONDecoder().decode(HubEvent.self, from: Data(event.utf8))))
        await talk.handsFree.confirm()
        #expect(talk.sent.isEmpty)
        #expect(talk.handsFree.pending?.detail == "“\(said)”\nThis answers its question.\n" + Self.told)
        await talk.handsFree.confirm()
        #expect(talk.sent == [.string(said)])
    }

    @Test(arguments: asks) func theChatShowsItOnlyWhileItIsOpen(fields: String, first: String) throws {
        let workspace = Workspace(paired: PairedWorkspace(hub: "http://devbox:4790", key: "fld_example_key", hubName: "Acme"), hub: FakeHub())
        func height(_ fields: String) throws -> CGFloat {
            let message = try JSONDecoder().decode(ChatMessage.self, from: Data(message(fields).utf8))
            let row = ThreadRow(id: "m1", content: .message(message))
            let actions = ThreadActions(reply: { _ in }, show: { _ in }, retry: { _ in }, discard: { _ in })
            return UIHostingController(rootView: MessageRow(row: row, message: message, workspace: workspace, lit: nil, actions: actions).frame(width: 374)).sizeThatFits(in: CGSize(width: 374, height: CGFloat.greatestFiniteMagnitude)).height
        }
        #expect(try height(fields) > 90)
        #expect(try height(fields.replacingOccurrences(of: #""state":"open""#, with: #""state":"withdrawn""#)) == 0)
    }
}
