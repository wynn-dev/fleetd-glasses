import Foundation

/// Measures words as the display draws them (Noto Sans), to page a long reply, shorten a name and keep lines still
/// while words arrive. Exact for Latin text; other scripts are taken as wide as they can be.
public enum GlassesText {
    public enum Style: Sendable {
        case heading, body, meta

        public var size: Double {
            switch self {
            case .heading: 40
            case .body: 28
            case .meta: 22
            }
        }

        public var lineHeight: Double {
            switch self {
            case .heading: 48
            case .body: 36
            case .meta: 31
            }
        }
    }

    /// Noto Sans' advance widths for " " to "~", in thousandths of the size.
    private static let regular: [Int] = [260, 269, 408, 646, 572, 831, 732, 225, 300, 300, 551, 572, 268, 322, 268, 372, 572, 572, 572, 572, 572, 572, 572, 572, 572, 572, 268, 268, 572, 572, 572, 434, 899, 639, 650, 632, 730, 556, 519, 728, 741, 339, 273, 619, 524, 907, 760, 781, 605, 781, 622, 549, 556, 731, 600, 930, 586, 566, 572, 329, 372, 329, 572, 444, 281, 561, 615, 480, 615, 564, 344, 615, 618, 258, 258, 534, 258, 935, 618, 605, 615, 615, 413, 479, 361, 618, 508, 786, 529, 510, 470, 380, 551, 380, 572]
    private static let bold: [Int] = [260, 286, 472, 646, 572, 901, 750, 266, 339, 339, 545, 572, 285, 322, 285, 413, 572, 572, 572, 572, 572, 572, 572, 572, 572, 572, 285, 285, 572, 572, 572, 477, 897, 690, 672, 637, 740, 560, 549, 724, 765, 389, 331, 664, 565, 943, 813, 796, 628, 796, 660, 551, 579, 756, 650, 967, 667, 624, 579, 331, 413, 331, 572, 411, 362, 604, 633, 514, 633, 591, 387, 633, 657, 305, 305, 620, 305, 982, 657, 619, 633, 633, 454, 497, 434, 657, 569, 856, 578, 569, 488, 394, 551, 394, 572]

    private static func width(_ character: Character, _ style: Style) -> Double {
        let table = style == .heading ? bold : regular
        guard let scalar = character.unicodeScalars.first else { return 0 }
        if character.unicodeScalars.count == 1, (32...126).contains(scalar.value) {
            return Double(table[Int(scalar.value) - 32]) / 1000 * style.size
        }
        // An accented Latin letter is as wide as its plain one.
        if let plain = String(character).decomposedStringWithCanonicalMapping.unicodeScalars.first, (65...122).contains(plain.value) {
            return Double(table[Int(plain.value) - 32]) / 1000 * style.size
        }
        if character == "\u{a0}" { return width(" ", style) }
        if character == "—" { return style.size }
        if character == "…" { return 0.86 * style.size }
        // Dashes, quotes, Greek and Cyrillic are narrower than their size; the rest (CJK, emoji) is taken a bit wider.
        return (scalar.value < 0x2000 ? 0.8 : scalar.value < 0x2027 ? 0.6 : 1.2) * style.size
    }

    public static func width(_ text: String, _ style: Style = .body) -> Double {
        text.reduce(0) { $0 + width($1, style) }
    }

