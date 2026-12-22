import Foundation
import Testing
@testable import FleetdKit

private let bakery = ProjectRef(machineId: "devbox", projectId: "bakery")

private func message(_ id: String, _ seq: Int, _ fields: String) throws -> ChatMessage {
    try JSONDecoder().decode(ChatMessage.self, from: Data(#"{"messageId":"\#(id)","projectRef":{"machineId":"devbox","projectId":"bakery"},"seq":\#(seq),"createdAt":"2026-12-01T09:00:00Z","state":"final","author":"lead",\#(fields)}"#.utf8))
}

/// What only the fleetd app may take: said here, never taken here.
@MainActor @Suite struct HandoffTests {
    @Test(arguments: [
        (#""signIn":{"fields":["username","password"]},"site":{"name":"Bean Supply","domain":"beans.example"}"#, "Sign in to Bean Supply"),
        (#""signIn":{"fields":["otp"]},"site":{"domain":"beans.example"}"#, "Code for beans.example"),
        (#""signIn":{"fields":["code"]}"#, "Code needed"),
        (#""signIn":{}"#, "Sign-in needed"),
        (#""label":"The till's key""#, "The till's key"),
    ]) func aSecretRequestSaysWhatItAsks(input: String, title: String) throws {
        let asked = try message("m1", 1, #""text":"To order beans.","item":{"kind":"secret_request","state":"open","requestId":"r1","name":"beans","secureInput":{\#(input),"why":"To order more oat milk."}}"#)
        #expect(asked.handoff == Handoff(title: title, why: "To order more oat milk."))
        #expect(asked.bubbles == [.words("\(title). Finish it in the fleetd app.\n\nTo order more oat milk.", part: 0)])
    }

    @Test func aSecretWithoutAFormGoesByItsName() throws {
        let asked = try message("m1", 1, #""text":"","item":{"kind":"secret_request","text":"To print receipts.","state":"open","name":"PRINTER_KEY"}"#)
        #expect(asked.handoff == Handoff(title: "Secret needed: PRINTER_KEY", why: "To print receipts."))
        let settled = try message("m1", 1, #""text":"","item":{"kind":"secret_request","text":"To print receipts.","state":"stored","name":"PRINTER_KEY"}"#)
        #expect(settled.handoff?.isOpen == false && settled.bubbles.isEmpty)
        #expect(try message("m1", 1, #""text":"","item":{"kind":"secret_request"}"#).handoff?.title == "Secret needed")
    }

    @Test func anImportNamesWhatItTakes() throws {
        let asked = try message("m1", 1, #""text":"Import 2 items from 1Password?","vaultImport":{"proposalId":"v1","scope":"bot","state":"open","why":"To order beans.","items":[{"kind":"login","title":"Bean Supply","ref":"x","site":"beans.example"},{"kind":"card","title":"Shop card","ref":"y"},{"kind":7}]}"#)
        #expect(asked.handoff == Handoff(title: "Import from 1Password", why: "To order beans.", things: [.init(title: "Bean Supply", detail: "Login for beans.example"), .init(title: "Shop card", detail: "Card")]))
        #expect(try message("m1", 1, #""text":"Import?","vaultImport":{"state":"imported"}"#).bubbles.isEmpty)
        #expect(try message("m1", 1, #""text":"Import?","vaultImport":"odd""#).handoff?.isOpen == false)
    }

    /// Neither is a question: nothing written or said counts as its answer.
    @Test func noReplyAnswersIt() async throws {
        let asks = [
            #""text":"Import 2 items from 1Password?","parts":[{"start":0,"end":30,"reply":"ask"}],"vaultImport":{"state":"open","why":"Ready?","items":[]}"#,
            #""text":"Which code?","parts":[{"start":0,"end":11,"reply":"ask"}],"item":{"kind":"secret_request","state":"open"}"#,
        ]
        let asked = try asks.enumerated().map { try message("m\($0)", $0 + 1, $1) }
        #expect(OpenAsks.inWords(asked).isEmpty && OpenAsks.find(in: asked).isEmpty)
        #expect(asked.filter(\.asksForReply).isEmpty)

        let hub = FakeHub()
        let workspace = Workspace(paired: PairedWorkspace(hub: "http://devbox:4790", key: "fld_example_key", hubName: "Acme"), hub: hub)
        let page = asks.enumerated().map { #"{"messageId":"m\#($0)","projectRef":{"machineId":"devbox","projectId":"bakery"},"seq":\#($0 + 1),"createdAt":"2026-12-01T09:00:00Z","state":"final","author":"lead",\#($1)}"# }
        for _ in 0..<2 { hub.answer("chat_history", #"{"messages":[\#(page.joined(separator: ","))],"moreBefore":false,"state":{"projectRef":{"machineId":"devbox","projectId":"bakery"},"lastSeq":2,"leadWorking":false,"needsYou":true}}"#) }
        await workspace.open(bakery)
        #expect(workspace.chats[bakery]?.waiting.count == 2)
        #expect(workspace.questions(bakery).isEmpty)
    }
}
