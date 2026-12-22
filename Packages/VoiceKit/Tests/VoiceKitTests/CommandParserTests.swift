import Testing
@testable import VoiceKit

/// One row of a table: what was said, and what it should mean.
struct Case: Sendable, CustomTestStringConvertible {
    let said: String
    let intent: VoiceIntent?
    init(_ said: String, _ intent: VoiceIntent?) {
        self.said = said
        self.intent = intent
    }
    var testDescription: String { "\"\(said)\"" }
}

private let bots = ["Atlas", "Fleetd", "Tern Money", "Engineering", "Meta"]
private let plain = VoiceContext(bots: bots)
private let approval = VoiceContext(bots: bots, pendingAsk: .approval)
private let options = ["Ship it now", "Wait for review", "Skip the flaky test"]
private let choice = VoiceContext(bots: bots, pendingAsk: .choice(options))
private let yesNo = VoiceContext(bots: bots, pendingAsk: .choice(["Yes, merge it", "No, hold off"]))

@Suite struct Messages {
    @Test(arguments: [
        Case("", nil),
        Case("   ", nil),
        Case("?!", nil),
        Case("Ship the release tonight.", .send("Ship the release tonight.", to: nil)),
        Case("  how is the build going  ", .send("how is the build going", to: nil)),
        Case("please", .send("please", to: nil)),
        // Commands are whole utterances: the same words inside a sentence are a message.
        Case("Cancel the deploy to staging", .send("Cancel the deploy to staging", to: nil)),
        Case("What's the status of the migration?", .send("What's the status of the migration?", to: nil)),
        Case("Repeat the last test run", .send("Repeat the last test run", to: nil)),
        // With no ask waiting, an answer is only words for the lead.
        Case("Approve", .send("Approve", to: nil)),
        Case("Option two", .send("Option two", to: nil)),
        Case("Yes go", .send("Yes go", to: nil)),
        Case("No", .send("No", to: nil)),
    ])
    func toTheCurrentBot(_ row: Case) {
        #expect(CommandParser.parse(row.said, context: plain) == row.intent)
    }

    @Test func worksWithNoContext() {
        #expect(CommandParser.parse("Tell Atlas to ship it") == .send("Tell Atlas to ship it", to: nil))
        #expect(CommandParser.parse("status") == .status)
    }
}

@Suite struct Addressing {
    @Test(arguments: [
        Case("Tell Atlas to ship it.", .send("Ship it.", to: "Atlas")),
        Case("tell atlas that the build is red", .send("The build is red", to: "Atlas")),
        Case("Tell Engineering: run the tests again", .send("Run the tests again", to: "Engineering")),
        Case("To Atlas: ship it", .send("Ship it", to: "Atlas")),
        Case("to engineering, what's left?", .send("What's left?", to: "Engineering")),
        Case("Ask Meta how the glasses build is going", .send("How the glasses build is going", to: "Meta")),
        Case("Ask Atlas to rebase the branch", .send("Rebase the branch", to: "Atlas")),
        Case("Hey Atlas, are you there?", .send("Are you there?", to: "Atlas")),
        Case("Message Engineering the deploy is done", .send("The deploy is done", to: "Engineering")),
        Case("Please tell Atlas to please ship it", .send("Ship it", to: "Atlas")),
        // The person's own words survive as said.
        Case("Tell Atlas you are doing GREAT, thanks!", .send("You are doing GREAT, thanks!", to: "Atlas")),
        // Names of several words, and names a recognizer splits or mishears.
        Case("Tell Tern Money to pay the invoice", .send("Pay the invoice", to: "Tern Money")),
        Case("Tell Fleet D to restart", .send("Restart", to: "Fleetd")),
        Case("tell fleet-d to restart", .send("Restart", to: "Fleetd")),
        Case("Tell fleeted to restart", .send("Restart", to: "Fleetd")),
        Case("Tell Enginering to slow down", .send("Slow down", to: "Engineering")),
        Case("Tell Engineerin a test is flaky", .send("A test is flaky", to: "Engineering")),
        Case("Tell turn money to pay the invoice", .send("Pay the invoice", to: "Tern Money")),
        Case("Tell Tern to pay the invoice", .send("Pay the invoice", to: "Tern Money")),
        Case("Ask Atlas", .switchBot("Atlas")),
        Case("To Meta", .switchBot("Meta")),
        Case("Switch to Engineering", .switchBot("Engineering")),
        Case("talk to tern money", .switchBot("Tern Money")),
        Case("Switch to enginering please", .switchBot("Engineering")),
        // Not a bot: the whole sentence is for the current one.
        Case("Tell me what's left", .send("Tell me what's left", to: nil)),
        // "Me to" is not a mishearing of Meta.
        Case("Ask me to approve it", .send("Ask me to approve it", to: nil)),
        Case("Ask me before you merge", .send("Ask me before you merge", to: nil)),
        Case("Tell Olympus to ship", .send("Tell Olympus to ship", to: nil)),
        Case("Ask the reviewer to look again", .send("Ask the reviewer to look again", to: nil)),
        Case("Switch to the staging database", .send("Switch to the staging database", to: nil)),
        // "To" opens plain sentences, so only an exact name counts after it.
        Case("To be fair, the tests were slow", .send("To be fair, the tests were slow", to: nil)),
        Case("To turn it off, use the flag", .send("To turn it off, use the flag", to: nil)),
        Case("To metal we go", .send("To metal we go", to: nil)),
    ])
    func anotherBot(_ row: Case) {
        #expect(CommandParser.parse(row.said, context: plain) == row.intent)
    }

