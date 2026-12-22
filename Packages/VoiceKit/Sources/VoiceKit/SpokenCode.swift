/// Tells a code said by itself ("482 913", "a7k9q2", "four eight two nine") from words. How the recognizer wrote it
/// doesn't matter: capitals, spaces, hyphens, full stops, digits or number words. When in doubt it is a code: "Q4 2026" is.
public enum SpokenCode {
    /// Whether what was said is only a code: digits, or short groups of letters and digits. A bot's name and the words
    /// around a code ("send … to inventory", "the code is …") don't count.
    public static func isAll(_ said: String, bots: [String] = []) -> Bool {
        // "abcde-12345" is one group.
        let groups = said.split(whereSeparator: \.isWhitespace).map { $0.contains(where: \.isNumber) ? $0.filter { $0 != "-" } : String($0) }
        var heard = Words.split(groups.joined(separator: " "))[...]
        var parts: [String] = []
        while let word = heard.first?.text {
            if !numbers.contains(word), let name = BotNames.match(heard, in: bots, loose: true) {
                heard = heard.dropFirst(name.count)
                continue
            }
            if !around.contains(word) { parts.append(numbers.contains(word) ? "0" : word) }
            heard = heard.dropFirst()
        }
        // "One more try" is words; "four eight two" is a code.
        guard said.contains(where: \.isNumber) || parts.filter({ $0.count == 1 }).count > 2 else { return false }
        let run = parts.joined()
        guard run.contains(where: \.isNumber) else { return false }
        return run.allSatisfy(\.isNumber)
            || (4...12).contains(run.count) && parts.allSatisfy { $0.count <= 4 || $0.contains(where: \.isNumber) }
    }

    private static let numbers: Set<String> = [
        "zero", "oh", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
        "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty", "thirty", "forty",
        "fifty", "sixty", "seventy", "eighty", "ninety", "hundred", "thousand", "double", "triple",
    ]
    private static let around: Set<String> = [
        "tell", "ask", "to", "hey", "message", "ping", "send", "for", "the", "my", "code", "is", "it", "its", "thats", "heres", "please", "um", "uh", "er", "hmm",
    ]
}
