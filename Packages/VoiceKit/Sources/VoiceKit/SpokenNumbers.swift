/// Tells a short message with a number in it: numbers are what the recognizer mishears most, and may be a code.
public enum SpokenNumbers {
    /// Whether it has a digit or at least two number words, among at most eight words that aren't numbers.
    public static func matter(in said: String) -> Bool {
        let words = Words.split(said).map(\.text)
        let digits = words.count { $0.contains(where: \.isNumber) }
        let spelled = words.count { numbers.contains($0) }
        return (digits > 0 || spelled > 1) && words.count - digits - spelled <= 8
    }

    private static let numbers: Set<String> = [
        "zero", "oh", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
        "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty", "thirty", "forty",
        "fifty", "sixty", "seventy", "eighty", "ninety", "hundred", "thousand", "double", "triple",
    ]
}
