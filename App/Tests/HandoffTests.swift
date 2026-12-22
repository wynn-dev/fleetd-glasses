import FleetdKit
import Foundation
import SwiftUI
import Testing
@testable import FleetdGlasses

/// A sign-in, a code or an import only the fleetd app may take: shown with where to finish it, on the glasses too, and
/// nothing said to them answers it.
@MainActor @Suite struct HandoffTests {
    private let inventory = ProjectRef(machineId: "devbox", projectId: "inventory")

    nonisolated private static let asks = [
        (#""text":"","item":{"kind":"secret_request","requestId":"r1","state":"open","text":"","name":"beans","secureInput":{"label":"Code","why":"To order beans. Which code did you get?","site":{"name":"Bean Supply","domain":"beans.example"},"signIn":{"fields":["otp"]}}}"#, "Code for Bean Supply. Finish it in the fleetd app."),
        (#""text":"Import Bean Supply from 1Password?","vaultImport":{"proposalId":"v1","scope":"bot","state":"open","why":"To order beans.","items":[{"kind":"login","title":"Bean Supply","ref":"x","site":"beans.example"}]}"#, "Import from 1Password. Finish it in the fleetd app."),
    ]

    private func message(_ fields: String) -> String {
        #"{"messageId":"m1","projectRef":{"machineId":"devbox","projectId":"inventory"},"seq":1,"author":"lead","state":"final","createdAt":"2026-10-28T12:00:00Z",\#(fields)}"#
    }

    @Test(arguments: asks, ["123456", "Tell inventory 123456"]) func theGlassesSayWhereToFinishItAndSendNothing(ask: (fields: String, first: String), said: String) async throws {
        let (fields, first) = ask
        let hub = FakeHub()
        let workspace = Workspace(paired: PairedWorkspace(hub: "http://devbox:4790", key: "fld_example_key", hubName: "Acme"), hub: hub)
        workspace.apply(.snapshot(try JSONDecoder().decode(FleetSnapshot.self, from: fixture("snapshot"))))
        let page = Data(#"{"messages":[\#(message(fields))],"moreBefore":false,"state":{"projectRef":{"machineId":"devbox","projectId":"inventory"},"lastSeq":1,"leadWorking":false,"needsYou":true}}"#.utf8)
        for _ in 0..<2 { hub.answer("chat_history", page) }
        await workspace.open(inventory)

        let glasses = FakeGlasses()
        let voice = FakeVoice(said: said)
        let model = AppModel(store: MemoryCredentialStore(), glasses: glasses, voice: voice)
        model.path = [inventory]
        let handsFree = HandsFree(model: model, workspace: workspace)
        defer { handsFree.close() }
        handsFree.announce(try #require(workspace.chats[inventory]?.messages.first), from: try #require(workspace.bot(inventory)))
        #expect(glasses.shown?.text.first == first)

        // What is said may be the code itself: it goes nowhere, and they hear where it belongs.
        handsFree.talk()
        for _ in 0..<200 where !voice.spoken.contains(where: { $0.hasPrefix("Not sent.") }) && hub.calls("chat_send").isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(handsFree.pending == nil)
        #expect(hub.calls("chat_send").isEmpty)
        #expect(voice.spoken.last?.hasPrefix("Not sent. Finish this in the fleetd app first: ") == true)
    }

    /// The sign-in's browser ends while the code is being said: the request is withdrawn, and the code still goes nowhere.
    @Test(arguments: asks, ["123456", "Tell inventory 123456"]) func aCodeSaidAsItsRequestClosesGoesNowhere(ask: (fields: String, first: String), said: String) async throws {
        let hub = FakeHub()
        let workspace = Workspace(paired: PairedWorkspace(hub: "http://devbox:4790", key: "fld_example_key", hubName: "Acme"), hub: hub)
        workspace.apply(.snapshot(try JSONDecoder().decode(FleetSnapshot.self, from: fixture("snapshot"))))
        let page = Data(#"{"messages":[\#(message(ask.fields))],"moreBefore":false,"state":{"projectRef":{"machineId":"devbox","projectId":"inventory"},"lastSeq":1,"leadWorking":false,"needsYou":false}}"#.utf8)
        for _ in 0..<2 { hub.answer("chat_history", page) }
        await workspace.open(inventory)

        let voice = FakeVoice(said: said, waits: true)
        let model = AppModel(store: MemoryCredentialStore(), glasses: FakeGlasses(), voice: voice)
        model.path = [inventory]
        let handsFree = HandsFree(model: model, workspace: workspace)
        defer { handsFree.close() }
        handsFree.talk()
        for _ in 0..<200 where !voice.isListening { try await Task.sleep(for: .milliseconds(10)) }
        let closed = message(ask.fields.replacingOccurrences(of: #""state":"open""#, with: #""state":"withdrawn""#))
        let event = #"{"seq":42,"type":"chat.message","at":"2026-10-28T12:01:00Z","data":{"projectRef":{"machineId":"devbox","projectId":"inventory"},"messageId":"m1","seq":1,"author":"lead","state":"final","message":\#(closed)}}"#
        workspace.apply(.event(try JSONDecoder().decode(HubEvent.self, from: Data(event.utf8))))
        #expect(workspace.chats[inventory]?.handoffs.isEmpty == true)
        handsFree.talk()
        for _ in 0..<200 where !voice.spoken.contains(where: { $0.hasPrefix("Not sent.") }) && hub.calls("chat_send").isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(handsFree.pending == nil)
        #expect(hub.calls("chat_send").isEmpty)
        #expect(voice.spoken.last?.hasPrefix("Not sent. This just closed: ") == true)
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