    @Test func nearMissesNeedOneClearWinner() {
        let twins = VoiceContext(bots: ["Marta", "Marts"])
        #expect(CommandParser.parse("Tell Marte to go", context: twins) == .send("Tell Marte to go", to: nil))
        #expect(CommandParser.parse("Tell Marta to go", context: twins) == .send("Go", to: "Marta"))
    }

    @Test func aPronounIsNeverANearMiss() {
        let context = VoiceContext(bots: ["Theme", "Hero", "Is"])
        #expect(CommandParser.parse("Tell them to ship", context: context) == .send("Tell them to ship", to: nil))
        #expect(CommandParser.parse("Ask her to wait", context: context) == .send("Ask her to wait", to: nil))
        #expect(CommandParser.parse("Tell Theme to ship", context: context) == .send("Ship", to: "Theme"))
        // A near miss takes no more words than the name has.
        let atlas = VoiceContext(bots: ["Atlas"])
        #expect(CommandParser.parse("Ask at less cost", context: atlas) == .send("Ask at less cost", to: nil))
        #expect(CommandParser.parse("Ask at las to ship", context: atlas) == .send("Ship", to: "Atlas"))
    }

    @Test func leadingWordsNeedOneBot() {
        let terns = VoiceContext(bots: ["Tern Money", "Tern Travel"])
        #expect(CommandParser.parse("Tell Tern to pay", context: terns) == .send("Tell Tern to pay", to: nil))
        #expect(CommandParser.parse("Tell Tern Travel to book", context: terns) == .send("Book", to: "Tern Travel"))
    }

    @Test func theLongerNameWins() {
        let context = VoiceContext(bots: ["Tern", "Tern Money"])
        #expect(CommandParser.parse("Tell Tern Money to pay", context: context) == .send("Pay", to: "Tern Money"))
        #expect(CommandParser.parse("Tell Tern to pay", context: context) == .send("Pay", to: "Tern"))
    }
}

@Suite struct Approvals {
    @Test(arguments: [
        Case("Approve", .answer(.approve)),
        Case("approved.", .answer(.approve)),
        Case("Approve it", .answer(.approve)),
        Case("Yes", .answer(.approve)),
        Case("Yes, go.", .answer(.approve)),
        Case("Yes go ahead", .answer(.approve)),
        Case("yeah sure", .answer(.approve)),
        Case("Okay", .answer(.approve)),
        Case("OK, do it", .answer(.approve)),
        Case("Go for it", .answer(.approve)),
        Case("Yes please", .answer(.approve)),
        Case("Sounds good", .answer(.approve)),
        Case("That's fine", .answer(.approve)),
        Case("Deny", .answer(.deny)),
        Case("Denied.", .answer(.deny)),
        Case("No", .answer(.deny)),
        Case("No.", .answer(.deny)),
        Case("Nope", .answer(.deny)),
        Case("No way", .answer(.deny)),
        Case("No, don't", .answer(.deny)),
        Case("Don't do it", .answer(.deny)),
        Case("Do not do that", .answer(.deny)),
        Case("Reject it", .answer(.deny)),
        Case("No thanks", .answer(.deny)),
        Case("No, thank you", .answer(.deny)),
        Case("no no no", .answer(.deny)),
        // Anything more than a yes or a no is a message: an approval is never guessed.
        Case("Yes but run the tests first", .send("Yes but run the tests first", to: nil)),
        Case("No, wait for the review", .send("No, wait for the review", to: nil)),
        Case("Yes no", .send("Yes no", to: nil)),
        Case("Approve the other one instead", .send("Approve the other one instead", to: nil)),
        Case("Option one", .send("Option one", to: nil)),
        Case("I don't know yet", .send("I don't know yet", to: nil)),
        // Other commands still work while an approval waits.
        Case("Stop", .cancel),
        Case("Cancel", .cancel),
        Case("What did it say?", .repeatLast),
        Case("Status", .status),
        Case("Take a picture", .snapshot(caption: nil, to: nil)),
        Case("Tell Atlas to hold on", .send("Hold on", to: "Atlas")),
    ])
    func approveOrDeny(_ row: Case) {
        #expect(CommandParser.parse(row.said, context: approval) == row.intent)
    }
}

