import Testing
@testable import VoiceKit

@Suite struct SpokenCodeTests {
    @Test(arguments: ["123456", "482 913.", "4 8 2 9 1 3", "482-913", "four eight two nine one three", "Four 8 2", "7", "A7K9Q2", "G-482913", "A 7 K 9", "a seven K nine"])
    func aCodeByItself(said: String) {
        #expect(SpokenCode.isAll(said))
    }

    @Test(arguments: ["", "Skip it", "What's this for?", "The code is 123456", "Use 2 workers", "Two", "Yes", "Q4 2026", "Order 12 of the A7 lamps", "Try Bean4Supply4Shop4Orders"])
    func words(said: String) {
        #expect(!SpokenCode.isAll(said))
    }
}
