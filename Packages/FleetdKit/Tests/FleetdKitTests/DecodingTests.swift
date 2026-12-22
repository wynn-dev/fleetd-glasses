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
        #expect(try history().messages[3].parts?[1].block == .card(.other(kind: "chart", words: [])))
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
        #expect(try history().messages[1].bubbles == [.words("Here's the shelf", part: 0), .image([Picture(attachmentId: "att1", name: "Photo.jpg", mime: "image/jpeg", bytes: 48211, width: 1200, height: 900)], part: nil)])
    }

    @Test func aPictureOrCardAfterAQuestionIsItsOwnPart() throws {
        let json = #"{"messageId":"m1","projectRef":{"machineId":"devbox","projectId":"bakery"},"seq":1,"author":"lead","state":"final","text":"Which oven?","createdAt":"2026-10-28T12:00:00Z","parts":[{"start":0,"end":11,"block":{"v":1,"kind":"ask","question":"Which oven?","options":["Left","Right"]}},{"start":11,"end":11,"block":{"v":1,"kind":"image","attachmentId":"att1"}},{"start":11,"end":11,"block":{"v":1,"kind":"chart"}}],"attachments":[{"attachmentId":"att2","name":"Oven.jpg","mime":"image/jpeg","bytes":1}]}"#
        let message = try JSONDecoder().decode(ChatMessage.self, from: Data(json.utf8))
        // A reply to the picture must not name, and so answer, the question.
        #expect(message.bubbles.map(\.part) == [0, 1, 2, nil])
    }

    @Test func dropsTheAnswerMarksFromStreamedWords() {
        #expect(ChatMessage.unmarked("[m12] [m14] Both done.\n[m15], Yes.") == "Both done.\nYes.")
    }

    @Test func readsTimestampsWithAndWithoutFractions() {
        #expect(Timestamp.date("2026-10-28T10:00:00Z") != nil)
        #expect(Timestamp.date("2026-10-28T10:00:05.120Z") != nil)
        #expect(Timestamp.date("yesterday") == nil)
    }

    @Test func showsWhereAnApprovalRunsAndWhatRunsWhole() throws {
        let json = #"{"kind":"command_approval","requestId":"Q9","machineId":"m1","state":"open","taskGated":{"argv":["git","commit","-m","Fix the shelf's count"],"class":"write","cwd":"/srv/inventory","reason":"Commit the fix","timeoutSec":60,"confirmationId":"c1","machineId":"m2","machineName":"Studio Mac","taskId":"t1"}}"#
        guard case .approval(let approval) = try JSONDecoder().decode(ChatInlineItem.self, from: Data(json.utf8)) else { Issue.record("not an approval"); return }
        #expect(approval.place == "On Studio Mac, in /srv/inventory")
        #expect(approval.command == #"git commit -m 'Fix the shelf'\''s count'"#)
        #expect(approval.approvableHere)
    }

    @Test func leavesWhatItCantShowWholeToTheFleetdApp() throws {
        let preview = #"{"kind":"command_approval","requestId":"Q10","machineId":"m1","state":"open","permission":{"requestId":"r","threadId":"t","toolName":"gmail_send","summary":"Send an email","input":{"to":"kim@example.com"},"preview":{"kind":"email"}}}"#
        let input = #"{"kind":"command_approval","requestId":"Q11","machineId":"m1","state":"open","permission":{"requestId":"r","threadId":"t","toolName":"Bash","summary":"Run a command","input":{"command":"rm -rf build"}}}"#
        let purchase = #"{"kind":"command_approval","requestId":"Q12","machineId":"m1","state":"open","purchase":{"shop":{"name":"Shop"}}}"#
        let approvals = try [preview, input, purchase].map { text -> CommandApproval in
            guard case .approval(let approval) = try JSONDecoder().decode(ChatInlineItem.self, from: Data(text.utf8)) else { throw HubError(code: "", message: "") }
            return approval
        }
        #expect(approvals.map(\.approvableHere) == [false, true, false])
        // A tool's input is shown as it runs.
        #expect(approvals[1].command == "Bash\n{\n  \"command\" : \"rm -rf build\"\n}")
    }
}