@Suite struct Choices {
    @Test(arguments: [
        Case("Option two", .answer(.option(1))),
        Case("option 2", .answer(.option(1))),
        Case("Option one.", .answer(.option(0))),
        Case("Number three", .answer(.option(2))),
        Case("Option to", .answer(.option(1))),
        Case("Option too", .answer(.option(1))),
        Case("Option won", .answer(.option(0))),
        Case("Two", .answer(.option(1))),
        Case("2", .answer(.option(1))),
        Case("The second one", .answer(.option(1))),
        Case("Second", .answer(.option(1))),
        Case("The first option", .answer(.option(0))),
        Case("the 3rd one", .answer(.option(2))),
        Case("The last one", .answer(.option(2))),
        Case("Last", .answer(.option(2))),
        Case("I'll go with the second one", .answer(.option(1))),
        Case("Let's go with option three please", .answer(.option(2))),
        Case("Pick two", .answer(.option(1))),
        Case("I'd like number one", .answer(.option(0))),
        Case("The answer is two", .answer(.option(1))),
        // A number the ask doesn't have is reported, not sent to the lead.
        Case("Option four", .noSuchOption(4)),
        Case("Option for", .noSuchOption(4)),
        Case("The fifth one", .noSuchOption(5)),
        Case("Seven", .noSuchOption(7)),
        // An option's own words.
        Case("Ship it now", .answer(.option(0))),
        Case("ship it now!", .answer(.option(0))),
        Case("Ship it", .answer(.option(0))),
        Case("Wait for review", .answer(.option(1))),
        Case("Wait", .answer(.option(1))),
        Case("Review", .answer(.option(1))),
        Case("Skip the flaky test", .answer(.option(2))),
        Case("Skip it", .answer(.option(2))),
        Case("the flaky test one", .answer(.option(2))),
        Case("I think we should skip the flaky test", .answer(.option(2))),
        Case("Let's wait for the review", .answer(.option(1))),
        Case("Skip the flakey tests", .answer(.option(2))),
        // Not an answer: a message, another bot, or another command.
        Case("It", .send("It", to: nil)),
        Case("Two of the tests are still red", .send("Two of the tests are still red", to: nil)),
        Case("What does the second one mean?", .send("What does the second one mean?", to: nil)),
        Case("Ship it tomorrow after the standup", .send("Ship it tomorrow after the standup", to: nil)),
        Case("Yes", .send("Yes", to: nil)),
        Case("Tell Atlas to skip the flaky test", .send("Skip the flaky test", to: "Atlas")),
        Case("Never mind", .cancel),
        Case("Say that again", .repeatLast),
        Case("What's running?", .status),
        Case("Look at this", .snapshot(caption: nil, to: nil)),
    ])
    func pickAnOption(_ row: Case) {
        #expect(CommandParser.parse(row.said, context: choice) == row.intent)
    }

    @Test(arguments: [
        Case("Yes", .answer(.option(0))),
        Case("Yeah, go ahead", .answer(.option(0))),
        Case("Okay", .answer(.option(0))),
        Case("Merge it", .answer(.option(0))),
        Case("No", .answer(.option(1))),
        Case("Nope", .answer(.option(1))),
        Case("Hold off", .answer(.option(1))),
        Case("Option two", .answer(.option(1))),
        Case("Maybe", .send("Maybe", to: nil)),
    ])
    func yesOrNoQuestion(_ row: Case) {
        #expect(CommandParser.parse(row.said, context: yesNo) == row.intent)
    }

