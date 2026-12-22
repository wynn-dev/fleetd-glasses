import FleetdKit
import SwiftUI

/// A lead's words: prose in a bubble, and code and tables in cards of their own at the thread's full width, in the
/// order written.
struct MarkupBubble: View {
    let words: String
    let streaming: Bool
    let workspace: Workspace
    let project: ProjectRef
    @State private var report: ReportRef?

    var body: some View {
        let markup = Markup.of(words, streaming: streaming)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(Self.sections(markup.blocks, streaming: streaming).enumerated()), id: \.offset) { _, section in
                switch section {
                case .prose(let blocks):
                    Inset(32) { ProseView(blocks: blocks).equatable().bubble(mine: false) }
                case .code(let language, let code):
                    CodeCard(language: language, code: code)
                case .table(let header, let rows):
                    MarkupTable(header: header, rows: rows)
                case .card(let card):
                    CardView(card: card, workspace: workspace, project: project)
                case .arriving:
                    ArrivingCard()
                }
            }
            if !streaming {
                ForEach(markup.reports, id: \.self) { report in
                    ReportCard(report: report, workspace: workspace, project: project)
                }
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            guard let link = ReportRef(link: url.absoluteString) else { return .systemAction }
            report = markup.reports.first { $0.name == link.name && $0.bot == link.bot && $0.version == link.version } ?? link
            return .handled
        })
        .sheet(item: $report) { ReportSheet(report: $0, workspace: workspace, project: project) }
    }

    enum Section: Equatable {
        case prose([Markup.Block])
        case code(language: String?, String)
        case table(header: [AttributedString], rows: [[AttributedString]])
        case card(Card)
        /// A card whose data is still being written.
        case arriving
    }

    /// Wide blocks apart from the prose around them. A card's data left in the words is the card it holds, or its words.
    static func sections(_ blocks: [Markup.Block], streaming: Bool) -> [Section] {
        var out: [Section] = []
        for block in blocks {
            switch block {
            case .code(language: "fleetd-block"?, let json):
                if streaming { out.append(.arriving) } else { out.append(.card(card(json))) }
            case .code(let language, let code): out.append(.code(language: language, code))
            case .table(let header, let rows): out.append(.table(header: header, rows: rows))
            default:
                if case .prose(let before)? = out.last { out[out.count - 1] = .prose(before + [block]) } else { out.append(.prose([block])) }
            }
        }
        // A rule on its own is only room between two bubbles.
        return out.filter { $0 != .prose([.rule]) }
    }

    private static func card(_ json: String) -> Card {
        switch ChatBlock(json: json) {
        case .card(let card)?: card
        // Its buttons live on a question the workspace knows of: here it is only words.
        case .ask(let question, let options)?: .other(kind: "ask", words: [question] + options)
        case .image(let picture)?: .file(picture)
        case nil: .other(kind: "", words: [])
        }
    }
}

/// Paragraphs, headings, lists and quotes, one under another.
struct ProseView: View, Equatable {
    let blocks: [Markup.Block]
    var quiet = false
    @Environment(\.ink) private var ink

    nonisolated static func == (a: ProseView, b: ProseView) -> Bool { a.blocks == b.blocks && a.quiet == b.quiet }

    var body: some View {
        Column(spacing: 9) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                BlockView(block: block, first: index == 0, quiet: quiet)
            }
        }
        .tint(ink.link)
    }
}

private struct BlockView: View {
    let block: Markup.Block
    let first: Bool
    let quiet: Bool
    @Environment(\.ink) private var ink

    var body: some View {
        switch block {
        case .paragraph(let words):
            line(words)
        case .heading(let level, let words):
            Text(words)
                .font(level == 1 ? .title3.weight(.bold) : level == 2 ? .headline : .subheadline.weight(.semibold))
                .foregroundStyle(ink.label)
                .padding(.top, first ? 0 : 6)
                .accessibilityAddTraits(.isHeader)
        case .list(let items):
            ListView(items: items, quiet: quiet)
        case .quote(let blocks):
            ProseView(blocks: blocks, quiet: true)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Capsule().fill(ink.tertiary).frame(width: 3) }
        case .rule:
            Color.clear.frame(width: 1, height: 4).accessibilityHidden(true)
        case .code(_, let code):
            // Inside a list or a quote: no box in the bubble, only its own voice, whole lines scrolling sideways.
            ScrollView(.horizontal) { CodeText(code: code) }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        case .table(let header, let rows):
            TableGrid(header: header, rows: rows, room: MessageLayout.width - 90)
        }
    }

    private func line(_ words: AttributedString) -> some View {
        Text(words)
            .font(.body)
            .foregroundStyle(quiet ? ink.secondary : ink.label)
    }
}

