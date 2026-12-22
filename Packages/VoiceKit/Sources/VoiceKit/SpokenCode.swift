/// Tells a code said by itself ("482 913", "A7K9Q2", "four eight two nine") from words.
public enum SpokenCode {
    /// Whether what was said is only a code: digits, or one short run of letters and digits, spelled out or not.
    public static func isAll(_ said: String) -> Bool {
        let parts = said.split(whereSeparator: \.isWhitespace).map { $0.filter { $0.isLetter || $0.isNumber } }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return false }
        let digits = parts.map { names[$0.lowercased()] ?? $0 }
        let run = digits.joined()
        if run.allSatisfy(\.isNumber) {
            // "Two" may be a word; "four eight two" is a code.
            return parts.count > 2 || parts.contains { $0.allSatisfy(\.isNumber) }
        }
        let isOneRun = parts.count == 1 || digits.allSatisfy { $0.count == 1 || $0.allSatisfy(\.isNumber) }
        return isOneRun && (4...12).contains(run.count) && run.contains(where: \.isNumber)
    }

    private static let names = ["zero": "0", "oh": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7", "eight": "8", "nine": "9"]
}