    @Test func wordsInsideANoNeverPickIt() {
        let ship = VoiceContext(pendingAsk: .choice(["Yes, ship", "No, do not go ahead"]))
        #expect(CommandParser.parse("Go ahead", context: ship) == .answer(.option(0)))
        #expect(CommandParser.parse("Ahead", context: ship) == .send("Ahead", to: nil))
        #expect(CommandParser.parse("Yes", context: ship) == .answer(.option(0)))
        #expect(CommandParser.parse("Ship", context: ship) == .answer(.option(0)))
        #expect(CommandParser.parse("No", context: ship) == .answer(.option(1)))
        #expect(CommandParser.parse("No, do not go ahead", context: ship) == .answer(.option(1)))
        #expect(CommandParser.parse("Option two", context: ship) == .answer(.option(1)))

        let allow = VoiceContext(pendingAsk: .choice(["Allow it", "Do not approve"]))
        #expect(CommandParser.parse("Approve", context: allow) == .answer(.option(0)))
        #expect(CommandParser.parse("Approve it", context: allow) == .answer(.option(0)))
        #expect(CommandParser.parse("Do not approve", context: allow) == .answer(.option(1)))

        // With no other option to mean, the words are a message: never the opposite answer.
        let deploy = VoiceContext(pendingAsk: .choice(["Hold for now", "No deploy today"]))
        #expect(CommandParser.parse("Deploy", context: deploy) == .send("Deploy", to: nil))
        #expect(CommandParser.parse("Deploy today", context: deploy) == .send("Deploy today", to: nil))
        #expect(CommandParser.parse("No deploy today", context: deploy) == .answer(.option(1)))
        let wait = VoiceContext(pendingAsk: .choice(["Okay, don't ship", "Ship"]))
        #expect(CommandParser.parse("Okay", context: wait) == .send("Okay", to: nil))
        #expect(CommandParser.parse("Ship", context: wait) == .answer(.option(1)))
    }

    @Test func aNotFromThePersonNeverPicksByLooseWords() {
        // Which words a "not" turns around is beyond matching words, so the lead gets them as a message.
        let tests = VoiceContext(pendingAsk: .choice(["Yes, ship without tests", "No, wait for tests"]))
        #expect(CommandParser.parse("Don\u{2019}t ship", context: tests) == .send("Don\u{2019}t ship", to: nil))
        #expect(CommandParser.parse("Don't wait", context: tests) == .send("Don't wait", to: nil))
        #expect(CommandParser.parse("Do not ship without tests", context: tests) == .send("Do not ship without tests", to: nil))
        #expect(CommandParser.parse("Without tests", context: tests) == .answer(.option(0)))
        // "With" is no lead-in beside a "without": the opposite option is never picked.
        #expect(CommandParser.parse("Ship with tests", context: tests) == .send("Ship with tests", to: nil))
        #expect(CommandParser.parse("Ship without tests", context: tests) == .answer(.option(0)))
        #expect(CommandParser.parse("Wait", context: tests) == .answer(.option(1)))
        #expect(CommandParser.parse("No", context: tests) == .answer(.option(1)))
        #expect(CommandParser.parse("Yes", context: tests) == .answer(.option(0)))

        let hold = VoiceContext(pendingAsk: .choice(["Ship, don't wait", "Hold"]))
        #expect(CommandParser.parse("Don't ship", context: hold) == .send("Don't ship", to: nil))
        #expect(CommandParser.parse("Don't wait", context: hold) == .send("Don't wait", to: nil))
        #expect(CommandParser.parse("Never ship", context: hold) == .send("Never ship", to: nil))
        #expect(CommandParser.parse("Ship, don't wait", context: hold) == .answer(.option(0)))
        #expect(CommandParser.parse("Hold", context: hold) == .answer(.option(1)))

        let ship = VoiceContext(pendingAsk: .choice(["Yes, ship", "No, do not go ahead"]))
        #expect(CommandParser.parse("Don't go ahead", context: ship) == .send("Don't go ahead", to: nil))
    }

