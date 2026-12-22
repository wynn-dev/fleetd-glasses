import Foundation

/// The bubbles of a message still being written, split as the hub splits the finished one (fleetd's hub/chat/parts.ts),
/// so nothing moves when the last word is out: a blank line starts a new bubble, a code fence is one of its own, and a
/// list or a table stays whole across blank lines.
enum Streamed {
    private enum Kind { case prose, list, table }

    /// The most a message shows: the last one holds the rest.
    private static let most = 24

    static func bubbles(of text: String) -> [String] {
        var out: [Substring] = []
        /// The bubble being read, as a range of the text.
        var open: Range<String.Index>?
        var last = Kind.prose
        var gap = false
        var fence: (marker: String, card: Bool, start: String.Index)?
        var at = text.startIndex
        var ends: [String.Index] = []
        func close(_ range: Range<String.Index>) {
            out.append(text[range])
            ends.append(range.upperBound)
        }
        while at < text.endIndex {
            let start = at
            let end = text[at...].firstIndex(where: \.isNewline) ?? text.endIndex
            at = end < text.endIndex ? text.index(after: end) : end
            let line = text[start..<end]
            if let inside = fence {
                if closes(line, inside.marker) {
                    // A card is drawn once the hub has read it, with the finished message.
                    if inside.card { out.append(""); ends.append(end) } else { close(inside.start..<end) }
                    fence = nil
                }
                continue
            }
            if let opened = opens(line) {
                if let open { close(open) }
                open = nil
                fence = (opened.marker, opened.info == "fleetd-block", start)
                gap = false
                continue
            }
            if line.allSatisfy(\.isWhitespace) {
                gap = open != nil
                continue
            }
            let now = kind(line)
            if let was = open, !gap || (now == last && now != .prose) {
                open = was.lowerBound..<end
            } else {
                if let open { close(open) }
                open = start..<end
            }
            last = now
            gap = false
        }
        if let open { close(open) }
        if let fence, !fence.card { close(fence.start..<text.endIndex) }
        if out.count > most {
            let from = out[most - 1].startIndex
            out = Array(out.prefix(most - 1)) + [text[max(from, ends[most - 2])...]]
        }
        return out.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private static func opens(_ line: Substring) -> (marker: String, info: String)? {
        let trimmed = line.drop(while: \.isWhitespace)
        guard line.count - trimmed.count <= 3, let mark = trimmed.first, mark == "`" || mark == "~" else { return nil }
        let marker = trimmed.prefix { $0 == mark }
        guard marker.count >= 3 else { return nil }
        return (String(marker), trimmed.dropFirst(marker.count).trimmingCharacters(in: .whitespaces))
    }

    private static func closes(_ line: Substring, _ marker: String) -> Bool {
        let line = line.trimmingCharacters(in: .whitespaces)
        return line.hasPrefix(marker) && line.allSatisfy { $0 == marker.first }
    }

    private static func kind(_ line: Substring) -> Kind {
        let trimmed = line.drop(while: \.isWhitespace)
        if trimmed.hasPrefix("|") { return .table }
        let number = trimmed.prefix { $0.isASCII && $0.isNumber }
        let after = trimmed.dropFirst(number.count)
        let numbered = (1...3).contains(number.count) && (after.hasPrefix(". ") || after.hasPrefix(") "))
        let marked = ["- ", "* ", "+ "].contains { trimmed.hasPrefix($0) }
        return numbered || marked || trimmed.count < line.count ? .list : .prose
    }
}
