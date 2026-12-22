import FleetdKit
import SwiftUI

/// What is inside one bubble of a message: words, a card, pictures or a file, no wider than it needs. The
/// thread stacks these, puts each on its author's side and wraps it with what acts on it (reply, copy). Each takes its final height in its
/// first frame: what loads later fills room already kept.
struct MessageBubble: View {
    let message: ChatMessage
    let bubble: Bubble
    let workspace: Workspace
    /// The asks still open (`messageId#part`), each with who it waits on: "you", or the teammate it is for.
    let open: [String: String]
    /// The person's replies to asks, by the ask's id.
    let answers: [String: String]

    private var mine: Bool { message.author == "human" }

    var body: some View {
        switch bubble {
        case .words(let words, _):
            if mine {
                WordsBubble(words: words)
            } else {
                let unfinished = message.unfinished(words)
                MarkupBubble(words: unfinished ?? words, streaming: unfinished != nil, workspace: workspace, project: message.projectRef)
            }
        case .ask(let question, let options, let part, let dismissed):
            AskRecord(question: question, options: options, waitingOn: open["\(message.messageId)#\(part)"], dismissed: dismissed, answer: answers["\(message.messageId)#\(part)"])
        case .image(let pictures, _):
            PictureBubble(pictures: pictures, workspace: workspace, project: message.projectRef)
        case .file(let file):
            FileCard(file: Picture(file), workspace: workspace, project: message.projectRef)
        case .card(let card, _):
            CardView(card: card, workspace: workspace, project: message.projectRef)
        }
    }
}

/// A person's own words in their bubble, with the headings, lists, quotes, code and tables they wrote. Never a card.
struct WordsBubble: View {
    let words: String

    var body: some View {
        ProseView(blocks: Self.blocks(words)).equatable().environment(\.ink, .mine).bubble(mine: true)
    }

    /// Words that are all marks (`---`) are shown as written, never as an empty bubble.
    static func blocks(_ words: String) -> [Markup.Block] {
        let blocks = Markup.of(words).blocks
        return blocks.contains { $0 != .rule } ? blocks : [.paragraph(AttributedString(words))]
    }
}

/// What words are drawn in: a lead's on grey, or the person's own on their dark bubble.
struct Ink: Equatable {
    var label = Theme.label
    var secondary = Theme.secondary
    var tertiary = Theme.tertiary
    var link = Theme.link

    static let mine = Ink(label: Theme.onMine, secondary: Theme.onMine.opacity(0.75), tertiary: Theme.onMine.opacity(0.45), link: Theme.onMine)
}

extension EnvironmentValues {
    @Entry var ink = Ink()
}

/// One card of a lead's message, by its kind.
struct CardView: View {
    let card: Card
    let workspace: Workspace
    let project: ProjectRef

    var body: some View {
        switch card {
        case .chart(let chart): ChartCard(chart: chart)
        case .table(let table): TableCardView(table: table)
        case .checklist(let list): ChecklistCard(list: list)
        case .diff(let diff): DiffCardView(diff: diff, workspace: workspace)
        case .pullRequest(let ref): PullRequestCard(ref: ref, workspace: workspace)
        case .agent(let taskId): AgentCard(taskId: taskId, workspace: workspace, project: project)
        case .file(let file): FileCard(file: file, workspace: workspace, project: project)
        case .clip(let clip): ClipCard(clip: clip, workspace: workspace, project: project)
        case .preview(let preview): PreviewCard(preview: preview, workspace: workspace)
        case .other(_, let words): WordsCard(words: words)
        }
    }
}

enum Markdown {
    /// Bold, italics, code and links, with the text's own line breaks.
    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}

// MARK: - What the pieces share

extension Theme {
    static let link = Color(light: 0x1D5FD3, dark: 0x74A6FF)
    /// A soft fill inside a card.
    static let fill = Color(light: 0x0B0D10, dark: 0xF3F4F6, lightAlpha: 0.06, darkAlpha: 0.09)
}

enum MessageLayout {
    /// Room a card has: the screen without the thread's margins. The app is iPhone only, and upright only.
    @MainActor static var width: CGFloat { screen - 28 }
    @MainActor static let screen: CGFloat = UIApplication.shared.connectedScenes.lazy.compactMap { ($0 as? UIWindowScene)?.screen.bounds.width }.first ?? 402
    static let cardCorner: CGFloat = 16
    static let cardPadding: CGFloat = 14
}

extension View {
    /// A plain bubble, as wide as what it holds.
    func bubble(mine: Bool) -> some View {
        padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(mine ? Theme.mine : Theme.bubble, in: .rect(cornerRadius: 20, style: .continuous))
    }

    /// A card: the thread's whole width, on the lead's own grey.
    func card(padding: CGFloat = MessageLayout.cardPadding) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.bubble, in: .rect(cornerRadius: MessageLayout.cardCorner, style: .continuous))
    }
}

/// A card's title, in one style everywhere.
struct CardTitle: View {
    let words: String