    @Test func wordsSharedByTwoOptionsPickNeither() {
        let context = VoiceContext(pendingAsk: .choice(["Merge now", "Merge after review"]))
        #expect(CommandParser.parse("Merge", context: context) == .send("Merge", to: nil))
        #expect(CommandParser.parse("Now", context: context) == .answer(.option(0)))
        #expect(CommandParser.parse("After review", context: context) == .answer(.option(1)))
        #expect(CommandParser.parse("Merge now", context: context) == .answer(.option(0)))
    }

    @Test(arguments: [
        Case("Full run three at a time", .answer(.option(2))),
        Case("Full, run 3 at a time", .answer(.option(2))),
        Case("Run three at a time", .answer(.option(2))),
        Case("Full", .answer(.option(1))),
        Case("Option three", .answer(.option(2))),
        Case("Run one at a time", .send("Run one at a time", to: nil)),
        Case("Run one", .send("Run one", to: nil)),
        Case("The lean one", .answer(.option(0))),
        Case("The lean one please", .answer(.option(0))),
    ])
    func aNumberSaidOrWrittenMatchesTheOptionEitherWay(_ row: Case) {
        // A recognizer writes "three" or "3" as it likes; the option may say either.
        let context = VoiceContext(pendingAsk: .choice(["Lean", "Full", "Full, run 3 at a time"]))
        #expect(CommandParser.parse(row.said, context: context) == row.intent)
        let spelled = VoiceContext(pendingAsk: .choice(["Lean", "Full", "Full, run three at a time"]))
        #expect(CommandParser.parse(row.said, context: spelled) == row.intent)
    }

    @Test(arguments: [
        Case("Run one at a time", .answer(.option(0))),
        Case("Run one", .answer(.option(0))),
        Case("Run 1 at a time", .answer(.option(0))),
        Case("Run three at a time", .answer(.option(1))),
        Case("Run 3 at a time", .answer(.option(1))),
        Case("The three at a time one", .answer(.option(1))),
    ])
    func oneIsAQuantityBesideOptionsWithNumbers(_ row: Case) {
        // "One" is no lead-in here: it tells one at a time from three at a time.
        let context = VoiceContext(pendingAsk: .choice(["Full, run 1 at a time", "Full, run 3 at a time"]))
        #expect(CommandParser.parse(row.said, context: context) == row.intent)
        let spelled = VoiceContext(pendingAsk: .choice(["Full, run one at a time", "Full, run three at a time"]))
        #expect(CommandParser.parse(row.said, context: spelled) == row.intent)
    }

    @Test func anOptionOutranksACommandOnlyWhenSaidExactly() {
        let context = VoiceContext(pendingAsk: .choice(["Cancel", "Cancel the release and tell the team", "Status"]))
        #expect(CommandParser.parse("Cancel", context: context) == .answer(.option(0)))
        #expect(CommandParser.parse("Status", context: context) == .answer(.option(2)))
        #expect(CommandParser.parse("Never mind", context: context) == .cancel)
        #expect(CommandParser.parse("Cancel that", context: context) == .cancel)
    }

    @Test func everyOptionOfSixIsReachable() {
        let six = ["Alpha", "Bravo", "Charlie", "Delta", "Echo", "Foxtrot"]
        let context = VoiceContext(pendingAsk: .choice(six))
        let numbers = ["one", "two", "three", "four", "five", "six"]
        let ranks = ["first", "second", "third", "fourth", "fifth", "sixth"]
        for index in six.indices {
            #expect(CommandParser.parse("option \(numbers[index])", context: context) == .answer(.option(index)))
            #expect(CommandParser.parse("option \(index + 1)", context: context) == .answer(.option(index)))
            #expect(CommandParser.parse("the \(ranks[index]) one", context: context) == .answer(.option(index)))
            #expect(CommandParser.parse(six[index].lowercased(), context: context) == .answer(.option(index)))
        }
        #expect(CommandParser.parse("the last one", context: context) == .answer(.option(5)))
    }
}

