/// Tells a message with a number in it: numbers are what the recognizer mishears most, and may be a code.
public enum SpokenNumbers {
    /// Whether it has a digit or at least two number words, however long it is.
    public static func matter(in said: String) -> Bool {
        said.contains(where: \.isNumber) || Words.texts(said).count { numbers.contains($0) } > 1
    }

    /// Each with its plural: "hundreds", "sixes", "twenties".
    private static let numbers = Set<String>([
        "zero", "oh", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
        "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty", "thirty", "forty",
        "fifty", "sixty", "seventy", "eighty", "ninety", "hundred", "thousand", "million", "billion", "trillion", "double", "triple",
    ].flatMap { [$0, $0 + "s", $0 + "es", $0.hasSuffix("y") ? String($0.dropLast()) + "ies" : $0] })
}
