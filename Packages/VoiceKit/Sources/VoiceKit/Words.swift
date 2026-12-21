import Foundation

/// One spoken word of a transcript: lowercased, without accents or apostrophes ("What's" is `whats`), and where it
/// sits in the transcript, so the words after a command keep the person's own casing and punctuation.
struct Word: Equatable {
    let text: String
    let range: Range<String.Index>
}

enum Words {
    /// "Tell Fleet-D, ship it!" is `tell`, `fleet`, `d`, `ship`, `it`.
    static func split(_ source: String) -> [Word] {
        var words: [Word] = []
        var start: String.Index?
        var index = source.startIndex
        func close(at end: String.Index) {
            guard let from = start else { return }
            start = nil
            let text = fold(source[from..<end])
            if !text.isEmpty { words.append(Word(text: text, range: from..<end)) }
        }
        while index < source.endIndex {
            let character = source[index]
            if character.isLetter || character.isNumber || isApostrophe(character) {
                if start == nil { start = index }
            } else {
                close(at: index)
            }
            index = source.index(after: index)
        }
        close(at: source.endIndex)
        return words
    }

    static func texts(_ source: String) -> [String] { split(source).map(\.text) }

    /// A name or phrase as one comparable key: "Fleet D" and "fleetd" are both `fleetd`.
    static func key(_ source: String) -> String { texts(source).joined() }

    /// The transcript from `word` on, as the person said it, without the punctuation a command leaves behind
    /// ("Tell Engineering: ship it." leaves "Ship it.").
    static func rest(of source: String, from words: ArraySlice<Word>) -> String? {
        guard let first = words.first else { return nil }
        let tail = source[first.range.lowerBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard let initial = tail.first else { return nil }
        return initial.uppercased() + tail.dropFirst()
    }

    /// Just these words of the transcript, as the person said them.
    static func span(of source: String, _ words: ArraySlice<Word>) -> String? {
        guard let first = words.first, let last = words.last else { return nil }
        let text = source[first.range.lowerBound..<last.range.upperBound]
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    private static func isApostrophe(_ character: Character) -> Bool { character == "'" || character == "\u{2019}" }

    private static func fold(_ slice: Substring) -> String {
        String(slice.filter { !isApostrophe($0) })
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
    }

    /// How many single-character edits turn `a` into `b`.
    static func editDistance(_ a: String, _ b: String) -> Int {
        let left = Array(a), right = Array(b)
        if left.isEmpty { return right.count }
        if right.isEmpty { return left.count }
        var previous = Array(0...right.count)
        for (i, l) in left.enumerated() {
            var current = [i + 1]
            for (j, r) in right.enumerated() {
                current.append(min(previous[j] + (l == r ? 0 : 1), previous[j + 1] + 1, current[j] + 1))
            }
            previous = current
        }
        return previous[right.count]
    }

    /// Whether a recognizer could have heard `b` as `a`: the same, or words of at least `minimumLength` letters a
    /// letter off ("deploi" for "deploy"), two for long ones. Shorter words must match exactly.
    static func soundsLike(_ a: String, _ b: String, minimumLength: Int) -> Bool {
        if a == b { return true }
        let length = min(a.count, b.count)
        guard length >= minimumLength else { return false }
        return editDistance(a, b) <= (length >= 8 ? 2 : 1)
    }
}