private struct ListView: View {
    let items: [Markup.Item]
    let quiet: Bool
    @Environment(\.ink) private var ink

    var body: some View {
        // Numbers line up on their right, however long the longest is.
        let digits = items.compactMap { if case .number(let n) = $0.mark { String(n).count } else { nil } }.max() ?? 1
        Column(spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                Marked {
                    mark(item.mark, digits: digits)
                    Column(spacing: 6) {
                        ForEach(Array(item.blocks.enumerated()), id: \.offset) { index, block in
                            BlockView(block: block, first: index == 0, quiet: quiet || item.mark == .task(done: true))
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder private func mark(_ mark: Markup.Item.Mark, digits: Int) -> some View {
        switch mark {
        case .bullet:
            Text("•").font(.body).foregroundStyle(ink.secondary).accessibilityHidden(true)
        case .number(let n):
            // A figure space is as wide as a digit.
            Text(String(repeating: "\u{2007}", count: max(0, digits - String(n).count)) + "\(n).").font(.body.monospacedDigit()).foregroundStyle(ink.secondary)
        case .task(let done):
            CheckMark(done: done)
        }
    }
}

struct CheckMark: View {
    let done: Bool
    @Environment(\.ink) private var ink

    var body: some View {
        Text(Image(systemName: done ? "checkmark.circle.fill" : "circle"))
            .font(.body)
            .foregroundStyle(done ? AnyShapeStyle(Theme.success) : AnyShapeStyle(ink.tertiary))
            .accessibilityLabel(done ? "Done" : "To do")
    }
}

// MARK: - Code

struct CodeText: View {
    let code: String
    @Environment(\.ink) private var ink

    var body: some View {
        Text(code)
            .font(.footnote.monospaced())
            .foregroundStyle(ink.label)
            .lineSpacing(3)
            .fixedSize()
    }
}

/// Code at the thread's full width: its language, a copy button, and lines that scroll sideways and never wrap.
struct CodeCard: View {
    /// Longer code shows its start here, and opens whole.
    static let lines = 20

    let language: String?
    let code: String
    @State private var whole = false
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let _ = size
        let lines = code.count { $0.isNewline } + 1
        let long = lines > Self.lines + 4
        let shown = long ? code.split(separator: "\n", maxSplits: Self.lines, omittingEmptySubsequences: false).prefix(Self.lines).joined(separator: "\n") : code
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(language.map(Self.name) ?? "Code")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.secondary)
                Spacer(minLength: 8)
                CopyButton(text: code)
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .padding(.top, 6)
            Sideways(fits: Mono.width(shown, .footnote).map { $0 + 30 <= MessageLayout.width } ?? false) {
                CodeText(code: shown).padding(.horizontal, 14)
            }
            .padding(.top, 2)
            .padding(.bottom, long ? 4 : 12)
            if long { MoreButton(label: "Show all \(lines) lines") { whole = true } }
        }
        .background(Theme.bubble, in: .rect(cornerRadius: MessageLayout.cardCorner, style: .continuous))
        .clipShape(.rect(cornerRadius: MessageLayout.cardCorner, style: .continuous))
        .sheet(isPresented: $whole) {
            WideSheet(title: language.map(Self.name) ?? "Code", copies: code) {
                ScrollView(.horizontal) { CodeText(code: code).textSelection(.enabled).padding(.horizontal, 16) }
            }
        }
    }

    static func name(_ language: String) -> String {
        let names = ["js": "JavaScript", "javascript": "JavaScript", "ts": "TypeScript", "typescript": "TypeScript", "tsx": "TSX", "jsx": "JSX", "py": "Python", "rb": "Ruby", "rs": "Rust", "sh": "Shell", "bash": "Shell", "zsh": "Shell", "shell": "Shell", "json": "JSON", "yml": "YAML", "yaml": "YAML", "html": "HTML", "css": "CSS", "sql": "SQL", "md": "Markdown", "cpp": "C++", "cs": "C#", "toml": "TOML", "xml": "XML", "graphql": "GraphQL"]
        return names[language.lowercased()] ?? language.prefix(1).uppercased() + language.dropFirst()
    }
}

/// The way from a card's start to the whole of it.
struct MoreButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.label)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .contentShape(.rect)
        }
        .buttonStyle(CardPress())
    }
}

/// Room for a card still being written.
struct ArrivingCard: View {
    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text("Making a card").font(.subheadline).foregroundStyle(Theme.secondary)
        }
        .card()
    }
}
