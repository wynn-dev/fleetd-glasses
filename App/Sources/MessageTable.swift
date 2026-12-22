import FleetdKit
import SwiftUI

/// A table in a lead's words.
struct MarkupTable: View {
    let header: [AttributedString]
    let rows: [[AttributedString]]

    var body: some View { TableBody(title: nil, header: header, rows: rows) }
}

/// A table card.
struct TableCardView: View {
    let table: TableCard

    var body: some View {
        TableBody(title: table.title, header: table.columns.map { AttributedString($0) }, rows: table.rows.map { $0.map { AttributedString($0) } })
    }
}

private struct TableBody: View {
    /// A longer table shows its start here, and opens whole.
    static let limit = 10

    let title: String?
    let header: [AttributedString]
    let rows: [[AttributedString]]
    @State private var whole = false

    var body: some View {
        let long = rows.count > Self.limit + 2
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                CardTitle(words: title).padding(.horizontal, 14).padding(.bottom, 10)
            }
            TableGrid(header: header, rows: long ? Array(rows.prefix(Self.limit)) : rows, room: MessageLayout.width - 28, inset: 14)
            if long {
                MoreButton(label: "Show all \(rows.count) rows") { whole = true }.padding(.top, 2)
            }
        }
        .padding(.top, 13)
        .padding(.bottom, long ? 2 : 13)
        .background(Theme.bubble, in: .rect(cornerRadius: MessageLayout.cardCorner, style: .continuous))
        .clipShape(.rect(cornerRadius: MessageLayout.cardCorner, style: .continuous))
        .sheet(isPresented: $whole) {
            WideSheet(title: title ?? "Table", copies: Self.text(header, rows)) {
                TableGrid(header: header, rows: rows, room: MessageLayout.screen - 32, inset: 16)
            }
        }
    }

    /// As a spreadsheet pastes it.
    static func text(_ header: [AttributedString], _ rows: [[AttributedString]]) -> String {
        ([header] + rows).map { $0.map { String($0.characters) }.joined(separator: "\t") }.joined(separator: "\n")
    }
}

/// Cells in columns: as wide as their words up to a limit, narrowed to fit the room when that keeps them readable, else
/// scrolling sideways.
struct TableGrid: View {
    let header: [AttributedString]
    let rows: [[AttributedString]]
    let room: CGFloat
    var inset: CGFloat = 0

    var body: some View {
        let numeric = header.indices.map { column in Self.isNumeric(rows.map { $0[column] }) }
        ScrollView(.horizontal) {
            TableLayout(columns: header.count, room: room) {
                ForEach(header.indices, id: \.self) { column in
                    Text(header[column])
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.secondary)
                        .multilineTextAlignment(numeric[column] ? .trailing : .leading)
                        .layoutValue(key: Trailing.self, value: numeric[column])
                        .accessibilityHidden(true)
                }
                ForEach(rows.indices, id: \.self) { row in
                    ForEach(header.indices, id: \.self) { column in
                        Text(rows[row][column])
                            .font(numeric[column] ? .subheadline.monospacedDigit() : .subheadline)
                            .foregroundStyle(Theme.label)
                            .multilineTextAlignment(numeric[column] ? .trailing : .leading)
                            .layoutValue(key: Trailing.self, value: numeric[column])
                            .accessibilityLabel(Self.spoken(header[column], rows[row][column]))
                    }
                }
            }
            .tint(Theme.link)
            .padding(.horizontal, inset)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private static func spoken(_ header: AttributedString, _ cell: AttributedString) -> Text {
        let value = cell.characters.isEmpty ? "empty" : String(cell.characters)
        return Text(header.characters.isEmpty ? value : "\(String(header.characters)): \(value)")
    }

    /// Whether a column is numbers (`1,204`, `-3.5%`, `$12`, `4 ms`): they line up on their right.
    static func isNumeric(_ cells: [AttributedString]) -> Bool {
        let words = cells.map { String($0.characters).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != "-" && $0 != "–" }
        return !words.isEmpty && words.allSatisfy { $0.wholeMatch(of: /[+\-−]?[$€£]?\d[\d,.]*( ?[%×x]| ?[A-Za-z]{1,3})?/) != nil }
    }
}

private struct Trailing: LayoutValueKey {
    static let defaultValue = false
}

struct TableLayout: Layout {
    let columns: Int
    let room: CGFloat
    var gap: CGFloat = 18
    var lead: CGFloat = 9

    struct Cache {
        var widths: [CGFloat] = []
        var heights: [CGFloat] = []
    }

    func makeCache(subviews: Subviews) -> Cache { measure(subviews) }
    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = measure(subviews) }

    private func measure(_ subviews: Subviews) -> Cache {
        guard columns > 0 else { return Cache() }
        var natural = [CGFloat](repeating: 0, count: columns)
        for (i, view) in subviews.enumerated() { natural[i % columns] = max(natural[i % columns], view.sizeThatFits(.unspecified).width.rounded(.up)) }
        let widths = Self.widths(natural, room: room - gap * CGFloat(columns - 1), widest: room * 0.62)
        var heights = [CGFloat](repeating: 0, count: (subviews.count + columns - 1) / columns)
        for (i, view) in subviews.enumerated() {
            heights[i / columns] = max(heights[i / columns], view.sizeThatFits(ProposedViewSize(width: widths[i % columns], height: nil)).height.rounded(.up))
        }
        return Cache(widths: widths, heights: heights)
    }

    /// Natural widths up to `widest`, spread evenly over the room they leave; when they are over it, the widest give way until all fit, but none under
    /// 88 points, where words start to break: past that, the table scrolls.
    static func widths(_ natural: [CGFloat], room: CGFloat, widest: CGFloat) -> [CGFloat] {
        let capped = natural.map { min($0, widest) }
        let spare = room - capped.reduce(0, +)
        guard spare < 0 else { return capped.map { $0 + (spare / CGFloat(max(1, natural.count))).rounded(.down) } }
        var low: CGFloat = 88, high = widest
        guard capped.map({ min($0, low) }).reduce(0, +) <= room else { return capped }
        for _ in 0..<12 {
            let middle = (low + high) / 2
            if capped.map({ min($0, middle) }).reduce(0, +) <= room { low = middle } else { high = middle }
        }
        return capped.map { min($0, low.rounded(.down)) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        CGSize(width: cache.widths.reduce(0, +) + gap * CGFloat(max(0, columns - 1)), height: cache.heights.reduce(0, +) + lead * CGFloat(max(0, cache.heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        var y = bounds.minY
        for row in cache.heights.indices {
            var x = bounds.minX
            for column in 0..<columns {
                let i = row * columns + column
                guard i < subviews.count else { return }
                let width = cache.widths[column]
                let trailing = subviews[i][Trailing.self]
                subviews[i].place(at: CGPoint(x: trailing ? x + width : x, y: y), anchor: trailing ? .topTrailing : .topLeading, proposal: ProposedViewSize(width: width, height: cache.heights[row]))
                x += width + gap
            }
            y += cache.heights[row] + lead
        }
    }
}
