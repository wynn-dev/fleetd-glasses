import Foundation
import Testing
@testable import FleetdKit

func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

func history() throws -> ChatHistoryOutput {
    try JSONDecoder().decode(ChatHistoryOutput.self, from: fixture("chat_history"))
}

@Suite struct DecodingTests {
    @Test func readsASnapshotAndIgnoresWhatItDoesntUse() throws {
        let snapshot = try JSONDecoder().decode(FleetSnapshot.self, from: fixture("snapshot"))
        #expect(snapshot.cursor == 41)
        #expect(snapshot.projects.map(\.title) == ["Inventory", "Docs", "Old site", "Payments"])
        #expect(snapshot.projects[2].archivedAt != nil)
        let inventory = try #require(snapshot.chats?.first)
        #expect(inventory.needsYou)
        #expect(inventory.openItems == [ChatOpenItem(kind: "command_approval", messageId: "m6")])
        #expect(inventory.status?.line == "Waiting on your approval to deploy")
    }

    @Test func readsAChatPage() throws {
        let page = try history()
        #expect(page.messages.map(\.messageId) == ["m1", "m7", "m2", "m3", "m4", "m5", "m6"])
        #expect(page.state.lastSeq == 7)
        let photo = page.messages[1]
        #expect(photo.attachments == [AttachmentRef(attachmentId: "att1", name: "Photo.jpg", mime: "image/jpeg", bytes: 48211, width: 1200, height: 900)])
    }

    @Test func readsAnAskWithItsOptionsAndOneWithout() throws {
        let page = try history()
        #expect(page.messages[2].parts?[1].block == .ask(question: "How big should the dev block be?", options: ["Lean", "Full", "Full, run 3 at a time"]))
        // No options: Approve and Deny, as the phone app shows it.
        #expect(page.messages[5].parts?[0].block == .ask(question: "Deploy the stock changes to production?", options: ["Approve", "Deny"]))
        #expect(page.messages[5].for == PersonRef(personId: "p2", name: "Kim"))
    }

    @Test func readsAQuestionToAnswerInWords() throws {
        // A bubble the lead marks `reply: ask` has no buttons: the person answers it by writing (or saying) a reply.
        let json = #"{"messageId":"m9","projectRef":{"machineId":"m","projectId":"p"},"seq":9,"author":"lead","text":"Short summary or a full changelog?","createdAt":"2026-10-28T10:00:00Z","state":"final","parts":[{"start":0,"end":34,"reply":"ask"}]}"#
        let message = try JSONDecoder().decode(ChatMessage.self, from: Data(json.utf8))
        #expect(message.parts?.first?.reply == "ask")
        #expect(message.asksForReply)
        #expect(message.bubbles == [.words("Short summary or a full changelog?", part: 0)])
        #expect(try history().messages.allSatisfy { !$0.asksForReply })
    }

    @Test func keepsBlocksItDoesntDrawByName() throws {
        #expect(try history().messages[3].parts?[1].block == .other(kind: "chart"))
    }

    @Test func readsAnApproval() throws {
        guard case .approval(let approval)? = try history().messages[6].item else { Issue.record("no approval"); return }
        #expect(approval.requestId == "Q7")
        #expect(approval.isOpen)
        #expect(approval.title == "Deploy the stock changes")
        #expect(approval.command == "./deploy.sh --prod")
    }

    @Test func slicesBubblesInUTF16Units() throws {
        // The first bubble ends with an emoji, two UTF-16 units: slicing by characters would cut the next bubble.
        let lead = try history().messages[2]
        #expect(lead.bubbles == [
            .words("I recommend one run per tool to start 🚀.", part: 0),
            .ask(question: "How big should the dev block be?", options: ["Lean", "Full", "Full, run 3 at a time"], part: 1, dismissed: false),
            .words("Tell me and I'll set it up.", part: 2),
        ])
    }

    @Test func showsAttachmentsAfterTheWords() throws {
        #expect(try history().messages[1].bubbles == [.words("Here's the shelf", part: 0), .image(attachmentId: "att1")])
    }

    @Test func dropsTheAnswerMarksFromStreamedWords() {
        #expect(ChatMessage.unmarked("[m12] [m14] Both done.\n[m15], Yes.") == "Both done.\nYes.")
    }

    @Test func readsTimestampsWithAndWithoutFractions() {
        #expect(Timestamp.date("2026-10-28T10:00:00Z") != nil)
        #expect(Timestamp.date("2026-10-28T10:00:05.120Z") != nil)
        #expect(Timestamp.date("yesterday") == nil)
    }
}
