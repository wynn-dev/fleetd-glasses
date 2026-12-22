import FleetdKit
import Foundation
import SwiftUI
import Testing
@testable import FleetdGlasses

/// A sign-in, a code or an import only the fleetd app may take: shown with where to finish it, on the glasses too, and
/// nothing said to them answers it. A code by itself isn't sent; other words wait for a yes. With no request known, a
/// code still waits for a yes, and other words go at once.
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

        /// Until what was said is refused, held or sent.
        @MainActor func settled() async throws {
            for _ in 0..<200 where handsFree.pending == nil && !voice.spoken.contains(where: { $0.hasPrefix("Not sent.") }) && sent.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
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
        #expect(talk.glasses.shown?.text.first == first)
    }

    nonisolated private static let codes = ["123456", "Tell inventory 123456", "four eight two nine one three", "Tell inventory A7K9Q2", "Tell inventory A7 K9 Q2", "Tell inventory abc 123", "Tell inventory ABC 123", "123456 to inventory.", "The code is 123456"]

    /// It may be the secret itself: it goes nowhere, isn't shown, and they hear where it belongs. However far back the
    /// request is.
    @Test(arguments: codes, [false, true]) func aCodeGoesNowhere(said: String, behind: Bool) async throws {
        for (fields, _) in Self.asks {
            let talk = try await start(fields, said: said, behind: behind)
            defer { talk.close() }
            talk.handsFree.talk()
            try await talk.settled()
            #expect(talk.handsFree.pending == nil)
            #expect(talk.sent.isEmpty)
            #expect(talk.voice.spoken.last?.hasPrefix("Not sent. Finish this in the fleetd app first: ") == true)
        }
    }

    /// The request is withdrawn while the code is being said: the code still goes nowhere.
    @Test(arguments: codes, [false, true]) func aCodeSaidAsItsRequestClosesGoesNowhere(said: String, behind: Bool) async throws {
        for (fields, _) in Self.asks {
            let talk = try await start(fields, said: said, behind: behind, waits: true)
            defer { talk.close() }
            talk.handsFree.talk()
            for _ in 0..<200 where !talk.voice.isListening { try await Task.sleep(for: .milliseconds(10)) }
            try withdraw(fields, in: talk.workspace)
            talk.handsFree.talk()
            try await talk.settled()
            #expect(talk.handsFree.pending == nil)
            #expect(talk.sent.isEmpty)
            #expect(talk.voice.spoken.last?.hasPrefix("Not sent. This just closed: ") == true)
        }
    }

    /// Anything else said meanwhile waits for a yes, then goes once, as a plain message that answers nothing. The same
    /// when the request closes before they finish, or before they say yes.
    @Test(arguments: [nil, "talking", "asked"], [true, false]) func wordsWaitForAYes(closes: String?, yes: Bool) async throws {
        for (fields, _) in Self.asks {
            let talk = try await start(fields, said: "Tell inventory check the shipment", behind: true, waits: true)
            defer { talk.close() }
            talk.handsFree.talk()
            for _ in 0..<200 where !talk.voice.isListening { try await Task.sleep(for: .milliseconds(10)) }
            if closes == "talking" { try withdraw(fields, in: talk.workspace) }
            talk.handsFree.talk()
            try await talk.settled()
            #expect(talk.handsFree.pending?.detail == "“Check the shipment”\nThis doesn't answer its request.")
            #expect(talk.sent.isEmpty)

            if closes == "asked" { try withdraw(fields, in: talk.workspace) }
            if yes { await talk.handsFree.confirm() } else { talk.handsFree.cancelPending() }
            #expect(talk.handsFree.pending == nil)
            #expect(talk.sent == (yes ? [.string("Check the shipment")] : []))
            if yes, case .object(let input) = try #require(talk.hub.calls("chat_send").first) { #expect(input["replyTo"] == nil) }
            await talk.handsFree.confirm()
            #expect(talk.sent.count == (yes ? 1 : 0))
        }
    }

    /// What waits at Docs, as the hub has it now.
    private final class Waits: @unchecked Sendable {
        private let lock = NSLock()
        private var held: [Any]?
        init(_ held: [Any]?) { self.held = held }
        var messages: [Any]? {
            get { lock.withLock { held } }
            set { lock.withLock { held = newValue } }
        }
    }

    /// The import waits in a chat never opened: found though the workspace never marked that bot as waiting, or no
    /// longer does as someone wrote there meanwhile. What can't be read may be open. One "dismissed" elsewhere before
    /// this phone knew of it holds back only a code, until a yes.
    @Test(arguments: ["unmarked", "written", "closed", "unreachable", "dismissed"], ["Tell docs 123456", "Tell docs A7 K9 Q2", "Tell docs check the shipment"])
    func aRequestInAChatNotOpenedCounts(how: String, said: String) async throws {
        let docs = message(Self.asks[1].0).replacingOccurrences(of: #""projectId":"inventory""#, with: #""projectId":"docs""#)
        let waits = Waits(how == "unreachable" ? nil : [try JSONSerialization.jsonObject(with: Data(docs.utf8))])
        let state: [String: Any] = ["projectRef": ["machineId": "devbox", "projectId": "docs"], "lastSeq": 4, "leadWorking": false, "needsYou": false]
        nonisolated(unsafe) let page = state
        @Sendable func isDocs(_ input: JSONValue) -> Bool {
            guard case .object(let input) = input, case .object(let ref)? = input["projectRef"] else { return false }
            return ref["projectId"] == .string("docs")
        }
        let hub = FakeHub { tool, input in
            tool == "chat_history" && isDocs(input) ? waits.messages.map { ["messages": $0, "moreBefore": false, "state": page] as [String: Any] } : nil
        }
        let workspace = Workspace(paired: PairedWorkspace(hub: "http://devbox:4790", key: "fld_example_key", hubName: "Acme"), hub: hub)
        workspace.apply(.snapshot(try JSONDecoder().decode(FleetSnapshot.self, from: fixture("snapshot"))))
        func event(_ type: String, _ data: String) throws {
            workspace.apply(.event(try JSONDecoder().decode(HubEvent.self, from: Data(#"{"seq":42,"type":"\#(type)","at":"2026-10-28T12:01:00Z","data":\#(data)}"#.utf8))))
        }
        func marked(_ needsYou: Bool, seq: Int) throws {
            try event("chat.waiting", #"{"projectRef":{"machineId":"devbox","projectId":"docs"},"lastSeq":\#(seq),"leadWorking":false,"needsYou":\#(needsYou)}"#)
        }
        let known = how == "written" || how == "closed"
        if known { try marked(true, seq: 3) }

        let voice = FakeVoice(said: said, waits: true)
        let model = AppModel(store: MemoryCredentialStore(), glasses: FakeGlasses(), voice: voice)
        let talk = Talk(hub: hub, workspace: workspace, glasses: FakeGlasses(), voice: voice, model: model, handsFree: HandsFree(model: model, workspace: workspace))
        defer { talk.close() }
        if known {
            for _ in 0..<200 where !hub.calls("chat_history").contains(where: isDocs) { try await Task.sleep(for: .milliseconds(10)) }
            try await Task.sleep(for: .milliseconds(50))
            try event("chat.message", #"{"projectRef":{"machineId":"devbox","projectId":"docs"},"messageId":"m4","seq":4,"author":"human","state":"final"}"#)
            try marked(false, seq: 4)
        }
        talk.handsFree.talk()
        for _ in 0..<200 where !voice.isListening { try await Task.sleep(for: .milliseconds(10)) }
        if how == "closed" {
            waits.messages = []
            try event("chat.message", #"{"projectRef":{"machineId":"devbox","projectId":"docs"},"messageId":"m1","seq":1,"author":"lead","state":"final"}"#)
        }
        if how == "dismissed" {
            waits.messages = []
            let dismissed = docs.replacingOccurrences(of: #""state":"open""#, with: #""state":"dismissed""#)
            try event("chat.message", #"{"projectRef":{"machineId":"devbox","projectId":"docs"},"messageId":"m1","seq":1,"author":"lead","state":"final","message":\#(dismissed)}"#)
        }
        talk.handsFree.talk()
        try await talk.settled()
        let isWords = said.contains("shipment")
        let words = isWords ? "Check the shipment" : String(said.dropFirst("Tell docs ".count))
        if how == "dismissed", isWords {
            #expect(talk.sent == [.string(words)])
            return
        }
        #expect(talk.sent.isEmpty)
        guard isWords || how == "unreachable" || how == "dismissed" else {
            #expect(talk.handsFree.pending == nil)
            let why = how == "closed" ? "Not sent. This just closed: " : "Not sent. Finish this in the fleetd app first: "
            #expect(voice.spoken.last?.hasPrefix(why) == true, "\(voice.spoken)")
            return
        }
        let beside = ["unreachable": "\nIt may have a question waiting: this would answer it.", "dismissed": ""][how] ?? "\nThis doesn't answer its request."
        #expect(talk.handsFree.pending?.detail == "“\(words)”" + beside)
        await talk.handsFree.confirm()
        #expect(talk.sent == [.string(words)])
    }

    /// Nothing waits, as far as this phone knows: a code is still held, then sent once on a yes and dropped on a no.
    /// However it is written, and wherever the bot's name is. Other words go at once.
    @Test(arguments: ["Tell inventory 123456", "123456", "482-913.", "four eight two nine one three", "Tell inventory abc 123", "Inventory, A7 K9 Q2.", "123456 to inventory", "Tell inventory the code is 123456"], [true, false])
    func aCodeAlwaysWaitsForAYes(said: String, yes: Bool) async throws {
        let talk = try await start(#""text":"All counted.""#, said: said)
        defer { talk.close() }
        talk.handsFree.talk()
        try await talk.settled()
        #expect(talk.handsFree.pending?.question == "Send as a message to Inventory?")
        #expect(talk.sent.isEmpty)
        if yes { await talk.handsFree.confirm() } else { talk.handsFree.cancelPending() }
        #expect(talk.handsFree.pending == nil)
        #expect(talk.sent.count == (yes ? 1 : 0))
        await talk.handsFree.confirm()
        #expect(talk.sent.count == (yes ? 1 : 0))

        await talk.handsFree.heard("Tell inventory check the shipment")
        #expect(talk.handsFree.pending == nil)
        #expect(talk.sent.last == .string("Check the shipment"))
    }

    /// A request come while words wait for a yes: they are asked about it before anything goes, and a code isn't sent.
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
        #expect(talk.handsFree.pending?.detail == (said == "123456" ? nil : "“\(said)”\nThis answers its question.\nThis doesn't answer its request."))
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