    var body: some View {
        Text(words)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.label)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A round, quiet button in a card's corner.
struct CardButton: View {
    let icon: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.secondary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 28, height: 28)
                .contentShape(.rect.inset(by: -8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// What a card that opens something looks like: an icon, its name, and a line on what it is or how it stands.
struct RowCard<Icon: View>: View {
    let title: String
    let detail: Text
    /// The most lines its title takes. One where the title may still change, so the card keeps its height.
    var titleLines = 2
    /// A title it had before: its room stays kept when a shorter one takes its place, and a longer one gets no more.
    var before: String?
    @ViewBuilder let icon: Icon
    @ScaledMetric(relativeTo: .title3) private var tile = 40.0
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        // One line of large text says too little: two, kept free for a title still to come.
        let roomy = titleLines == 1 && size.isAccessibilitySize
        HStack(spacing: 12) {
            icon
                .font(.title3)
                .frame(width: max(40, tile), height: max(40, tile))
                .background(Theme.fill, in: .rect(cornerRadius: 10, style: .continuous))
            ZStack(alignment: .leading) {
                if roomy { words(" \n ", lines: 2).hidden() }
                if let before {
                    words(before, lines: titleLines)
                        .hidden()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(alignment: .leading) { words(title, lines: titleLines) }
                } else {
                    words(title, lines: roomy ? 2 : titleLines)
                }
            }
            Spacer(minLength: 0)
        }
        .card(padding: 12)
        .contentShape(.rect)
    }

    private func words(_ title: String, lines: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.label)
                .lineLimit(lines)
                .multilineTextAlignment(.leading)
            detail
                .font(.footnote)
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
        }
    }
}

extension ProposedViewSize {
    /// Less wide, and as tall as it takes.
    func narrowed(by width: CGFloat) -> ProposedViewSize { ProposedViewSize(width: self.width.map { max(0, $0 - width) }, height: nil) }
}

/// One under another, each measured once. A stack asks what it holds for its size many times over, and lists in lists
/// multiply that.
struct Column: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(proposal.narrowed(by: 0)) }
        return CGSize(width: sizes.map(\.width).max() ?? 0, height: sizes.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, sizes.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for view in subviews {
            view.place(at: CGPoint(x: bounds.minX, y: y), proposal: proposal.narrowed(by: 0))
            y += view.sizeThatFits(proposal.narrowed(by: 0)).height + spacing
        }
    }
}

/// A list item: its mark, and its words beside it.
struct Marked: Layout {
    var gap: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let mark = subviews[0].sizeThatFits(.unspecified)
        let words = subviews[1].sizeThatFits(proposal.narrowed(by: mark.width + gap))
        return CGSize(width: mark.width + gap + words.width, height: max(mark.height, words.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let beside = subviews[0].sizeThatFits(.unspecified).width + gap
        subviews[0].place(at: bounds.origin, proposal: .unspecified)
        subviews[1].place(at: CGPoint(x: bounds.minX + beside, y: bounds.minY), proposal: proposal.narrowed(by: beside))
    }
}

/// Scrolls sideways what is wider than its room. What fits needs no scroll view, the costliest part of a card.
struct Sideways<Content: View>: View {
    let fits: Bool
    @ViewBuilder let content: Content

    var body: some View {
        if fits {
            content.frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ScrollView(.horizontal) { content }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
    }
}

/// Letters all as wide as each other.
enum Mono {
    static func font(_ style: UIFont.TextStyle) -> UIFont { .monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: style).pointSize, weight: .regular) }

    static func letter(_ style: UIFont.TextStyle) -> CGFloat { ("0" as NSString).size(withAttributes: [.font: font(style)]).width }

    /// How wide code is, or nil when it holds letters of other widths.
    static func width(_ code: String, _ style: UIFont.TextStyle) -> CGFloat? {
        var longest = 0, line = 0
        for byte in code.utf8 {
            if byte == 10 { longest = max(longest, line); line = 0; continue }
            guard byte >= 32, byte < 127 else { return nil }
            line += 1
        }
        return CGFloat(max(longest, line)) * letter(style)
    }
}

/// Dims a card while it is pressed.
struct CardPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

/// Something wide, whole, on a screen of its own.
struct WideSheet<Content: View>: View {
    let title: String
    var copies: String?
    /// Off for what scrolls by itself.
    var scrolls = true
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if scrolls {
                    ScrollView {
                        content
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 12)
                    }
                } else {
                    content
                }
            }
            .background(Theme.thread)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
                if let copies { ToolbarItem(placement: .primaryAction) { CopyButton(text: copies) } }
            }
        }
    }
}

struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        CardButton(icon: copied ? "checkmark" : "square.on.square", label: copied ? "Copied" : "Copy") {
            UIPasteboard.general.string = text
            withAnimation(.snappy) { copied = true }
        }
        .sensoryFeedback(.success, trigger: copied) { _, now in now }
        .task(id: copied) {
            guard copied, (try? await Task.sleep(for: .seconds(1.6))) != nil else { return }
            withAnimation(.snappy) { copied = false }
        }
    }
}
