import Testing
@testable import VoiceKit

@Suite struct SpokenNumbersTests {
    @Test(arguments: [
        "123456", "482-913.", "DOC5", "a7k9q2", "ABCD one two", "ABCD-one-two", "ABCDE 12345", "The code is 123456",
        "The code is four eight two nine one three", "The code is 4 8 2 9 1 3", "Four eight two nine one three seven five six two",
        "Forty-two", "Run 3", "One million", "Set the budget to two billion", "Two hundred and five", "Double oh seven",
        "Three trillions", "Hundreds of thousands", "Two sixes", "The twenties and thirties",
        "Move the beans on shelf 12 next to the lamps by the door",
        "Use this code to finish signing in now that the page asks for it again four eight",
    ])
    func aMessageWithNumbers(said: String) {
        for said in [said, said.uppercased(), said.lowercased()] { #expect(SpokenNumbers.matter(in: said), "\(said)") }
    }

    /// Every number word, and its plural.
    @Test(arguments: [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen",
        "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty", "thirty", "forty", "fifty", "sixty",
        "seventy", "eighty", "ninety", "hundred", "thousand", "million", "billion", "trillion", "oh", "double", "triple",
    ])
    func everyNumberWord(word: String) {
        #expect(SpokenNumbers.matter(in: "One and \(word)"))
        #expect(SpokenNumbers.matter(in: "One and \(word)s"))
        #expect(!SpokenNumbers.matter(in: "The \(word) from before"))
    }

    @Test(arguments: ["", "One more try", "Check the shipment", "Not that one", "KXRT"])
    func anythingElse(said: String) {
        #expect(!SpokenNumbers.matter(in: said), "\(said)")
    }
}
