import Testing
@testable import VoiceKit

@Suite struct SpokenNumbersTests {
    @Test(arguments: [
        "123456", "482-913.", "DOC5", "a7k9q2", "ABCD one two", "ABCD-one-two", "ABCDE 12345", "The code is 123456",
        "The code is four eight two nine one three", "The code is 4 8 2 9 1 3", "Four eight two nine one three seven five six two",
        "Forty-two", "Run 3", "One two three four five six seven eight words and one two",
    ])
    func aShortMessageWithNumbers(said: String) {
        for said in [said, said.uppercased(), said.lowercased()] { #expect(SpokenNumbers.matter(in: said), "\(said)") }
    }

    @Test(arguments: [
        "", "One more try", "Check the shipment", "Not that one", "KXRT",
        "Move the beans on shelf 12 next to the lamps by the door",
    ])
    func anythingElse(said: String) {
        #expect(!SpokenNumbers.matter(in: said), "\(said)")
    }
}