    /// The text's lines at a width. A word longer than a line is broken, after a slash, a dash or the like when there
    /// is one. `mark` ends each line that goes on in the next, after a space unless it was broken inside a word (a
    /// command's `\`, which says exactly that to a shell).
    ///
    /// A longer text's lines begin with a shorter one's, but for the last: lines already on the display stay put as
    /// words arrive.
    public static func lines(_ text: String, _ style: Style = .body, width whole: Double = GlassesScreen.Layout.text, mark: String = "") -> [String] {
        var lines: [String] = []
        var line = ""
        var used = 0.0
        let space = width(" ", style)
        let limit = mark.isEmpty ? whole : whole - space - width(mark, style)
        for word in text.split(whereSeparator: breaks) {
            let size = width(String(word), style)
            if !line.isEmpty, used + space + size <= limit {
                line += " " + word
                used += space + size
                continue
            }
            if !line.isEmpty { lines.append(mark.isEmpty ? line : line + " " + mark) }
            var rest = word[...]
            var left = size
            while left > limit, !rest.isEmpty {
                var end = rest.startIndex
                var taken = 0.0
                var after: String.Index?
                while end < rest.endIndex {
                    let next = width(rest[end], style)
                    if taken + next > limit, end > rest.startIndex { break }
                    taken += next
                    let at = end
                    end = rest.index(after: end)
                    if taken > limit / 2, "/-_,=&?:".contains(rest[at]) { after = end }
                }
                var cut = after ?? end
                // Never inside a `\\` or `\t`: half of it and the mark would read as a backslash of the text's own.
                if !mark.isEmpty, !rest[..<cut].reversed().prefix(while: { $0 == "\\" }).count.isMultiple(of: 2), cut > rest.index(after: rest.startIndex) {
                    cut = rest.index(before: cut)
                }
                lines.append(String(rest[..<cut]) + mark)
                rest = rest[cut...]
                left = width(String(rest), style)
            }
            line = String(rest)
            used = left
        }
        if !line.isEmpty { lines.append(line) }
        return lines
    }

    /// The text with any word too long for a line broken by spaces, so the display can wrap it.
    public static func breakable(_ text: String, _ style: Style = .body, width: Double = GlassesScreen.Layout.text) -> String {
        guard text.split(whereSeparator: breaks).contains(where: { self.width(String($0), style) > width }) else { return text }
        return lines(text, style, width: width).joined(separator: " ")
    }

    /// One line: the text, or as much of it as fits, ending in "…".
    public static func fitted(_ text: String, _ style: Style = .body, width limit: Double = GlassesScreen.Layout.text, lines count: Int = 1) -> String {
        let all = lines(text, style, width: limit)
        guard all.count > count else { return all.joined(separator: " ") }
        var last = all[count - 1]
        // Only a name on one line is cut inside a word; a sentence ends at one.
        if count == 1 { last = text.split(whereSeparator: breaks).joined(separator: " ") }
        let mark = "…"
        while !last.isEmpty, width(last + mark, style) > limit { last.removeLast() }
        if count > 1 || text.contains(" "), let space = last.lastIndex(of: " "), last.distance(from: last.startIndex, to: space) > last.count / 2 { last = String(last[..<space]) }
        while let end = last.last, end.isWhitespace || ",;:-".contains(end) { last.removeLast() }
        return (all.prefix(count - 1) + [last + mark]).joined(separator: " ")
    }

    /// Paragraphs cut into pages no taller than `height`: whole lines, and never the first line of a paragraph alone at
    /// a page's foot. Each page is its paragraphs, for the display to wrap: the same words, none left out.
    public static func pages(_ paragraphs: [String], height: Double, width: Double = GlassesScreen.Layout.text, gap between: Double = GlassesScreen.Layout.textGap) -> [[String]] {
        var pages: [[String]] = []
        var page: [String] = []
        var left = height
        for paragraph in paragraphs {
            var rest = lines(paragraph, width: width)[...]
            while !rest.isEmpty {
                let gap = page.isEmpty ? 0 : between
                let room = Int((left - gap) / Style.body.lineHeight)
                if !page.isEmpty, room < min(2, rest.count) {
                    pages.append(page)
                    (page, left) = ([], height)
                    continue
                }
                let taken = rest.prefix(max(1, room))
                page.append(taken.joined(separator: " "))
                left -= gap + Double(taken.count) * Style.body.lineHeight
                rest = rest.dropFirst(taken.count)
            }
        }
        if !page.isEmpty { pages.append(page) }
        return pages
    }

    /// A no-break space stays in its word: it holds spaces the display would drop.
    private static func breaks(_ character: Character) -> Bool { character.isWhitespace && character != "\u{a0}" }
}