@Suite struct Snapshots {
    @Test(arguments: [
        Case("Take a picture", .snapshot(caption: nil, to: nil)),
        Case("Take a picture.", .snapshot(caption: nil, to: nil)),
        Case("take a photo please", .snapshot(caption: nil, to: nil)),
        Case("Snap a pic", .snapshot(caption: nil, to: nil)),
        Case("Take another picture", .snapshot(caption: nil, to: nil)),
        Case("Can you take a picture?", .snapshot(caption: nil, to: nil)),
        Case("Snapshot", .snapshot(caption: nil, to: nil)),
        Case("Look at this", .snapshot(caption: nil, to: nil)),
        Case("Look at that!", .snapshot(caption: nil, to: nil)),
        Case("Take a picture of this", .snapshot(caption: nil, to: nil)),
        Case("Take a picture and ask what's wrong with this wiring", .snapshot(caption: "What's wrong with this wiring", to: nil)),
        Case("Take a picture and ask them to fix the layout", .snapshot(caption: "Fix the layout", to: nil)),
        Case("Take a photo saying this is the broken screen", .snapshot(caption: "This is the broken screen", to: nil)),
        Case("Take a picture with the caption standup notes", .snapshot(caption: "Standup notes", to: nil)),
        Case("Take a picture of the whiteboard", .snapshot(caption: "The whiteboard", to: nil)),
        Case("Take a picture of this and ask if the diagram is right", .snapshot(caption: "If the diagram is right", to: nil)),
        Case("Take a picture, is this the right cable?", .snapshot(caption: "Is this the right cable?", to: nil)),
        // Words said with "look at this" read well beside the picture, so they stay whole.
        Case("Look at this error on the screen", .snapshot(caption: "Look at this error on the screen", to: nil)),
        Case("Look at this and tell me what's wrong", .snapshot(caption: "Look at this and tell me what's wrong", to: nil)),
        Case("What am I looking at?", .snapshot(caption: "What am I looking at?", to: nil)),
        Case("What's this?", .snapshot(caption: "What's this?", to: nil)),
        Case("What do you see", .snapshot(caption: "What do you see", to: nil)),
        // For another bot.
        Case("Take a picture for Atlas", .snapshot(caption: nil, to: "Atlas")),
        Case("Send a picture to Engineering", .snapshot(caption: nil, to: "Engineering")),
        Case("Take a picture and send it to Tern Money", .snapshot(caption: nil, to: "Tern Money")),
        Case("Send a photo to Atlas and ask what this part is", .snapshot(caption: "What this part is", to: "Atlas")),
        Case("Tell Atlas to take a picture", .snapshot(caption: nil, to: "Atlas")),
        Case("Tell Atlas to look at this", .snapshot(caption: nil, to: "Atlas")),
        Case("Ask Engineering what is this", .snapshot(caption: "What is this", to: "Engineering")),
        Case("Hey Atlas, look at this dashboard", .snapshot(caption: "Look at this dashboard", to: "Atlas")),
        // The bot is named after what the picture shows.
        Case("Take a picture of the whiteboard and send it to Atlas", .snapshot(caption: "The whiteboard", to: "Atlas")),
        Case("Take a picture of the whiteboard for Atlas", .snapshot(caption: "The whiteboard", to: "Atlas")),
        Case("Take a picture of this and send it to Atlas", .snapshot(caption: nil, to: "Atlas")),
        Case("Take a picture and ask what's wrong, then send it to Engineering", .snapshot(caption: "What's wrong", to: "Engineering")),
        Case("Take a picture of the board, send that to Tern and ask if it's right", .snapshot(caption: "The board. If it's right", to: "Tern Money")),
        Case("Look at this and send it to Atlas", .snapshot(caption: nil, to: "Atlas")),
        Case("Look at this wiring and send it to Atlas", .snapshot(caption: "Look at this wiring", to: "Atlas")),
        Case("Send a photo of the bill to Tern Money and ask what it costs", .snapshot(caption: "The bill. What it costs", to: "Tern Money")),
        Case("Send a picture of the rack to Engineering", .snapshot(caption: "The rack", to: "Engineering")),
        Case("Send a photo of the invoice and receipt to Atlas", .snapshot(caption: "The invoice and receipt", to: "Atlas")),
        Case("Send a photo of the receipt with the total to Atlas", .snapshot(caption: "The receipt with the total", to: "Atlas")),
        Case("Take a picture of the invoice, the receipt and the total for Atlas", .snapshot(caption: "The invoice, the receipt and the total", to: "Atlas")),
        // "Send it to …" outranks a name in what the picture is of.
        Case("Take a picture of the report for Engineering and send it to Atlas", .snapshot(caption: "The report for Engineering", to: "Atlas")),
        // A "not" after the name refuses no one.
        Case("Take a picture for Atlas, not Engineering", .snapshot(caption: "Not Engineering", to: "Atlas")),
        // A bot named inside the caption is only a word of it: the current bot gets the picture.
        Case("Take a picture and ask if this is ready for Engineering", .snapshot(caption: "If this is ready for Engineering", to: nil)),
        Case("Take a picture of the chart and ask what it means for Engineering", .snapshot(caption: "The chart and ask what it means for Engineering", to: nil)),
        Case("Take a picture and ask if I should send it to Engineering", .snapshot(caption: "If I should send it to Engineering", to: nil)),
        Case("Look at this error and check if it applies to Engineering", .snapshot(caption: "Look at this error and check if it applies to Engineering", to: nil)),
        // A lead already addressed gets the picture, whoever else is named after.
        Case("Tell Atlas to take a picture and ask if this is ready for Engineering", .snapshot(caption: "If this is ready for Engineering", to: "Atlas")),
        Case("Tell Atlas to look at this error and check if it applies to Engineering", .snapshot(caption: "Look at this error and check if it applies to Engineering", to: "Atlas")),
        Case("Tell Atlas to take a picture and send it to Engineering", .snapshot(caption: "Send it to Engineering", to: "Atlas")),
        Case("Tell Atlas to take a picture of the bill for Tern Money", .snapshot(caption: "The bill for Tern Money", to: "Atlas")),
        // "To" and "for" that name no one are part of the caption.
        Case("Take a picture of the door to the garage", .snapshot(caption: "The door to the garage", to: nil)),
        Case("Take a picture for the record", .snapshot(caption: "For the record", to: nil)),
        Case("Take a shot of this", .snapshot(caption: nil, to: nil)),
        // Someone is to get the picture and they are no bot: no picture is taken, the words go as a message.
        Case("Send a photo to the team", .send("Send a photo to the team", to: nil)),
        Case("Take a picture and send it to Olympus", .send("Take a picture and send it to Olympus", to: nil)),
        Case("Take a picture of the whiteboard and send it to Olympus", .send("Take a picture of the whiteboard and send it to Olympus", to: nil)),
        Case("Look at this and send it to Olympus", .send("Look at this and send it to Olympus", to: nil)),
        Case("Send a photo of the bill to Olympus", .send("Send a photo of the bill to Olympus", to: nil)),
        Case("Send a photo of the invoice and receipt to Olympus", .send("Send a photo of the invoice and receipt to Olympus", to: nil)),
        // Two names, or a name inside a question: who gets it is unclear, so no picture.
        Case("Send a photo of the report for Engineering to Atlas", .send("Send a photo of the report for Engineering to Atlas", to: nil)),
        Case("Take a picture of this cable, is it right for Atlas?", .send("Take a picture of this cable, is it right for Atlas?", to: nil)),
        Case("Send a photo of the bill to Olympus and ask what it costs", .send("Send a photo of the bill to Olympus and ask what it costs", to: nil)),
        // A name after a "not" is who must not get it: no picture. No pause and no "and" in between changes that,
        // so a "not" that only describes the picture costs the picture too.
        Case("Take a picture for Engineering but don’t, um, send it to Atlas", .send("Take a picture for Engineering but don’t, um, send it to Atlas", to: nil)),
        Case("Take a picture for Engineering but don't go ahead and send it to Atlas", .send("Take a picture for Engineering but don't go ahead and send it to Atlas", to: nil)),
        Case("Take a picture for Engineering but do not send it to Atlas", .send("Take a picture for Engineering but do not send it to Atlas", to: nil)),
        Case("Take a picture for Engineering, do not, um, send it to Atlas", .send("Take a picture for Engineering, do not, um, send it to Atlas", to: nil)),
        Case("Take a picture and ask what's wrong, but don't, um, send it to Atlas", .send("Take a picture and ask what's wrong, but don't, um, send it to Atlas", to: nil)),
        Case("Take a picture of the bill without sending it to Atlas", .send("Take a picture of the bill without sending it to Atlas", to: nil)),
        Case("Take a picture of the bill for everyone except for Atlas", .send("Take a picture of the bill for everyone except for Atlas", to: nil)),
        Case("Take a picture of the part that's not working and send it to Atlas", .send("Take a picture of the part that's not working and send it to Atlas", to: nil)),
        Case("Take a picture and ask why it doesn't work, then send it to Atlas", .send("Take a picture and ask why it doesn't work, then send it to Atlas", to: nil)),
        Case("Take a picture for Engineering but don't send it to Atlas", .send("Take a picture for Engineering but don't send it to Atlas", to: nil)),
        Case("Take a photo of the receipt, not for Atlas", .send("Take a photo of the receipt, not for Atlas", to: nil)),
        Case("Take a picture, I don't want to send it to Atlas", .send("Take a picture, I don't want to send it to Atlas", to: nil)),
        Case("Take a picture but never send it to Atlas", .send("Take a picture but never send it to Atlas", to: nil)),
        Case("Look at this but don't send it to Atlas", .send("Look at this but don't send it to Atlas", to: nil)),
        // Not a snapshot.
        Case("Take a shot at fixing the tests", .send("Take a shot at fixing the tests", to: nil)),
        Case("Take a shot", .send("Take a shot", to: nil)),
        Case("Take a break", .send("Take a break", to: nil)),
        Case("Take the picture out of the README", .send("Take the picture out of the README", to: nil)),
        Case("Send a message to the team", .send("Send a message to the team", to: nil)),
        Case("What is this test doing?", .send("What is this test doing?", to: nil)),
        Case("Did you look at this yet?", .send("Did you look at this yet?", to: nil)),
    ])
    func takeAPicture(_ row: Case) {
        #expect(CommandParser.parse(row.said, context: plain) == row.intent)
    }
}

