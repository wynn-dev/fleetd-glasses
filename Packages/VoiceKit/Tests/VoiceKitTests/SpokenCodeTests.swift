import Testing
@testable import VoiceKit

@Suite struct SpokenCodeTests {
    @Test(arguments: [
        "123456", "482 913.", "4 8 2 9 1 3", "482-913", "4-8-2-9", "482,913", "7", "G-482913", "abcde-12345",
        "four eight two nine one three", "Four 8 2", "four-eight-two-nine", "forty-eight twenty-nine", "Double seven four two.", "for 8 to 9",
        "A7K9Q2", "a7k9q2", "A 7 K 9", "a seven K nine", "A7 K9 Q2", "A7K 9Q2.", "ABC 123", "Abc 123", "abc 123", "abc one two three",
        // Short words beside a number may be one too: that costs a yes.
        "Q4 2026", "Skip A7 K9", "Run 3",
    ])
    func aCodeByItself(said: String) {
        // The same in any capitals, with a name before or after, and with the words people put around one.
        for said in [said, said.uppercased(), said.lowercased(), said.capitalized] {
            #expect(SpokenCode.isAll(said, bots: bots), "\(said)")
            #expect(SpokenCode.isAll("Um, \(said) please", bots: bots), "\(said)")
            #expect(SpokenCode.isAll("The code is \(said)", bots: bots), "\(said)")
            #expect(SpokenCode.isAll("That's \(said)", bots: bots), "\(said)")
            for bot in ["Inventory", "inventry", "Tern Money", "tern"] {
                #expect(SpokenCode.isAll("\(bot), \(said)", bots: bots), "\(bot) \(said)")
                #expect(SpokenCode.isAll("Send \(said) to \(bot).", bots: bots), "\(said) \(bot)")
            }
        }
    }

    @Test(arguments: [
        "", "Skip it", "What's this for?", "Use 2 workers", "Two", "Forty-two", "Yes", "One more try", "Not that one", "One or two", "Oh my god",
        "Check the shipment", "Send it to inventory", "Tell inventory", "Order 12 of the A7 lamps", "Try Bean4Supply4Shop4Orders",
    ])
    func words(said: String) {
        for said in [said, said.uppercased(), said.lowercased()] { #expect(!SpokenCode.isAll(said, bots: bots), "\(said)") }
    }

    private let bots = ["Inventory", "Tern Money", "Seven Seas"]
}