extension Snapshots {
    @Test(arguments: [
        "Send a photo to Tern",
        "Take a picture for Tern",
        "Take a picture and send it to Tern",
        "Take a picture of the whiteboard and send it to Tern",
        "Take a picture of the whiteboard for Tern",
        "Send a photo of the bill to Tern and ask what it costs",
        "Send a photo of the invoice and receipt to Tern",
        "Take a picture of the bill to Tern and ask what it costs",
        "Look at this for Tern",
    ])
    func aNameTwoBotsShareSendsNoPicture(_ said: String) {
        let terns = VoiceContext(bots: ["Atlas", "Tern Money", "Tern Travel", "Engineering"])
        #expect(CommandParser.parse(said, context: terns) == .send(said, to: nil))
    }

    @Test func theFullNameOfOneOfThemDoes() {
        let terns = VoiceContext(bots: ["Atlas", "Tern Money", "Tern Travel", "Engineering"])
        #expect(CommandParser.parse("Send a photo to Tern Travel", context: terns) == .snapshot(caption: nil, to: "Tern Travel"))
        #expect(CommandParser.parse("Take a picture of the bill for Tern Money", context: terns) == .snapshot(caption: "The bill", to: "Tern Money"))
    }
}

@Suite struct FixedCommands {
    @Test(arguments: [
        Case("Repeat", .repeatLast),
        Case("Repeat that.", .repeatLast),
        Case("Say that again", .repeatLast),
        Case("What did it say?", .repeatLast),
        Case("What did they say", .repeatLast),
        Case("What did you say?", .repeatLast),
        Case("What was that?", .repeatLast),
        Case("One more time please", .repeatLast),
        Case("Status", .status),
        Case("Status report", .status),
        Case("What's running?", .status),
        Case("What\u{2019}s running", .status),
        Case("Whats running", .status),
        Case("What is running?", .status),
        Case("What's the status?", .status),
        Case("What's going on?", .status),
        Case("Is anything running?", .status),
        Case("Cancel", .cancel),
        Case("Cancel that", .cancel),
        Case("Never mind", .cancel),
        Case("Nevermind.", .cancel),
        Case("Forget it", .cancel),
        Case("Stop", .cancel),
        Case("STOP!", .cancel),
        Case("Um, stop please", .cancel),
        Case("Be quiet", .cancel),
    ])
    func wholeUtterances(_ row: Case) {
        #expect(CommandParser.parse(row.said, context: plain) == row.intent)
    }
}

@Suite struct WordSplitting {
    @Test func wordsLoseCaseAccentsAndApostrophes() {
        #expect(Words.texts("What's up, Café-Bot?") == ["whats", "up", "cafe", "bot"])
        #expect(Words.texts("  ...  ") == [])
        #expect(Words.key("Fleet D") == "fleetd")
    }

    @Test(arguments: [("", "", 0), ("a", "", 1), ("kitten", "sitting", 3), ("fleetd", "fleeted", 1), ("tern", "turn", 1)])
    func editDistance(_ a: String, _ b: String, _ distance: Int) {
        #expect(Words.editDistance(a, b) == distance)
        #expect(Words.editDistance(b, a) == distance)
    }
}
